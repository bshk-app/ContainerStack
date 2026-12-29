import Foundation
import Testing

@testable import ContainerStackCore

struct DashboardTickerTests {
    @Test
    func tickerStartsImmediatelyOnVisibilityAndSocketRecovery() async throws {
        let probe = DashboardTickerProbe()
        let watchdog = probe.watchdog()
        let sampler = probe.sampler()
        let vm = DashboardSamplerTests.vm("ticker")
        let start = probe.clock.now
        await sampler.configure(runtime: "runtime", visible: false, targets: [vm])
        let reader = probe.observe(await sampler.rounds(), as: "observer")
        defer {
            reader.cancel()
            watchdog.cancel()
            probe.stop()
        }
        var events = probe.events.stream.makeAsyncIterator()

        await sampler.configure(runtime: "runtime", visible: true, targets: [vm])
        #expect(await Self.nextAction(&events) == .request(start))
        #expect(await Self.nextAction(&events) == .sleep(start + .seconds(5)))

        probe.clock.advance(2)
        await sampler.configure(runtime: "runtime", visible: true, socketAvailable: false, targets: [vm])
        probe.clock.advance(1)
        await sampler.configure(runtime: "runtime", visible: true, targets: [vm])
        #expect(await Self.nextAction(&events) == .request(start + .seconds(3)))
        #expect(await Self.nextAction(&events) == .sleep(start + .seconds(8)))
    }

    @Test
    func endingStreamCancelsHeldRequestAndAddsGap() async throws {
        let probe = DashboardTickerProbe(holdRequest: 3)
        let watchdog = probe.watchdog()
        let sampler = probe.sampler()
        let vm = DashboardSamplerTests.vm("held")
        let start = probe.clock.now
        let reader = probe.observe(await sampler.rounds(), as: "observer")
        defer {
            reader.cancel()
            watchdog.cancel()
            probe.stop()
        }
        var events = probe.events.stream.makeAsyncIterator()

        await sampler.configure(runtime: "runtime", visible: true, targets: [vm])
        for offset in [0, 5] {
            #expect(await Self.nextAction(&events) == .request(start + .seconds(offset)))
            #expect(await Self.nextAction(&events) == .sleep(start + .seconds(offset + 5)))
            probe.clock.advance(5)
            await probe.wake()
        }
        #expect(await Self.nextAction(&events) == .request(start + .seconds(10)))
        #expect(await sampler.history.last?.cores == 0)

        reader.cancel()
        #expect(await Self.nextAction(&events) == .requestCancelled)
        let gap = try #require(await sampler.history.last)
        #expect(gap.time == start + .seconds(10))
        #expect(gap.cores == nil)
    }

    @Test
    func nextRoundsCallFinishesOldStreamAndPublishesToReplacement() async {
        let probe = DashboardTickerProbe()
        let watchdog = probe.watchdog()
        let sampler = probe.sampler()
        let vm = DashboardSamplerTests.vm("replacement")
        let start = probe.clock.now
        let old = probe.observe(await sampler.rounds(), as: "old")
        defer {
            old.cancel()
            watchdog.cancel()
            probe.stop()
        }
        var events = probe.events.stream.makeAsyncIterator()
        await sampler.configure(runtime: "runtime", visible: true, targets: [vm])
        var firstEvents = Set<DashboardTickerProbe.Event>()
        while let event = await events.next() {
            firstEvents.insert(event)
            if firstEvents.contains(.round("old")), firstEvents.contains(.sleep(start + .seconds(5))) { break }
        }
        #expect(firstEvents.contains(.round("old")))
        #expect(firstEvents.contains(.sleep(start + .seconds(5))))

        probe.clock.advance(5)
        let new = probe.observe(await sampler.rounds(), as: "replacement")
        defer { new.cancel() }
        var replacementEvents = Set<DashboardTickerProbe.Event>()
        while let event = await events.next() {
            replacementEvents.insert(event)
            if replacementEvents.contains(.ended("old")), replacementEvents.contains(.round("replacement")) { break }
        }
        #expect(replacementEvents.contains(.ended("old")))
        #expect(replacementEvents.contains(.round("replacement")))
    }

    private static func nextAction(_ events: inout AsyncStream<DashboardTickerProbe.Event>.Iterator) async
        -> DashboardTickerProbe.Event?
    {
        while let event = await events.next() {
            switch event {
            case .request, .sleep, .requestCancelled: return event
            case .round, .ended: continue
            }
        }
        return nil
    }
}

private actor DashboardTickerProbe {
    enum Event: Hashable, Sendable {
        case request(ContinuousClock.Instant)
        case sleep(ContinuousClock.Instant)
        case requestCancelled
        case round(String)
        case ended(String)
    }

    private enum WaitKind { case request, sleep }

    private struct Waiter {
        let kind: WaitKind
        let continuation: CheckedContinuation<Void, any Error>
    }

    let clock = DashboardTestClock()
    let events = AsyncStream<Event>.makeStream()
    private let holdRequest: Int?
    private var requestCount = 0
    private var waiters: [UUID: Waiter] = [:]
    private var stopped = false

    init(holdRequest: Int? = nil) {
        self.holdRequest = holdRequest
    }

    nonisolated func sampler() -> DashboardSampler {
        let start = clock.now
        return DashboardSampler(
            now: { self.clock.now },
            sleepUntil: { try await self.sleep(until: $0) },
            hostCPUCount: 8,
            request: { try await self.request($0, start: start) }
        )
    }

    nonisolated func observe(_ stream: AsyncStream<DashboardRound>, as name: String) -> Task<Void, Never> {
        Task {
            for await _ in stream { events.continuation.yield(.round(name)) }
            events.continuation.yield(.ended(name))
        }
    }

    nonisolated func watchdog() -> DispatchWorkItem {
        let watchdog = DispatchWorkItem { self.stop() }
        DispatchQueue.global().asyncAfter(deadline: .now() + .seconds(25), execute: watchdog)
        return watchdog
    }

    nonisolated func stop() {
        events.continuation.finish()
        Task { await releaseAll() }
    }

    func wake() {
        let ready = waiters.filter { $0.value.kind == .sleep }
        for (id, waiter) in ready {
            waiters[id] = nil
            waiter.continuation.resume()
        }
    }

    private func sleep(until deadline: ContinuousClock.Instant) async throws {
        events.continuation.yield(.sleep(deadline))
        try await suspend(.sleep)
    }

    private func request(_ target: DashboardTarget, start: ContinuousClock.Instant) async throws -> DashboardStats {
        let now = clock.now
        requestCount += 1
        events.continuation.yield(.request(now))
        if requestCount == holdRequest {
            do {
                try await suspend(.request)
            } catch {
                if Task.isCancelled { events.continuation.yield(.requestCancelled) }
                throw error
            }
        }
        return DashboardSamplerTests.stats(target, at: (now - start).secondsAsDouble)
    }

    private func suspend(_ kind: WaitKind) async throws {
        guard !stopped else { throw CancellationError() }
        try Task.checkCancellation()
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { waiters[id] = Waiter(kind: kind, continuation: $0) }
        } onCancel: {
            Task { await self.cancel(id) }
        }
    }

    private func cancel(_ id: UUID) {
        waiters.removeValue(forKey: id)?.continuation.resume(throwing: CancellationError())
    }

    private func releaseAll() {
        stopped = true
        for waiter in waiters.values { waiter.continuation.resume(throwing: CancellationError()) }
        waiters.removeAll()
    }
}
