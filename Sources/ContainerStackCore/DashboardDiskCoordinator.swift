import Foundation
import Observation

@MainActor @Observable
public final class DashboardDiskCoordinator {
    public enum List: CaseIterable, Hashable, Sendable {
        case containers, volumes, images
    }

    public enum Phase: Equatable, Sendable {
        case idle, updating
        case retryAt(Duration)
    }

    public struct Snapshot: Sendable {
        public let usage: DashboardDiskUsage
        public let measuredAt: Date
        public let root: URL?
        public let inventory: [List: Set<String>]
    }

    private static let clockOrigin = ContinuousClock.now
    private let now: @MainActor () -> Duration
    private let wallNow: @MainActor () -> Date
    private let sleepUntil: @MainActor (Duration) async throws -> Void
    private let request: @Sendable () async throws -> DashboardDiskUsage
    private var visible = false
    private var reachable = false
    private var epoch: Int?
    private var liveRoot: URL?
    private var settled: Set<List> = []
    private var inventory: [List: Set<String>] = [:]
    private var baseline: [List: Set<String>] = [:]
    private var baselineEpoch: Int?
    private var queued = false
    private var queuedEntryOrRecovery = false
    private var nextDelay: Duration = .seconds(15)
    private var deadline: Duration?
    @ObservationIgnored private var read: Task<Void, Never>?
    @ObservationIgnored private var alarm: Task<Void, Never>?

    public private(set) var snapshot: Snapshot?
    public private(set) var phase: Phase = .idle
    public private(set) var stale = false

    public init(
        request: @escaping @Sendable () async throws -> DashboardDiskUsage
    ) {
        self.now = { Self.clockOrigin.duration(to: .now) }
        self.wallNow = Date.init
        self.sleepUntil = { try await ContinuousClock().sleep(until: Self.clockOrigin.advanced(by: $0)) }
        self.request = request
    }

    public init(
        now: @escaping @MainActor () -> Duration,
        wallNow: @escaping @MainActor () -> Date = Date.init,
        sleepUntil: @escaping @MainActor (Duration) async throws -> Void,
        request: @escaping @Sendable () async throws -> DashboardDiskUsage
    ) {
        self.now = now
        self.wallNow = wallNow
        self.sleepUntil = sleepUntil
        self.request = request
    }

    public func setVisible(_ visible: Bool) {
        guard self.visible != visible else { return }
        self.visible = visible
        if visible {
            queueEntryOrRecovery()
        } else {
            queued = false
            queuedEntryOrRecovery = false
            cancelAlarm()
            updatePhase()
        }
    }

    public func setRuntime(epoch: Int, reachable: Bool, root: URL?) {
        let changedEpoch = self.epoch != epoch
        let recovered = reachable && (!self.reachable || changedEpoch)
        if changedEpoch {
            self.epoch = epoch
            settled = []
            inventory = [:]
        }
        liveRoot = root
        self.reachable = reachable
        if !reachable || changedEpoch {
            stale = snapshot != nil
        }
        if !reachable { cancelAlarm() }
        if recovered && visible { queueEntryOrRecovery() }
        updatePhase()
    }

    public func publish(_ list: List, ids: Set<String>?, epoch: Int) {
        guard epoch == self.epoch else { return }
        settled.insert(list)
        if let ids {
            inventory[list] = ids
            if baselineEpoch == epoch {
                if visible, let known = baseline[list], known != ids {
                    stale = snapshot != nil
                    queued = true
                }
                if baseline[list] == nil { baseline[list] = ids }
            }
        }
        startIfPossible()
    }

    public func refresh() {
        guard visible, reachable else { return }
        guard read == nil else { return }
        queued = true
        startIfPossible(explicit: true)
    }

    func retryIfDue() {
        startIfPossible()
    }

    func waitForRead() async {
        await read?.value
    }

    func waitForRetryAlarm() async {
        await alarm?.value
    }

    private func queueEntryOrRecovery() {
        queued = true
        queuedEntryOrRecovery = true
        if baselineEpoch == epoch,
            inventory.contains(where: { key, ids in
                baseline[key].map { $0 != ids } == true
            })
        {
            stale = snapshot != nil
        }
        startIfPossible()
    }

    private func startIfPossible(explicit: Bool = false) {
        updatePhase()
        guard visible, reachable, queued, read == nil else { return }
        if !explicit, let deadline, deadline > now() {
            schedule(deadline)
            return
        }
        let waitingForLists = queuedEntryOrRecovery && settled.count != List.allCases.count
        guard explicit || !waitingForLists else { return }

        cancelAlarm()
        queued = false
        queuedEntryOrRecovery = false
        baseline = inventory
        baselineEpoch = epoch
        phase = .updating
        let start = (epoch, liveRoot, inventory)
        let request = request
        read = Task { [weak self] in
            let result: Result<DashboardDiskUsage, any Error>
            do {
                result = .success(try await request())
            } catch {
                result = .failure(error)
            }
            self?.finish(result, epoch: start.0, root: start.1, inventory: start.2)
        }
    }

    private func finish(
        _ result: Result<DashboardDiskUsage, any Error>, epoch: Int?, root: URL?, inventory: [List: Set<String>]
    ) {
        read = nil
        switch result {
        case .success(let usage):
            if epoch == self.epoch {
                snapshot = Snapshot(usage: usage, measuredAt: wallNow(), root: root, inventory: inventory)
                stale = !reachable || queued
            }
            deadline = nil
            nextDelay = .seconds(15)
        case .failure:
            stale = snapshot != nil
            deadline = now() + nextDelay
            nextDelay = min(nextDelay * 2, .seconds(120))
            queued = visible
        }
        startIfPossible()
    }

    private func updatePhase() {
        if !reachable {
            phase = .idle
        } else if read != nil {
            phase = .updating
        } else if let deadline, deadline > now() {
            phase = .retryAt(deadline)
        } else if visible, queued {
            phase = .updating
        } else {
            phase = .idle
        }
    }

    private func schedule(_ deadline: Duration) {
        guard alarm == nil else { return }
        let sleepUntil = sleepUntil
        alarm = Task { [weak self] in
            do {
                try await sleepUntil(deadline)
                guard !Task.isCancelled else { return }
                self?.alarm = nil
                self?.retryIfDue()
            } catch {
                if !Task.isCancelled { self?.alarm = nil }
            }
        }
    }

    private func cancelAlarm() {
        alarm?.cancel()
        alarm = nil
    }
}
