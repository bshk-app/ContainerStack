import ContainerStackCore
import Darwin
import Foundation
import Observation

@MainActor @Observable
final class DashboardMetricsModel {
    struct Runtime: Equatable {
        var state: RuntimeState = .unknown
        var epoch = 0
        var generation = 0
        var executable = ""
        var canReadSocket: Bool {
            if case .foreignBridge = state { return false }
            return state.isHealthy
        }
        var identity: String { "\(epoch):\(executable)" }
    }

    struct Sources {
        var now: @Sendable () -> ContinuousClock.Instant = { .now }
        var sleep: @Sendable (ContinuousClock.Instant) async throws -> Void = {
            try await ContinuousClock().sleep(until: $0)
        }
        var scan: @Sendable (URL, Set<String>) async -> DashboardHostMetrics?
        var capacity: @Sendable (URL) -> DashboardDiskCapacity.Space? = DashboardDiskCapacity.read
        var hostMemory: @Sendable () -> Int64? = HostMemory.totalBytes
        var hostCores: Int = Self.readHostCores()

        static func readHostCores() -> Int {
            var count: Int32 = 0
            var length = MemoryLayout.size(ofValue: count)
            if sysctlbyname("hw.ncpu", &count, &length, nil, 0) == 0, count > 0 { return Int(count) }
            return ProcessInfo.processInfo.processorCount
        }

        static func live() -> Self {
            let bundles = DashboardHelperBundleReader()
            return Self(scan: { await DashboardHostMetrics.scan(root: $0, regularNames: $1, bundleReader: bundles) })
        }
    }

    private enum InitialSampling {
        case status, scan, ready
    }

    let disk: DashboardDiskCoordinator
    let sources: Sources
    let diskClockOrigin: ContinuousClock.Instant
    private let client: DockerAPIClient
    private let sampler: DashboardSampler
    private let inspect: DashboardInspectCache
    private(set) var runtime = Runtime()
    private(set) var isResourceDashboardVisible = false
    private(set) var inventory = DashboardMetricsInventory()
    private(set) var host: DashboardHostMetrics?
    private(set) var hasCurrentHost = false
    private(set) var hasCurrentBuilders = false
    private(set) var hasRetainedHost = false
    private(set) var hasRetainedBuilders = false
    private var scanOwnership = DashboardScanOwnership()
    private(set) var builders: [DockerContainerSummary]?
    private(set) var capacity: DashboardDiskCapacity.Space?
    private(set) var round: DashboardRound?
    private(set) var chartTime: ContinuousClock.Instant?
    private var retainedChartHistory: [DashboardCPUPoint] = []
    private var chartHistoryCutoff: ContinuousClock.Instant?
    private(set) var sizes: [DashboardVM: DashboardMemory.Size] = [:]
    private var liveRoot: URL?
    private var requiredStatusStart: ContinuousClock.Instant?
    private var acceptedStatusStart: ContinuousClock.Instant?
    private var builderDue: ContinuousClock.Instant?
    private var builderRequested = false
    private var generation = 0
    private var initialSampling = InitialSampling.ready
    private var rootRevision = 0
    private var samplingIdentity: String { "\(runtime.identity):\(rootRevision)" }
    private var inspectRevision = 0
    @ObservationIgnored private var readyInspectionRevision = 0
    private var diskCapacity = DashboardDiskCapacity()
    private var recordedDiskTime: Date?
    @ObservationIgnored private var probe: (() async -> Void)?
    @ObservationIgnored private var latestStatus: (() async -> DashboardRootReader.Observation?)?
    @ObservationIgnored private var ticker: Task<Void, Never>?
    @ObservationIgnored private var sampleTask: Task<Void, Never>?
    @ObservationIgnored private var statusTask: Task<Void, Never>?
    @ObservationIgnored private var builderTask: Task<Void, Never>?
    @ObservationIgnored private var hostTask: Task<Void, Never>?
    @ObservationIgnored private var samplingRevision = 0
    @ObservationIgnored private var samplingConfiguration: Task<Void, Never>?
    private(set) var inspectBackoff: [DashboardVM: DashboardInspectBackoff] = [:]
    @ObservationIgnored private var inspectTasks: [DashboardVM: Task<Void, Never>] = [:]

