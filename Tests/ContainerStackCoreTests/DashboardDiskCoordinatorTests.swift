import Foundation
import Testing

@testable import ContainerStackCore

@MainActor
struct DashboardDiskCoordinatorTests {
    @Test
    func stoppedSocketStaysIdle() async throws {
        let clock = DiskTestClock()
        let coordinator = DashboardDiskCoordinator(
            now: { clock.time }, sleepUntil: { _ in throw CancellationError() },
            request: { throw URLError(.networkConnectionLost) })
        coordinator.setVisible(true)
        #expect(coordinator.phase == .idle)
        coordinator.setRuntime(epoch: 1, reachable: true, root: nil)
        for list in DashboardDiskCoordinator.List.allCases {
            coordinator.publish(list, ids: [], epoch: 1)
        }
        await coordinator.waitForRead()
        #expect(coordinator.phase == .retryAt(.seconds(15)))
        clock.time = .seconds(16)
        coordinator.setRuntime(epoch: 1, reachable: false, root: nil)
        #expect(coordinator.phase == .idle)
    }

    @Test
    func refreshConsumesListWaitAndTracksFirstPublication() async throws {
        let counter = DiskRequestCounter()
        let disk = try JSONDecoder().decode(DashboardDiskUsage.self, from: Data(#"{"LayersSize":7}"#.utf8))
        let coordinator = DashboardDiskCoordinator {
            await counter.record()
            return disk
        }
        coordinator.setRuntime(epoch: 1, reachable: true, root: nil)
        coordinator.setVisible(true)
        coordinator.publish(.containers, ids: ["one"], epoch: 1)
        coordinator.refresh()
        coordinator.publish(.volumes, ids: ["initial"], epoch: 1)
        coordinator.publish(.images, ids: [], epoch: 1)
        await coordinator.waitForRead()
        #expect(coordinator.phase == .idle)
        #expect(await counter.count == 1)
        #expect(coordinator.snapshot?.inventory[.volumes] == nil)

        coordinator.publish(.volumes, ids: ["changed"], epoch: 1)
        try #require(coordinator.phase == .updating)
        await coordinator.waitForRead()
        #expect(await counter.count == 2)
        #expect(coordinator.snapshot?.inventory[.volumes] == ["changed"])
    }

    @Test
    func entryAndRecoveryWaitForListsAndHideLetsReadFinish() async throws {
        let gate = DiskRequestGate()
        let disk = try JSONDecoder().decode(DashboardDiskUsage.self, from: Data(#"{"LayersSize":7}"#.utf8))
        let coordinator = DashboardDiskCoordinator(request: { try await gate.read() })
        coordinator.setVisible(true)
        coordinator.setRuntime(epoch: 1, reachable: true, root: nil)
        coordinator.publish(.containers, ids: ["one"], epoch: 1)
        coordinator.publish(.volumes, ids: nil, epoch: 1)
        #expect(coordinator.phase == .updating)
        coordinator.publish(.images, ids: [], epoch: 1)
        await gate.waitForRequest()
        #expect(coordinator.phase == .updating)
        coordinator.refresh()
        coordinator.publish(.containers, ids: ["one"], epoch: 1)
        coordinator.setVisible(false)
        coordinator.refresh()
        await gate.release(.success(disk))
        await coordinator.waitForRead()
        #expect(coordinator.snapshot?.usage.layersSize == 7)
        #expect(await gate.count == 1)

        coordinator.setRuntime(epoch: 2, reachable: false, root: nil)
        coordinator.setVisible(true)
        coordinator.setRuntime(epoch: 2, reachable: true, root: nil)
        coordinator.publish(.images, ids: ["image"], epoch: 2)
        coordinator.publish(.volumes, ids: [], epoch: 2)
        #expect(await gate.count == 1)
        coordinator.publish(.containers, ids: ["two"], epoch: 2)
        await gate.waitForRequest()
        #expect(coordinator.phase == .updating)
        #expect(coordinator.snapshot?.usage.layersSize == 7)
        await gate.release(.success(disk))
        await coordinator.waitForRead()
        #expect(await gate.count == 2)
        #expect(coordinator.snapshot?.inventory == [.containers: ["two"], .volumes: [], .images: ["image"]])
    }

    @Test
    func automaticFailuresBackOffDespitePublicationsAndRecovery() async throws {
        let gate = DiskRequestGate()
        let clock = DiskTestClock()
        let coordinator = DashboardDiskCoordinator(
            now: { clock.time }, sleepUntil: { _ in throw CancellationError() },
            request: { try await gate.read() })
        coordinator.setVisible(true)
        coordinator.setRuntime(epoch: 1, reachable: true, root: nil)
        for list in DashboardDiskCoordinator.List.allCases {
            coordinator.publish(list, ids: [], epoch: 1)
        }
        let disk = try JSONDecoder().decode(DashboardDiskUsage.self, from: Data(#"{"LayersSize":7}"#.utf8))
        for (index, seconds) in [15, 30, 60, 120, 120].enumerated() {
            await gate.waitForRequest()
            await gate.release(.failure(DockerAPIError.httpStatus(500, message: nil)))
            await coordinator.waitForRead()
            let due = clock.time + .seconds(seconds)
            #expect(coordinator.phase == .retryAt(due))
            #expect(coordinator.snapshot == nil)
            for offset in stride(from: 3, to: seconds, by: 3) {
                clock.time += .seconds(3)
                coordinator.publish(.containers, ids: ["\(index)-\(offset)"], epoch: 1)
                #expect(coordinator.phase == .retryAt(due))
            }
            coordinator.setRuntime(epoch: 1, reachable: false, root: nil)
            #expect(coordinator.phase == .idle)
            coordinator.setRuntime(epoch: 1, reachable: true, root: nil)
            #expect(coordinator.phase == .retryAt(due))
            #expect(await gate.count == index + 1)
            clock.time = due
            coordinator.retryIfDue()
        }
        await gate.waitForRequest()
        await gate.release(.failure(DockerAPIError.invalidResponseBody))
        await coordinator.waitForRead()
        coordinator.refresh()
        await gate.waitForRequest()
        await gate.release(.success(disk))
        await coordinator.waitForRead()
        #expect(coordinator.snapshot?.usage.layersSize == 7)
        #expect(coordinator.phase == .idle)
        coordinator.refresh()
        await gate.waitForRequest()
        await gate.release(.failure(URLError(.timedOut)))
        await coordinator.waitForRead()
        #expect(coordinator.phase == .retryAt(clock.time + .seconds(15)))
    }
}

@MainActor
private final class DiskTestClock {
    var time: Duration = .zero
}

private actor DiskRequestCounter {
    private(set) var count = 0

    func record() { count += 1 }
}

private actor DiskRequestGate {
    private var request: CheckedContinuation<DashboardDiskUsage, any Error>?
    private var waiter: CheckedContinuation<Void, Never>?
    private(set) var count = 0

    func read() async throws -> DashboardDiskUsage {
        count += 1
        return try await withCheckedThrowingContinuation {
            request = $0
            waiter?.resume()
            waiter = nil
        }
    }

    func waitForRequest() async {
        if request == nil { await withCheckedContinuation { waiter = $0 } }
    }

    func release(_ result: Result<DashboardDiskUsage, any Error>) {
        let current = request
        request = nil
        current?.resume(with: result)
    }
}

extension DashboardDiskCoordinatorTests {
    @Test
    func reentryKeepsMeasurementAndCoalescesOnlyChangedKnownLists() async throws {
        let gate = DiskRequestGate()
        let disk = try JSONDecoder().decode(DashboardDiskUsage.self, from: Data(#"{"LayersSize":7}"#.utf8))
        let measuredAt = Date(timeIntervalSince1970: 123)
        let coordinator = DashboardDiskCoordinator(
            now: { .zero }, wallNow: { measuredAt },
            sleepUntil: { _ in throw CancellationError() }, request: { try await gate.read() })
        coordinator.setRuntime(epoch: 1, reachable: true, root: nil)
        coordinator.publish(.images, ids: [], epoch: 1)
        coordinator.publish(.volumes, ids: nil, epoch: 1)
        coordinator.publish(.containers, ids: ["a"], epoch: 1)
        coordinator.setVisible(true)
        await gate.waitForRequest()
        await gate.release(.success(disk))
        await coordinator.waitForRead()
        #expect(coordinator.snapshot?.inventory[.volumes] == nil)

        coordinator.setVisible(false)
        coordinator.publish(.containers, ids: ["b"], epoch: 1)
        coordinator.setVisible(true)
        await gate.waitForRequest()
        #expect(coordinator.snapshot?.measuredAt == measuredAt)
        #expect(coordinator.phase == .updating)
        #expect(coordinator.stale)
        coordinator.publish(.containers, ids: ["b"], epoch: 1)
        coordinator.publish(.volumes, ids: ["first-known"], epoch: 1)
        await gate.release(.success(disk))
        await coordinator.waitForRead()
        #expect(coordinator.phase == .idle)
        #expect(await gate.count == 2)

        coordinator.publish(.containers, ids: ["c"], epoch: 1)
        await gate.waitForRequest()
        coordinator.publish(.containers, ids: ["d"], epoch: 1)
        coordinator.publish(.images, ids: ["change"], epoch: 1)
        await gate.release(.success(disk))
        await gate.waitForRequest()
        await gate.release(.success(disk))
        await coordinator.waitForRead()
        #expect(await gate.count == 4)
        #expect(coordinator.snapshot?.inventory[.containers] == ["d"])
        #expect(coordinator.snapshot?.inventory[.images] == ["change"])
    }
}

extension DashboardDiskCoordinatorTests {
    @Test
    func recoveryAlarmExpiresWhileNewEpochListsArePending() async throws {
        let gate = DiskRequestGate()
        let timer = DiskRetryGate()
        let clock = DiskTestClock()
        let coordinator = DashboardDiskCoordinator(
            now: { clock.time }, sleepUntil: { await timer.sleep(until: $0) },
            request: { try await gate.read() })
        let disk = try JSONDecoder().decode(DashboardDiskUsage.self, from: Data(#"{"LayersSize":7}"#.utf8))
        coordinator.setRuntime(epoch: 1, reachable: true, root: nil)
        for list in DashboardDiskCoordinator.List.allCases {
            coordinator.publish(list, ids: [], epoch: 1)
        }
        coordinator.setVisible(true)
        await gate.waitForRequest()
        await gate.release(.failure(URLError(.networkConnectionLost)))
        await coordinator.waitForRead()
        let due = await timer.deadline()

        coordinator.setRuntime(epoch: 1, reachable: false, root: nil)
        await timer.wake()
        coordinator.setRuntime(epoch: 2, reachable: true, root: nil)
        #expect(coordinator.phase == .retryAt(due))
        clock.time = due
        await timer.wake()
        await coordinator.waitForRetryAlarm()
        #expect(coordinator.phase == .updating)
        #expect(await gate.count == 1)

        for list in DashboardDiskCoordinator.List.allCases {
            coordinator.publish(list, ids: [], epoch: 2)
        }
        await gate.waitForRequest()
        await gate.release(.success(disk))
        await coordinator.waitForRead()
        #expect(await gate.count == 2)
    }

    @Test
    func timerRetriesWhenVisibleAndDoesNotStartHiddenWork() async throws {
        let gate = DiskRequestGate()
        let timer = DiskRetryGate()
        let clock = DiskTestClock()
        let coordinator = DashboardDiskCoordinator(
            now: { clock.time }, sleepUntil: { await timer.sleep(until: $0) },
            request: { try await gate.read() })
        let disk = try JSONDecoder().decode(DashboardDiskUsage.self, from: Data(#"{"LayersSize":7}"#.utf8))
        coordinator.setRuntime(epoch: 1, reachable: true, root: nil)
        for list in DashboardDiskCoordinator.List.allCases {
            coordinator.publish(list, ids: [], epoch: 1)
        }
        coordinator.setVisible(true)
        await gate.waitForRequest()
        await gate.release(.failure(URLError(.networkConnectionLost)))
        await coordinator.waitForRead()
        #expect(await timer.deadline() == .seconds(15))
        clock.time = .seconds(15)
        await timer.wake()
        await gate.waitForRequest()
        #expect(await gate.count == 2)

        await gate.release(.failure(URLError(.networkConnectionLost)))
        await coordinator.waitForRead()
        #expect(await timer.deadline() == .seconds(45))
        coordinator.setVisible(false)
        clock.time = .seconds(45)
        await timer.wake()
        coordinator.refresh()
        #expect(await gate.count == 2)

        coordinator.setVisible(true)
        await gate.waitForRequest()
        await gate.release(.success(disk))
        await coordinator.waitForRead()
        #expect(await gate.count == 3)
    }
}

private actor DiskRetryGate {
    private var alarm: (Duration, CheckedContinuation<Void, Never>)?
    private var waiter: CheckedContinuation<Duration, Never>?
    private var wakePending = false

    func sleep(until deadline: Duration) async {
        if wakePending {
            wakePending = false
            return
        }
        await withCheckedContinuation {
            alarm = (deadline, $0)
            waiter?.resume(returning: deadline)
            waiter = nil
        }
    }

    func deadline() async -> Duration {
        if let alarm { return alarm.0 }
        return await withCheckedContinuation { waiter = $0 }
    }

    func wake() {
        guard let current = alarm else {
            wakePending = true
            return
        }
        alarm = nil
        current.1.resume()
    }
}
