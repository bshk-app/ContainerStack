import Foundation
import Synchronization
import Testing

@testable import ContainerStackCore

actor DashboardTestRequests {
    private(set) var counts: [DashboardTarget: Int] = [:]
    private var gate: [CheckedContinuation<Void, Never>] = []
    private var reached: CheckedContinuation<Void, Never>?
    private var opened = false

    func record(_ target: DashboardTarget) {
        counts[target, default: 0] += 1
    }

    func hold(_ target: DashboardTarget, untilCount count: Int) async {
        record(target)
        if gate.count + 1 == count {
            reached?.resume()
            reached = nil
        }
        guard !opened else { return }
        await withCheckedContinuation { gate.append($0) }
    }

    func waitForPending(_ count: Int) async {
        if gate.count >= count || opened { return }
        await withCheckedContinuation { reached = $0 }
    }

    func release() {
        opened = true
        for waiter in gate { waiter.resume() }
        gate.removeAll()
        reached?.resume()
        reached = nil
    }
}

final class DashboardTestClock: Sendable {
    private let time = Mutex(ContinuousClock.now)
    var now: ContinuousClock.Instant { time.withLock { $0 } }

    func advance(_ seconds: Int) {
        time.withLock { $0 += .seconds(seconds) }
    }
}

struct DashboardSamplerTests {
    static func vm(_ name: String, start: String? = nil) -> DashboardVM {
        DashboardVM(target: .init(requestName: name, expectedDockerID: "id-\(name)"), startIdentity: start)
    }

    static func stats(
        _ target: DashboardTarget, at second: Double, cpu: UInt64? = 10,
        rx: UInt64? = 0, tx: UInt64? = 0, read: UInt64? = 0, write: UInt64? = 0
    ) -> DashboardStats {
        DashboardStats(
            id: target.expectedDockerID, read: Date(timeIntervalSince1970: second),
            counters: .init(cpu: cpu, rx: rx, tx: tx, blockRead: read, blockWrite: write),
            memoryUsage: 100
        )
    }

    @Test func hiddenTargetChurnKeepsRecentMeasuredCPUHistoryAndOneGap() async throws {
        let clock = DashboardTestClock()
        let start = clock.now
        let vm = Self.vm("worker")
        let sampler = DashboardSampler(
            now: { clock.now }, hostCPUCount: 8,
            request: { Self.stats($0, at: (clock.now - start).secondsAsDouble) })
        await sampler.configure(runtime: "runtime", visible: true, targets: [vm])
        _ = try #require(await sampler.sample())
        for _ in 1...4 {
            clock.advance(5)
            _ = try #require(await sampler.sample())
        }
        let measured = await sampler.history.filter { $0.cores != nil }
        #expect(measured.count == 4)
        clock.advance(1)
        await sampler.configure(runtime: "runtime", visible: false, targets: [vm])
        for index in 0..<100 {
            clock.advance(index % 5 < 2 ? 3 : 2)
            await sampler.configure(runtime: "runtime", visible: false, targets: [Self.vm("worker-\(index)")])
        }
        await sampler.configure(runtime: "runtime", visible: true, targets: [vm])
        let history = await sampler.history
        #expect(history.filter { $0.cores != nil } == measured)
        #expect(history.filter { $0.time > measured.last?.time ?? start }.map(\.cores) == [nil])
    }

    @Test func visibleTargetChurnKeepsTheFirstMeasurementAt295Seconds() async throws {
        let clock = DashboardTestClock()
        let start = clock.now
        let vms = (0...60).map { Self.vm("worker-\($0)") }
        var targets = Set(vms)
        let sampler = DashboardSampler(
            now: { clock.now }, hostCPUCount: 8,
            request: { Self.stats($0, at: (clock.now - start).secondsAsDouble) })
        await sampler.configure(runtime: "runtime", visible: true, targets: targets)
        _ = try #require(await sampler.sample())
        clock.advance(5)
        let first = try #require(await sampler.sample())
        let firstMeasured = try #require(first.history.last)
        #expect(firstMeasured.cores != nil)
        for vm in vms.dropLast(2) {
            clock.advance(1)
            targets.remove(vm)
            await sampler.configure(runtime: "runtime", visible: true, targets: targets)
            clock.advance(4)
            _ = try #require(await sampler.sample())
        }
        #expect(clock.now - firstMeasured.time == .seconds(295))
        let history = await sampler.history
        #expect(history.contains(firstMeasured))
        #expect(history.filter { $0.cores != nil }.count == 60)
    }