    init(
        socketPath: String, transport: (any DockerAPITransport)? = nil, sources: Sources = .live(),
        coordinator: DashboardDiskCoordinator? = nil
    ) {
        let client =
            transport.map { DockerAPIClient(transport: $0, dashboardTransport: $0) }
            ?? DockerAPIClient(socketPath: socketPath)
        self.client = client
        self.sources = sources
        let origin = sources.now()
        diskClockOrigin = origin
        disk =
            coordinator
            ?? DashboardDiskCoordinator(
                now: { origin.duration(to: sources.now()) },
                sleepUntil: { try await sources.sleep(origin + $0) },
                request: { try await client.dashboardDiskUsage() })
        sampler = DashboardSampler(now: sources.now, sleepUntil: sources.sleep, hostCPUCount: sources.hostCores) {
            try await client.dashboardStats(target: $0)
        }
        inspect = DashboardInspectCache { try await client.dashboardMemoryLimit(target: $0) }
    }

    private(set) var targets: Set<DashboardVM> = []

    var chartHistory: [DashboardCPUPoint] {
        let history = round?.history ?? retainedChartHistory
        guard let chartHistoryCutoff else { return history }
        return history.filter { $0.time > chartHistoryCutoff }
    }

    var observedTargets: Set<DashboardVM> {
        inventory.consumers(builders: builders, host: displayHost, diskBytes: [:], guest: [:]).targets
    }

    var displayHost: DashboardHostMetrics? {
        host.map { scanOwnership.filtering($0) }
    }

    @discardableResult
    private func reconcileTargets() -> Bool {
        let updated = DashboardVM.resolvingStartIdentities(in: observedTargets, previous: targets)
        guard updated != targets else { return false }
        targets = updated
        if updated.isEmpty, round?.measurements.isEmpty == false {
            round = nil
        } else {
            round = round?.retainingMeasurements(for: updated)
        }
        sizes = DashboardVM.retainedValues(sizes, for: updated)
        inspectBackoff = DashboardVM.retainedValues(inspectBackoff, for: updated)
        return true
    }

    func setInventory(_ inventory: DashboardMetricsInventory) {
        let hadContainerListOutcome = self.inventory.hasContainerListOutcome
        scanOwnership.updateInventory(inventory)
        self.inventory = inventory
        if reconcileTargets() || inventory.hasContainerListOutcome != hadContainerListOutcome { configureSampling() }
    }

    func setHost(_ host: DashboardHostMetrics?, scanRevision: Int? = nil) {
        scanOwnership.acceptScan(startedAt: scanRevision ?? scanOwnership.revision)
        self.host = host
        hasCurrentHost = host != nil
        hasRetainedHost = hasCurrentHost && isResourceDashboardVisible
        if reconcileTargets() { configureSampling() }
    }

    func setBuilders(_ builders: [DockerContainerSummary]?) {
        scanOwnership.updateBuilders(builders)
        self.builders = builders
        hasCurrentBuilders = builders != nil
        hasRetainedBuilders = hasCurrentBuilders && isResourceDashboardVisible
        if reconcileTargets() { configureSampling() }
    }

    func setVisible(
        _ visible: Bool, probe: @escaping () async -> Void,
        latestStatus: @escaping () async -> DashboardRootReader.Observation?
    ) {
        guard visible != isResourceDashboardVisible else { return }
        isResourceDashboardVisible = visible
        disk.setVisible(visible)
        hasCurrentHost = false
        hasCurrentBuilders = false
        if visible {
            initialSampling = .status
            self.probe = probe
            self.latestStatus = latestStatus
            forceStatus()
            requestBuilders()
            startTicker()
            observeRounds()
        } else {
            cancelVisibleWork()
            self.probe = nil
            self.latestStatus = nil
        }
        configureSampling()
    }

