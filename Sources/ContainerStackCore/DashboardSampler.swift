import Darwin
import Foundation

public struct DashboardCPUPoint: Equatable, Sendable {
    public let time: ContinuousClock.Instant
    public let cores: Double?
}

public struct DashboardTransferTotal: Equatable, Sendable {
    public let bytesPerSecond: Double?
    public let isComplete: Bool

    init(_ values: [Double?]) {
        let known = values.compactMap { $0 }
        bytesPerSecond = known.isEmpty ? nil : known.reduce(0, +)
        isComplete = !values.isEmpty && known.count == values.count
    }
}

public struct DashboardMeasurement: Sendable {
    public let stats: DashboardStats?
    public let rates: DashboardRates
    public let retryAt: ContinuousClock.Instant?
}

public struct DashboardRound: Sendable {
    public let id: UUID
    public let runtime: String
    public let measurements: [DashboardVM: DashboardMeasurement]
    public let history: [DashboardCPUPoint]

    public func retainingMeasurements(for targets: Set<DashboardVM>) -> Self {
        .init(
            id: id, runtime: runtime, measurements: DashboardVM.retainedValues(measurements, for: targets),
            history: history)
    }

    public var network: DashboardTransferTotal {
        DashboardTransferTotal(measurements.values.map(\.rates.networkBytesPerSecond))
    }

    public var block: DashboardTransferTotal {
        DashboardTransferTotal(measurements.values.map(\.rates.blockBytesPerSecond))
    }

    public var cpuCores: Double? {
        let known = measurements.values.compactMap(\.rates.cpuCores)
        return known.isEmpty ? nil : known.reduce(0, +)
    }

    public var cpuIsComplete: Bool {
        !measurements.isEmpty && measurements.values.allSatisfy { $0.rates.cpuCores != nil }
    }
}