    @Test(.timeLimit(.minutes(1)))
    func inFlightStatsReplyFollowsTheDiscoveredIdentity() async throws {
        let clock = DashboardTestClock()
        let requests = DashboardTestRequests()
        let old = Self.vm("worker")
        let known = Self.vm("worker", start: "A")
        let sampler = DashboardSampler(
            now: { clock.now }, hostCPUCount: 8,
            request: { target in
                await requests.hold(target, untilCount: 1)
                return Self.stats(target, at: 0)
            })
        await sampler.configure(runtime: "runtime", visible: true, targets: [old])
        let pending = Task { await sampler.sample() }
        let watchdog = DispatchWorkItem { Task { await requests.release() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + .seconds(25), execute: watchdog)
        defer { watchdog.cancel() }
        await requests.waitForPending(1)
        #expect(await requests.counts[old.target] == 1)
        await sampler.configure(runtime: "runtime", visible: true, targets: [known])
        await requests.release()
        let round = try #require(await pending.value)
        #expect(round.measurements[old] == nil)
        #expect(round.measurements[known]?.stats?.memoryUsage == 100)
        #expect(await requests.counts[known.target] == 1)
    }

    @Test(arguments: [false, true])
    func backoffFollowsDiscoveryAndClearsOnReplacement(replaced: Bool) async throws {
        let clock = DashboardTestClock()
        let start = clock.now
        let requests = DashboardTestRequests()
        let old = Self.vm("worker", start: replaced ? "A" : nil)
        let new = Self.vm("worker", start: replaced ? "B" : "A")
        let sampler = DashboardSampler(
            now: { clock.now }, hostCPUCount: 8,
            request: { target in
                await requests.record(target)
                if clock.now == start { throw UnixSocketError.timedOut }
                return Self.stats(target, at: (clock.now - start).secondsAsDouble)
            })
        await sampler.configure(runtime: "runtime", visible: true, targets: [old])
        let first = try #require(await sampler.sample())
        #expect(first.measurements[old]?.retryAt == start + .seconds(10))
        clock.advance(1)
        await sampler.configure(runtime: "runtime", visible: true, targets: [new])
        clock.advance(4)
        let next = try #require(await sampler.sample())
        let measurement = try #require(next.measurements[new])
        #expect(measurement.retryAt == (replaced ? nil : start + .seconds(10)))
        #expect(measurement.stats?.memoryUsage == (replaced ? 100 : nil))
        #expect(await requests.counts[new.target] == (replaced ? 2 : 1))
        if !replaced {
            clock.advance(5)
            #expect(await sampler.sample()?.measurements[new]?.stats?.memoryUsage == 100)
            #expect(await requests.counts[new.target] == 2)
        }
    }

    @Test func firstTargetsDoNotInheritAnEmptyRoundDeadlineAndLaterJoinKeepsCadence() async throws {
        let clock = DashboardTestClock()
        let start = clock.now
        let requests = DashboardTestRequests()
        let vms = Set((1...6).map { Self.vm("worker-\($0)") })
        let newcomer = Self.vm("new-worker")
        let sampler = DashboardSampler(
            now: { clock.now }, hostCPUCount: 8,
            request: { target in
                await requests.record(target)
                let elapsed = Int((clock.now - start).components.seconds)
                return Self.stats(target, at: Double(elapsed), cpu: UInt64(elapsed) * 100_000_000)
            })
        await sampler.configure(runtime: "runtime", visible: true, targets: [])
        #expect(await sampler.sample() == nil)
        clock.advance(1)
        await sampler.configure(runtime: "runtime", visible: true, targets: vms)
        let first = try #require(await sampler.sample())
        #expect(first.measurements.count == 6)
        #expect(first.measurements.values.allSatisfy { $0.stats != nil && $0.rates.cpuCores == nil })

        clock.advance(2)
        await sampler.configure(runtime: "runtime", visible: true, targets: vms.union([newcomer]))
        #expect(await sampler.sample() == nil)
        #expect(await requests.counts[newcomer.target] == nil)
        clock.advance(3)
        let next = try #require(await sampler.sample())
        for vm in vms { #expect(next.measurements[vm]?.rates.cpuCores == 0.1) }
        #expect(next.measurements[newcomer]?.stats != nil)
        #expect(next.measurements[newcomer]?.rates.cpuCores == nil)
    }

    @Test func firstTargetAfterEmptySamplesBeforeTheOldDeadline() async throws {
        let clock = DashboardTestClock()
        let sampler = DashboardSampler(
            now: { clock.now }, hostCPUCount: 8, request: { Self.stats($0, at: 0) })
        let first = Self.vm("first")
        await sampler.configure(runtime: "runtime", visible: true, targets: [first])
        _ = try #require(await sampler.sample())
        clock.advance(1)
        await sampler.configure(runtime: "runtime", visible: true, targets: [])
        let second = Self.vm("second")
        await sampler.configure(runtime: "runtime", visible: true, targets: [second])
        let round = try #require(await sampler.sample())
        #expect(round.measurements[second]?.stats != nil)
    }

    @Test
    func allTargetsTimeOutAndRecoverIndependentlyWithoutRetryStorm() async throws {
        let clock = DashboardTestClock()
        let start = clock.now
        let requests = DashboardTestRequests()
        let vms = Set(["one", "two", "three"].map { Self.vm($0) })
        let recovery: [String: Int] = ["one": 10, "two": 30, "three": 130]
        let sampler = DashboardSampler(
            now: { clock.now }, hostCPUCount: 8,
            request: { target in
                let age = Int((clock.now - start).components.seconds)
                if age == 0 {
                    await requests.hold(target, untilCount: vms.count)
                } else {
                    await requests.record(target)
                }
                if age < recovery[target.requestName, default: 0] { throw UnixSocketError.timedOut }
                return Self.stats(target, at: Double(age))
            })
        await sampler.configure(runtime: "runtime", visible: true, targets: vms)
        let first = Task { await sampler.sample() }
        let watchdog = DispatchWorkItem { Task { await requests.release() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + .seconds(25), execute: watchdog)
        await requests.waitForPending(vms.count)
        #expect(await requests.counts.count == vms.count)
        #expect(await sampler.sample() == nil)
        await requests.release()
        watchdog.cancel()

        let failed = try #require(await first.value)
        #expect(failed.measurements.values.allSatisfy { $0.retryAt == start + .seconds(10) })
        #expect(failed.history.last?.cores == nil)
        for age in stride(from: 5, through: 135, by: 5) {
            clock.advance(5)
            let round = try #require(await sampler.sample())
            for vm in vms {
                let recovered = recovery[vm.target.requestName, default: 0]
                let measurement = try #require(round.measurements[vm])
                if age == recovered { #expect(measurement.stats != nil && measurement.rates.cpuCores == nil) }
                if age > recovered { #expect(measurement.rates.cpuCores == 0) }
                if vm.target.requestName == "three", age < recovered {
                    let next = [10, 30, 70, 130].first { $0 > age }
                    #expect(measurement.retryAt == next.map { start + .seconds($0) })
                }
            }
        }
        #expect(await requests.counts[Self.vm("three").target] == 6)
        #expect(await requests.counts[Self.vm("two").target] == 24)
        #expect(await requests.counts[Self.vm("one").target] == 27)
    }

    @Test
    func ratesUseElapsedTimeAndKeepZeroDistinctFromMissing() async throws {
        let clock = DashboardTestClock()
        let vm = Self.vm("counter")
        let feed = StatsFeed([
            Self.stats(vm.target, at: 0, cpu: 0, rx: nil, write: nil),
            Self.stats(vm.target, at: 6, cpu: 90_000_000_000, rx: 0, write: 0),
            Self.stats(vm.target, at: 11, cpu: 90_000_000_000, rx: 50, write: 25),
            Self.stats(vm.target, at: 18, cpu: 91_000_000_000, rx: 50, write: 25),
            Self.stats(vm.target, at: 23, cpu: 141_000_000_000, rx: 50, write: 25),
            Self.stats(vm.target, at: 28, cpu: 142_000_000_000, rx: 50, write: 25),
            Self.stats(vm.target, at: 33, cpu: 144_000_000_000, rx: 50, write: 25),
        ])
        let sampler = DashboardSampler(now: { clock.now }, hostCPUCount: 8, request: { _ in try await feed.next() })
        await sampler.configure(runtime: "runtime", visible: true, targets: [vm])
        for (cpu, network, block) in [
            (nil, nil, nil), (nil, nil, nil), (0, 10, 5), (nil, nil, nil),
            (nil, 0, 0), (nil, 0, 0), (0.4, 0, 0),
        ] as [(Double?, Double?, Double?)] {
            let round = try #require(await sampler.sample())
            let rates = try #require(round.measurements[vm]?.rates)
            #expect(rates.cpuCores == cpu)
            #expect(rates.networkBytesPerSecond == network)
            #expect(rates.blockBytesPerSecond == block)
            #expect(round.network.bytesPerSecond == network)
            #expect(round.network.isComplete == (network != nil))
            #expect(round.block.bytesPerSecond == block)
            #expect(round.block.isComplete == (block != nil))
            clock.advance(5)
        }
    }

    @Test
    func usesBridgeTimeAtClockToleranceAndClearsRegressingDirection() async throws {
        let clock = DashboardTestClock()
        let vm = Self.vm("elapsed")
        let feed = StatsFeed([
            Self.stats(vm.target, at: 0, cpu: 1, rx: 100, read: 20),
            Self.stats(vm.target, at: 6, cpu: 6_000_000_001, rx: 112, read: 26),
            Self.stats(vm.target, at: 11, cpu: 6_000_000_001, rx: 111, read: 26),
            Self.stats(vm.target, at: 16, cpu: 6_000_000_001, rx: 120, read: 26),
            Self.stats(vm.target, at: 21, cpu: 6_000_000_001, rx: 125, read: 26),
        ])
        let sampler = DashboardSampler(now: { clock.now }, hostCPUCount: 8, request: { _ in try await feed.next() })
        await sampler.configure(runtime: "runtime", visible: true, targets: [vm])
        for (cpu, network, block) in [
            (nil, nil, nil), (1, 2, 1), (0, nil, 0), (0, nil, 0), (0, 1, 0),
        ] as [(Double?, Double?, Double?)] {
            let round = try #require(await sampler.sample())
            let rates = try #require(round.measurements[vm]?.rates)
            #expect(rates.cpuCores == cpu)
            #expect(rates.networkBytesPerSecond == network)
            #expect(rates.blockBytesPerSecond == block)
            clock.advance(5)
        }
    }

    @Test
    func lateRoundSkipsMissedTickAndRetainsDelayAfterHTTPFailure() async throws {
        let clock = DashboardTestClock()
        let start = clock.now
        let vm = Self.vm("slow")
        let sampler = DashboardSampler(
            now: { clock.now }, hostCPUCount: 8,
            request: { target in
                let age = Int((clock.now - start).components.seconds)
                if age == 0 { throw UnixSocketError.timedOut }
                if age == 10 { throw DockerAPIError.httpStatus(500, message: nil) }
                if age == 20 { clock.advance(6) }
                return Self.stats(target, at: (clock.now - start).secondsAsDouble)
            })
        await sampler.configure(runtime: "runtime", visible: true, targets: [vm])
        #expect(await sampler.sample()?.measurements[vm]?.retryAt == start + .seconds(10))
        clock.advance(10)
        #expect(await sampler.sample()?.measurements[vm]?.retryAt == start + .seconds(20))
        clock.advance(10)
        #expect(await sampler.sample()?.measurements[vm]?.stats?.memoryUsage == 100)
        #expect(await sampler.sample() == nil)
        clock.advance(4)
        #expect(await sampler.sample()?.measurements[vm]?.rates.cpuCores == nil)
        clock.advance(5)
        #expect(await sampler.sample()?.measurements[vm]?.rates.cpuCores == 0)
    }

    @Test
    func delayedTickDoesNotCauseASecondRoundInLessThanFiveSeconds() async {
        let clock = DashboardTestClock()
        let start = clock.now
        let vm = Self.vm("late")
        let requests = DashboardTestRequests()
        let sampler = DashboardSampler(
            now: { clock.now }, hostCPUCount: 8,
            request: { target in
                await requests.record(target)
                return Self.stats(target, at: (clock.now - start).secondsAsDouble)
            })
        await sampler.configure(runtime: "runtime", visible: true, targets: [vm])
        #expect(await sampler.sample() != nil)
        clock.advance(9)
        #expect(await sampler.sample() != nil)
        clock.advance(1)
        #expect(await sampler.sample() == nil)
        clock.advance(4)
        #expect(await sampler.sample() != nil)
        #expect(await requests.counts[vm.target] == 3)
    }

    @Test
    func socketRecoveryStartsImmediatelyAndPreservesPerTargetBackoff() async throws {
        let clock = DashboardTestClock()
        let start = clock.now
        let vm = Self.vm("recover")
        let requests = DashboardTestRequests()
        let sampler = DashboardSampler(
            now: { clock.now }, hostCPUCount: 8,
            request: { target in
                await requests.record(target)
                if clock.now == start { throw UnixSocketError.timedOut }
                return Self.stats(target, at: (clock.now - start).secondsAsDouble)
            })
        await sampler.configure(runtime: "runtime", visible: true, targets: [vm])
        let first = try #require(await sampler.sample())
        #expect(await sampler.isCurrent(first))
        clock.advance(1)
        await sampler.configure(runtime: "runtime", visible: true, socketAvailable: false, targets: [vm])
        #expect(await sampler.sample() == nil)
        #expect(!(await sampler.isCurrent(first)))
        clock.advance(4)
        await sampler.configure(runtime: "runtime", visible: true, targets: [vm])
        let waiting = try #require(await sampler.sample())
        #expect(waiting.measurements[vm]?.retryAt == start + .seconds(10))
        #expect(await requests.counts[vm.target] == 1)
        clock.advance(5)
        let recovered = try #require(await sampler.sample())
        #expect(recovered.measurements[vm]?.stats?.memoryUsage == 100)
        #expect(recovered.measurements[vm]?.rates.cpuCores == nil)
        #expect(await requests.counts[vm.target] == 2)
    }

    @Test
    func visibilityRuntimeAndInventoryChangesDiscardStaleRepliesAndAgeHistory() async throws {
        let clock = DashboardTestClock()
        let requests = DashboardTestRequests()
        let vm = Self.vm("churn", start: "original")
        let start = clock.now
        let sampler = DashboardSampler(
            now: { clock.now }, hostCPUCount: 8,
            request: { target in
                await requests.hold(target, untilCount: 1)
                return Self.stats(target, at: (clock.now - start).secondsAsDouble)
            })
        await sampler.configure(runtime: "first", visible: true, targets: [vm])
        let stale = Task { await sampler.sample() }
        let watchdog = DispatchWorkItem { Task { await requests.release() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + .seconds(25), execute: watchdog)
        await requests.waitForPending(1)
        await sampler.configure(runtime: "second", visible: true, targets: [vm])
        #expect(await sampler.sample() == nil)
        await requests.release()
        watchdog.cancel()
        #expect(await stale.value == nil)
        let round = try #require(await sampler.sample())
        #expect(round.measurements[vm]?.rates.cpuCores == nil)
        for _ in 0..<62 {
            clock.advance(5)
            _ = await sampler.sample()
        }
        let full = await sampler.history
        #expect(full.count == 60)
        #expect(full.last?.cores == 0)
        let restart = Self.vm("churn", start: "restart")
        await sampler.configure(runtime: "second", visible: true, targets: [restart])
        clock.advance(5)
        let newRound = try #require(await sampler.sample())
        #expect(newRound.history.last?.cores == nil)
        #expect(newRound.measurements[restart]?.rates.cpuCores == nil)
        await sampler.configure(runtime: "second", visible: false, targets: [restart])
        clock.advance(301)
        #expect(await sampler.sample() == nil)
        await sampler.configure(runtime: "second", visible: true, targets: [])
        #expect(await sampler.sample() == nil)
        #expect(await sampler.history.isEmpty)
        #expect(await requests.counts[vm.target] == 65)
    }
}

private actor StatsFeed {
    private var stats: [DashboardStats]

    init(_ stats: [DashboardStats]) { self.stats = stats }

    func next() throws -> DashboardStats {
        guard !stats.isEmpty else { throw DockerAPIError.invalidResponseBody }
        return stats.removeFirst()
    }
}