    func setRuntime(_ next: Runtime) {
        let previous = runtime
        guard next != previous else { return }
        runtime = next
        let changedIdentity = previous.identity != next.identity
        let changedSocket = previous.state.isHealthy != next.state.isHealthy
        let enteredForeignBridge = previous.canReadSocket && !next.canReadSocket && next.state.isHealthy
        if changedIdentity || changedSocket || enteredForeignBridge {
            if changedIdentity && !isResourceDashboardVisible { discardChartHistory() }
            generation += 1
            hostTask?.cancel()
            hostTask = nil
            builderDue = nil
            builders = nil
            hasCurrentBuilders = false
            hasRetainedBuilders = false
            round = nil
            retainedChartHistory = []
            initialSampling = isResourceDashboardVisible ? .status : .ready
            hasCurrentHost = false
            hasRetainedHost = false
            scanOwnership = DashboardScanOwnership()
            host = nil
            liveRoot = nil
            acceptedStatusStart = nil
            sizes = [:]
            targets = []
            reconcileTargets()
            cancelInspects()
            configureSampling()
            requestBuilders()
        } else if previous.canReadSocket != next.canReadSocket {
            configureSampling()
            requestBuilders()
        }
        updateDiskRuntime()
        let changedLifecycle = previous.generation != next.generation
        if changedLifecycle { acceptedStatusStart = nil }
        if isResourceDashboardVisible,
            changedIdentity || changedLifecycle || !Self.sameHealthCase(previous.state, next.state)
        {
            forceStatus()
        }
    }

    private static func sameHealthCase(_ left: RuntimeState, _ right: RuntimeState) -> Bool {
        switch (left, right) {
        case (.unknown, .unknown), (.starting, .starting), (.running, .running),
            (.degraded, .degraded), (.detached, .detached), (.foreignBridge, .foreignBridge), (.offline, .offline):
            true
        default:
            false
        }
    }

    func refresh() {
        guard isResourceDashboardVisible else { return }
        disk.refresh()
        sizes.removeAll()
        inspectBackoff.removeAll()
        inspectRevision += 1
        cancelInspects()
        configureSampling()
        forceStatus()
        requestBuilders()
    }

    func receiveStatus(_ observation: DashboardRootReader.Observation) {
        let read = observation.read
        guard read.executable == runtime.executable, read.generation == runtime.generation,
            acceptedStatusStart.map({ read.startedAt > $0 }) ?? true,
            requiredStatusStart.map({ read.startedAt >= $0 }) ?? true
        else { return }
        let root = observation.root.map { URL(fileURLWithPath: $0, isDirectory: true) }
        guard isResourceDashboardVisible else {
            if root != liveRoot { discardChartHistory() }
            return
        }
        acceptedStatusStart = read.startedAt
        requiredStatusStart = nil
        if root != liveRoot {
            if initialSampling == .status && !retainedChartHistory.isEmpty { discardChartHistory() }
            let resetSampling = liveRoot != nil || initialSampling == .ready
            liveRoot = root
            if resetSampling {
                rootRevision += 1
                initialSampling = .status
                round = nil
                sizes.removeAll()
                inspectBackoff.removeAll()
                cancelInspects()
            }
            setHost(nil)
            hostTask?.cancel()
            hostTask = nil
            if resetSampling { configureSampling() }
        }
        if initialSampling == .status {
            initialSampling = root == nil ? .ready : .scan
            if root == nil { configureSampling() }
        }
        updateDiskRuntime()
        scanHost()
    }

    private func forceStatus() {
        requiredStatusStart = sources.now()
        checkStatus()
    }