public actor DashboardSampler {
    public typealias Request = @Sendable (DashboardTarget) async throws -> DashboardStats

    private struct Reply: Sendable {
        let incarnation: UUID
        let outcome: Result<DashboardStats, any Error>
        let completed: ContinuousClock.Instant
    }

    private struct TargetState {
        let incarnation = UUID()
        var baseline: DashboardBaseline?
        var delay = 5
        var retryAt: ContinuousClock.Instant?
    }

    private let now: @Sendable () -> ContinuousClock.Instant
    private let sleepUntil: @Sendable (ContinuousClock.Instant) async throws -> Void
    private let hostCPUCount: Int
    private let request: Request
    private var runtime: String?
    private var visible = false
    private var socketAvailable = false
    private var lastRoundID: UUID?
    private var nextTick: ContinuousClock.Instant?
    private var settling: Task<[Reply], Never>?
    private var ticker: Task<Void, Never>?
    private var observer: AsyncStream<DashboardRound>.Continuation?
    private var observerID: UUID?
    private var generation = 0
    private var inventoryRevision = 0
    private var targets: [DashboardVM: TargetState] = [:]
    public private(set) var history: [DashboardCPUPoint] = []

    public init(
        now: @escaping @Sendable () -> ContinuousClock.Instant = { .now },
        sleepUntil: @escaping @Sendable (ContinuousClock.Instant) async throws -> Void = {
            try await ContinuousClock().sleep(until: $0)
        },
        hostCPUCount: Int? = nil,
        request: @escaping Request
    ) {
        self.now = now
        self.sleepUntil = sleepUntil
        self.hostCPUCount = hostCPUCount ?? Self.readHostCPUCount()
        self.request = request
    }

    public func configure(
        runtime: String?, visible: Bool, socketAvailable: Bool = true, targets inventory: Set<DashboardVM>
    ) {
        let runtimeChanged = self.runtime != runtime
        let visibilityChanged = self.visible != visible
        let socketChanged = self.socketAvailable != socketAvailable
        let lifecycleChanged = runtimeChanged || visibilityChanged || socketChanged
        let previous = Set(targets.keys)
        let updated = DashboardVM.resolvingStartIdentities(in: inventory, previous: runtimeChanged ? [] : previous)
        let retained = DashboardVM.retainedValues(targets, for: updated)
        let inventoryChanged = retained.count != targets.count || retained.count != updated.count
        self.runtime = runtime
        self.visible = visible
        self.socketAvailable = socketAvailable

        if lifecycleChanged {
            generation += 1
            nextTick = nil
            settling?.cancel()
            if runtimeChanged { targets.removeAll() } else { clearBaselines() }
        }
        if inventoryChanged || runtimeChanged { inventoryRevision += 1 }
        if updated != previous || runtimeChanged {
            targets = DashboardVM.retainedValues(targets, for: updated)
            for vm in updated where targets[vm] == nil { targets[vm] = TargetState() }
        }
        if lifecycleChanged || inventoryChanged {
            lastRoundID = nil
            let time = now()
            ageHistory(at: time)
            if !history.isEmpty { appendPoint(at: time, cores: nil) }
        }
        if lifecycleChanged || targets.isEmpty {
            ticker?.cancel()
            ticker = nil
        }
        if targets.isEmpty { nextTick = nil }
        if lifecycleChanged || inventoryChanged { publishHistoryWithoutTargets() }
        startTicker()
    }

    public func rounds() -> AsyncStream<DashboardRound> {
        ticker?.cancel()
        ticker = nil
        observer?.finish()
        let id = UUID()
        let (stream, continuation) = AsyncStream<DashboardRound>.makeStream(bufferingPolicy: .bufferingNewest(1))
        observer = continuation
        observerID = id
        continuation.onTermination = { [weak self] _ in
            Task { await self?.removeObserver(id) }
        }
        publishHistoryWithoutTargets()
        startTicker()
        return stream
    }

    private func publishHistoryWithoutTargets() {
        guard targets.isEmpty, visible, socketAvailable, let runtime, let observer else { return }
        ageHistory(at: now())
        guard !history.isEmpty else { return }
        let id = UUID()
        lastRoundID = id
        observer.yield(.init(id: id, runtime: runtime, measurements: [:], history: history))
    }

    public func isCurrent(_ round: DashboardRound) -> Bool {
        visible && socketAvailable && runtime == round.runtime && lastRoundID == round.id
    }

    func sample() async -> DashboardRound? {
        let started = now()
        guard visible, socketAvailable, let runtime, !targets.isEmpty, settling == nil, !Task.isCancelled,
            nextTick.map({ started >= $0 }) ?? true
        else { return nil }

        if let nextTick, started >= nextTick + .seconds(5) {
            clearBaselines()
            appendPoint(at: nextTick, cores: nil)
        }
        nextTick = started + .seconds(5)
        let generation = self.generation
        let revision = inventoryRevision
        let eligible = targets.filter { _, state in state.retryAt.map { started >= $0 } ?? true }
        let work = Task { [request, now] in
            await Self.fetch(eligible, request: request, now: now)
        }
        settling = work
        let replies = await withTaskCancellationHandler {
            await work.value
        } onCancel: {
            work.cancel()
        }
        settling = nil
        guard generation == self.generation else { return nil }
        guard !Task.isCancelled else {
            clearBaselines()
            appendPoint(at: now(), cores: nil)
            return nil
        }
        return publish(replies, runtime: runtime, started: started, inventoryChanged: revision != inventoryRevision)
    }

    private func startTicker() {
        guard ticker == nil, visible, socketAvailable, runtime != nil, observerID != nil, !targets.isEmpty else {
            return
        }
        ticker = Task { [weak self, sleepUntil] in
            while !Task.isCancelled, let wake = await self?.tickAndPublish() {
                do { try await sleepUntil(wake) } catch { return }
            }
        }
    }

    private func tickAndPublish() async -> ContinuousClock.Instant? {
        if let active = settling { _ = await active.value }
        guard !Task.isCancelled else { return nil }
        if let round = await sample(), !Task.isCancelled {
            observer?.yield(round)
        }
        return nextTick ?? now()
    }

    private func removeObserver(_ id: UUID) {
        guard observerID == id else { return }
        observer = nil
        observerID = nil
        ticker?.cancel()
        ticker = nil
        nextTick = nil
        lastRoundID = nil
        clearBaselines()
        if !history.isEmpty { appendPoint(at: now(), cores: nil) }
    }

    private static func fetch(
        _ eligible: [DashboardVM: TargetState], request: @escaping Request,
        now: @escaping @Sendable () -> ContinuousClock.Instant
    ) async -> [Reply] {
        await withTaskGroup(of: Reply.self) { group in
            for (vm, state) in eligible {
                group.addTask {
                    let outcome: Result<DashboardStats, any Error>
                    do {
                        try Task.checkCancellation()
                        let stats = try await request(vm.target)
                        guard stats.id == vm.target.expectedDockerID else { throw DockerAPIError.invalidResponseBody }
                        outcome = .success(stats)
                    } catch {
                        outcome = .failure(error)
                    }
                    return Reply(incarnation: state.incarnation, outcome: outcome, completed: now())
                }
            }
            var replies: [Reply] = []
            for await reply in group { replies.append(reply) }
            return replies
        }
    }

    private func publish(
        _ replies: [Reply], runtime: String, started: ContinuousClock.Instant, inventoryChanged: Bool
    ) -> DashboardRound {
        var measurements = targets.mapValues { DashboardMeasurement(stats: nil, rates: .init(), retryAt: $0.retryAt) }
        let byIncarnation = Dictionary(uniqueKeysWithValues: targets.map { ($0.value.incarnation, $0.key) })
        for reply in replies {
            guard let vm = byIncarnation[reply.incarnation], var state = targets[vm] else { continue }
            measurements[vm] = update(&state, with: reply, started: started)
            targets[vm] = state
        }
        let finished = now()
        let missedTick = nextTick.map { finished >= $0 } ?? false
        if let nextTick, missedTick {
            self.nextTick = Self.tick(after: finished, from: nextTick)
            clearBaselines()
        }

        let cpu = measurements.values.compactMap(\.rates.cpuCores)
        let complete = !measurements.isEmpty && cpu.count == measurements.count && !inventoryChanged && !missedTick
        appendPoint(at: finished, cores: complete ? cpu.reduce(0, +) : nil)
        let id = UUID()
        lastRoundID = id
        return DashboardRound(id: id, runtime: runtime, measurements: measurements, history: history)
    }

    private func update(
        _ state: inout TargetState, with reply: Reply, started: ContinuousClock.Instant
    ) -> DashboardMeasurement {
        switch reply.outcome {
        case .success(let stats):
            state.delay = 5
            state.retryAt = nil
            var baseline = DashboardBaseline(stats: stats, completed: reply.completed)
            let rates = baseline.rates(since: state.baseline, hostCPUCount: hostCPUCount)
            state.baseline = baseline.isUsable ? baseline : nil
            return DashboardMeasurement(stats: stats, rates: rates, retryAt: nil)
        case .failure(let error):
            state.baseline = nil
            if (error as? UnixSocketError) == .timedOut {
                state.delay = min(60, state.delay * 2)
            }
            state.retryAt = started + .seconds(state.delay)
            return DashboardMeasurement(stats: nil, rates: .init(), retryAt: state.retryAt)
        }
    }

    private func clearBaselines() {
        for vm in targets.keys { targets[vm]?.baseline = nil }
    }

    private func appendPoint(at time: ContinuousClock.Instant, cores: Double?) {
        if let last = history.last, last.time >= time {
            if cores == nil, last.cores != nil { history.append(.init(time: last.time, cores: nil)) }
        } else {
            history.append(.init(time: time, cores: cores))
        }
        ageHistory(at: time)
        if history.count > 60 { history.removeFirst(history.count - 60) }
    }

    private func ageHistory(at time: ContinuousClock.Instant) {
        history.removeAll { $0.time < time - .seconds(300) }
    }

    private static func tick(after now: ContinuousClock.Instant, from origin: ContinuousClock.Instant)
        -> ContinuousClock.Instant
    {
        let intervals = (now - origin).components.seconds / 5
        return origin + .seconds((intervals + 1) * 5)
    }

    private static func readHostCPUCount() -> Int {
        var count: Int32 = 0
        var size = MemoryLayout.size(ofValue: count)
        if sysctlbyname("hw.ncpu", &count, &size, nil, 0) == 0, count > 0 { return Int(count) }
        return ProcessInfo.processInfo.processorCount
    }
}