    private func checkStatus() {
        guard isResourceDashboardVisible, statusTask == nil, let probe, let latestStatus else { return }
        let current = generation
        let lifecycleGeneration = runtime.generation
        statusTask = Task { [weak self] in
            let observed = await latestStatus()
            guard let self else { return }
            var needsFollowUp = false
            defer {
                statusTask = nil
                if isResourceDashboardVisible && (generation != current || requiredStatusStart != nil)
                    && needsFollowUp
                {
                    checkStatus()
                }
            }
            guard generation == current, runtime.generation == lifecycleGeneration, !Task.isCancelled else {
                needsFollowUp = true
                return
            }
            if let observed { receiveStatus(observed) }
            let started = acceptedStatusStart
            let now = sources.now()
            guard requiredStatusStart != nil || started.map({ now - $0 >= .seconds(30) }) ?? true else {
                return
            }
            let trigger = requiredStatusStart
            await probe()
            guard generation == current, runtime.generation == lifecycleGeneration, !Task.isCancelled else {
                needsFollowUp = true
                return
            }
            if let observed = await latestStatus(), generation == current, runtime.generation == lifecycleGeneration,
                !Task.isCancelled
            {
                receiveStatus(observed)
            }
            needsFollowUp =
                generation != current || runtime.generation != lifecycleGeneration
                || (requiredStatusStart != nil && requiredStatusStart != trigger)
            if generation == current, !Task.isCancelled, !needsFollowUp, initialSampling == .status {
                initialSampling = .ready
                configureSampling()
                scanHost()
            }
        }
    }

    private func startTicker() {
        let sleep = sources.sleep
        let now = sources.now
        ticker = Task { [weak self] in
            while !Task.isCancelled {
                let time = now()
                let deadline = time + .seconds(5)
                self?.advanceEmptyChart(at: time)
                self?.checkStatus()
                self?.scanHost()
                self?.startBuilderList()
                self?.inspectTargets()
                do { try await sleep(deadline) } catch { return }
            }
        }
    }

    private func advanceEmptyChart(at time: ContinuousClock.Instant) {
        guard targets.isEmpty, let lastPoint = chartHistory.last else { return }
        if let chartTime, chartTime - lastPoint.time > .seconds(300) { return }
        chartTime = time
    }

    private func scanHost() {
        guard isResourceDashboardVisible, initialSampling != .status, hostTask == nil else { return }
        let now = generation
        let root = liveRoot
        let scanRevision = scanOwnership.revision
        let regularNames = inventory.nativeNames.union((builders ?? []).map(\.name))
        let scan = sources.scan
        let readCapacity = sources.capacity
        if let snapshot = disk.snapshot, recordedDiskTime != snapshot.measuredAt {
            recordedDiskTime = snapshot.measuredAt
            diskCapacity.recordSnapshot(root: snapshot.root)
        }
        let fallback = diskCapacity
        hostTask = Task { [weak self] in
            async let nextHost = root.mapAsync { await scan($0, regularNames) }
            let space = await ProcessRunner.offCooperativePool {
                var policy = fallback
                let result = policy.space(liveRoot: root, read: readCapacity)
                return (policy, result)
            }
            let scanned = await nextHost
            guard let self, generation == now, liveRoot == root, !Task.isCancelled else { return }
            hostTask = nil
            diskCapacity = space.0
            capacity = space.1
            if initialSampling == .scan {
                initialSampling = .ready
                setHost(scanned, scanRevision: scanRevision)
                configureSampling()
            } else {
                setHost(scanned, scanRevision: scanRevision)
            }
        }
    }

    private func updateDiskRuntime() {
        disk.setRuntime(epoch: runtime.epoch, reachable: runtime.canReadSocket, root: liveRoot)
    }

    private func requestBuilders() {
        guard isResourceDashboardVisible, runtime.canReadSocket else { return }
        builderRequested = true
        startBuilderList()
    }

    private func startBuilderList() {
        guard isResourceDashboardVisible, runtime.canReadSocket, builderTask == nil else { return }
        let now = sources.now()
        guard builderRequested || builderDue.map({ $0 <= now }) ?? true else { return }
        builderRequested = false
        builderDue = now + .seconds(5)
        let current = generation
        let client = client
        builderTask = Task { [weak self] in
            let result = try? await client.dashboardBuilders()
            guard let self else { return }
            builderTask = nil
            if generation == current, !Task.isCancelled { setBuilders(result) }
            if builderRequested { startBuilderList() }
        }
    }

    func publishRound(_ round: DashboardRound) {
        self.round = round
        retainedChartHistory = []
        chartTime = nil
    }

    private func observeRounds() {
        let sampler = sampler
        sampleTask = Task { [weak self] in
            let rounds = await sampler.rounds()
            for await round in rounds {
                guard !Task.isCancelled, let self else { return }
                if !round.measurements.isEmpty { await samplingConfiguration?.value }
                guard await sampler.isCurrent(round), isResourceDashboardVisible,
                    round.runtime == samplingIdentity, runtime.canReadSocket,
                    round.measurements.isEmpty || !targets.isEmpty, !Task.isCancelled
                else { continue }
                self.publishRound(round.retainingMeasurements(for: targets))
            }
        }
    }

    private func configureSampling() {
        let selected = isResourceDashboardVisible && runtime.canReadSocket && initialSampling == .ready
        let identity = samplingIdentity
        let inspectIdentity = "\(identity):\(inspectRevision)"
        let targets = targets
        let observesHistory = isResourceDashboardVisible && runtime.canReadSocket && targets.isEmpty
        let samplerVisible = observesHistory || (selected && inventory.hasContainerListOutcome)
        if targets.isEmpty {
            if round?.measurements.isEmpty == false { round = nil }
        } else {
            chartTime = nil
        }
        sizes = sizes.filter { targets.contains($0.key) }
        inspectBackoff = inspectBackoff.filter { targets.contains($0.key) }
        for vm in inspectTasks.keys where !targets.contains(vm) {
            inspectTasks.removeValue(forKey: vm)?.cancel()
        }
        samplingRevision += 1
        let revision = samplingRevision
        let previous = samplingConfiguration
        samplingConfiguration = Task { [weak self, sampler, inspect] in
            await previous?.value
            guard let self else { return }
            let clearsVisibleTargets = targets.isEmpty && isResourceDashboardVisible && identity == samplingIdentity
            guard samplingRevision == revision || clearsVisibleTargets else { return }
            await sampler.configure(runtime: identity, visible: samplerVisible, targets: targets)
            guard samplingRevision == revision else { return }
            await inspect.configure(runtime: inspectIdentity, visible: selected, targets: targets)
            guard samplingRevision == revision else { return }
            readyInspectionRevision = revision
            inspectTargets()
        }
    }

    private func inspectTargets() {
        guard isResourceDashboardVisible, runtime.canReadSocket, initialSampling == .ready,
            readyInspectionRevision == samplingRevision
        else { return }
        let started = sources.now()
        for target in targets where shouldInspect(target, at: started) {
            let current = generation
            inspectTasks[target] = Task { [weak self, inspect] in
                _ = await inspect.size(for: target)
                let result = await inspect.state(for: target)
                guard let self, generation == current, !Task.isCancelled, targets.contains(target) else { return }
                inspectTasks[target] = nil
                switch result {
                case .answered(let size):
                    sizes[target] = size
                    inspectBackoff[target] = nil
                case .transportFailed:
                    inspectBackoff[target, default: .init()].recordFailure(started: started)
                case .unattempted:
                    break
                }
            }
        }
    }

    private func shouldInspect(_ vm: DashboardVM, at now: ContinuousClock.Instant) -> Bool {
        sizes[vm] == nil && inspectTasks[vm] == nil && (inspectBackoff[vm]?.isDue(at: now) ?? true)
    }

    private func cancelInspects() {
        for task in inspectTasks.values { task.cancel() }
        inspectTasks.removeAll()
    }

    private func cancelVisibleWork() {
        generation += 1
        ticker?.cancel()
        ticker = nil
        sampleTask?.cancel()
        sampleTask = nil
        statusTask?.cancel()
        hostTask?.cancel()
        hostTask = nil
        builderTask?.cancel()
        cancelInspects()
        retainedChartHistory = chartHistory
        round = nil
        chartTime = nil
    }

    private func discardChartHistory() {
        if !chartHistory.isEmpty { chartHistoryCutoff = sources.now() }
        retainedChartHistory = []
    }
}

extension Optional where Wrapped: Sendable {
    fileprivate func mapAsync<Result: Sendable>(
        _ transform: @Sendable (Wrapped) async -> Result?
    ) async -> Result? {
        guard let self else { return nil }
        return await transform(self)
    }
}
