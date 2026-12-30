import ContainerStackCore
import Foundation
import Observation
import Synchronization
import Testing

@testable import ContainerStackApp

@MainActor @Suite(.timeLimit(.minutes(1)))
struct DashboardLiveMetricsTests {
    @Test func builderCadenceUsesOnlyThePluginListAndStopsOnHide() async throws {
        let clock = DashboardIntegrationClock()
        let transport = DashboardIntegrationTransport()
        let status = DashboardIntegrationStatus()
        let model = makeModel(clock: clock, transport: transport)
        model.setRuntime(.init(state: .running, executable: "/fixture/container"))
        #expect(await transport.lists == [])
        show(model, status: status, clock: clock)
        defer { hide(model) }

        await transport.gates.waitUntilEntered("list")
        for tick in 1...3 {
            await clock.waitForSleeper(at: clock.now + .seconds(5))
            await clock.advance(5)
            await transport.gates.waitUntilEntered("list", count: tick + 1)
        }
        let paths = await transport.lists
        #expect(paths.count == 4)
        #expect(paths.allSatisfy { $0.contains("all=1") && $0.contains("plugin") && $0.contains("builder") })
        #expect(await transport.timeouts.allSatisfy { $0 == .seconds(4) })

        let next = clock.now + .seconds(5)
        await clock.waitForSleeper(at: next, count: 2)
        hide(model)
        await clock.waitForCancellation(at: next, count: 2)
        #expect(await clock.activeSleeps == 0)
        await clock.advance(30)
        model.refresh()
        #expect(await transport.lists.count == 4)
    }

    @Test func visibleDashboardConsumesPublishedNodeAndListsNewBuilderIndependently() async throws {
        let clock = DashboardIntegrationClock()
        let transport = DashboardIntegrationTransport()
        let model = makeModel(clock: clock, transport: transport)
        let status = DashboardIntegrationStatus()
        model.setRuntime(.init(state: .running, executable: "/fixture/container"))
        show(model, status: status, clock: clock)
        defer { hide(model) }
        await awaitDashboardValue { model.builders != nil }

        let records = try KubernetesCluster.decodeList(
            Data(
                """
                [{"configuration":{"name":"dev","kubernetesVersion":"1.33","remove":false,"sharedImageStore":false,
                  "creationDate":"2026-12-28T00:00:00Z","nodes":[{"name":"dev-worker","roles":["worker"]}]},
                  "status":{"state":"running","nodes":[{"name":"dev-worker","status":"running"}]}}]
                """.utf8))
        let node = try JSONDecoder().decode(
            DockerContainerSummary.self, from: Data(#"{"Id":"node","Names":["/dev-worker"],"State":"running"}"#.utf8))
        model.setInventory(
            .init(containers: [], networks: [], images: [], volumes: [], clusters: records, nodes: [node]))
        let before = model.presentation(runtime: .running)
        #expect(before.running.first?.children.first?.target == .node(cluster: "dev", name: "dev-worker"))
        #expect(!before.running.contains { $0.target == .appleBuilder })

        await transport.setBuilderPresent()
        await clock.waitForSleeper(at: clock.now + .seconds(5))
        await clock.advance(5)
        await awaitDashboardValue { model.builders?.count == 1 }
        let after = model.presentation(runtime: .running)
        #expect(after.running.contains { $0.target == .appleBuilder })
        #expect(after.running.contains { $0.target == .cluster("dev") })
        #expect(await transport.lists.count == 2)
    }

    @Test func offlineStatusCadenceRetainsHeldSnapshotUntilTheReadSettles() async throws {
        let clock = DashboardIntegrationClock()
        let transport = DashboardIntegrationTransport()
        let status = DashboardIntegrationStatus()
        let model = makeModel(clock: clock, transport: transport)
        let offline = RuntimeState.offline(RuntimeState.genericFailure)
        model.setRuntime(.init(state: offline, executable: "/fixture/container"))
        show(model, status: status, clock: clock)
        defer { hide(model) }
        await awaitDashboardValue { model.host != nil }
        #expect(model.presentation(runtime: offline).strip?.detail?.contains("1 VM still runs") == true)
        #expect(await status.starts == 1)

        await status.gates.hold("status")
        for tick in 1...6 {
            await clock.advance(5)
            if tick < 6 { await clock.waitForSleeper(at: clock.now + .seconds(5)) }
        }
        await status.gates.waitUntilEntered("status", count: 2)
        #expect(model.host != nil)
        #expect(model.presentation(runtime: offline).strip?.detail?.contains("1 VM still runs") == true)
        #expect(await status.starts == 2)

        await status.removeRoot()
        await status.gates.release("status")
        await awaitDashboardValue { model.host == nil }
        #expect(model.presentation(runtime: offline).strip?.detail?.contains("still runs") == false)
        #expect(await transport.lists == [])
    }

    @Test func foreignBridgeReplacesAnInFlightHostScanAtTheSameRoot() async throws {
        let clock = DashboardIntegrationClock()
        let status = DashboardIntegrationStatus()
        let gates = StepGates()
        await gates.hold("original scan")
        let scanCount = Mutex(0)
        let model = DashboardMetricsModel(
            socketPath: "/fixture/dashboard.sock", transport: DashboardIntegrationTransport(),
            sources: .init(
                now: { clock.now }, sleep: { try await clock.sleep(until: $0) },
                scan: { root, _ in
                    let count = scanCount.withLock { count in
                        count += 1
                        return count
                    }
                    if count == 1 { await gates.pass("original scan") }
                    return .init(
                        root: root, held: ["worker": .init(bytes: UInt64(count))],
                        helpers: [], complete: true, missing: [])
                }, capacity: { _ in nil }))
        model.setRuntime(.init(state: .running, executable: "/fixture/container"))
        show(model, status: status, clock: clock)
        defer {
            hide(model)
            Task { await gates.release("original scan") }
        }
        await gates.waitUntilEntered("original scan")

        await clock.advance(1)
        let foreign = RuntimeState.foreignBridge(.init(socketPath: "/fixture/dashboard.sock"))
        model.setRuntime(.init(state: foreign, executable: "/fixture/container"))
        await awaitDashboardValue { model.host?.held["worker"]?.bytes == 2 }
        await gates.release("original scan")
        #expect(model.host?.held["worker"]?.bytes == 2)
    }

    @Test(.timeLimit(.minutes(1))) func reentryWaitsForFreshEvidenceBeforeClaimingIdleOrSurvivors() {
        let clock = DashboardIntegrationClock()
        let model = makeModel(clock: clock, transport: DashboardIntegrationTransport())
        let root = URL(fileURLWithPath: "/fixture/runtime")
        model.setInventory(.init(containers: [], networks: [], clusters: [], nodes: []))
        model.setBuilders([])
        model.setHost(.init(root: root, held: [:], helpers: [], complete: true, missing: []))
        let status = DashboardIntegrationStatus()
        show(model, status: status, clock: clock)
        hide(model)
        show(model, status: status, clock: clock)
        defer { hide(model) }
        #expect(model.presentation(runtime: .running).budgets != nil)

        hide(model)
        model.setHost(.init(root: root, held: ["worker": .init(bytes: 64)], helpers: [], complete: true, missing: []))
        show(model, status: status, clock: clock)
        let offline = model.presentation(runtime: .offline("Fixture"))
        #expect(model.host?.held["worker"]?.bytes == 64)
        #expect(offline.strip?.detail == "Fixture")
    }

    @Test(.timeLimit(.minutes(1))) func coldEntryUsesOneIdentityAndKeepsFirstBaseline() async throws {
        let clock = DashboardIntegrationClock()
        let transport = DashboardIntegrationTransport()
        let scan = StepGates()
        await scan.hold("host")
        let model = DashboardMetricsModel(
            socketPath: "/fixture/dashboard.sock", transport: transport,
            sources: .init(
                now: { clock.now }, sleep: { try await clock.sleep(until: $0) },
                scan: { root, _ in
                    await scan.pass("host")
                    return .init(
                        root: root, held: ["worker": .init(bytes: 64, startIdentity: "worker-pid")],
                        helpers: [], complete: true, missing: [])
                }, capacity: { _ in nil }))
        let status = DashboardIntegrationStatus()
        try configureWorker(model)
        show(model, status: status, clock: clock)
        defer {
            hide(model)
            Task { await scan.release("host") }
        }
        await scan.waitUntilEntered("host")
        await awaitDashboardValue { model.builders != nil }
        #expect(await transport.inspectCount == 0)
        #expect(await transport.statsCount == 0)
        await scan.release("host")
        await awaitDashboardValue { model.sizes.values.contains(.known(2 * 1024 * 1024 * 1024)) }
        await awaitDashboardValue { model.round?.measurements.values.first?.stats != nil }
        #expect(await transport.inspectCount == 1)
        #expect(await transport.statsCount == 1)
        #expect(model.presentation(runtime: .running).budgets?.cpu.statusText == "Measuring")
        await clock.waitForSleeper(at: clock.now + .seconds(5), count: 2)
        await clock.advance(5)
        await awaitDashboardValue { model.round?.cpuCores != nil }
        #expect(await transport.inspectCount == 1)
    }

    @Test(.timeLimit(.minutes(1))) func refreshInvalidatesInspectedSizesAndStartsAnotherInspect() async throws {
        let clock = DashboardIntegrationClock()
        let transport = DashboardIntegrationTransport()
        let model = makeModel(clock: clock, transport: transport)
        try configureWorker(model)
        let status = DashboardIntegrationStatus()
        await status.removeRoot()
        show(model, status: status, clock: clock)
        defer { hide(model) }
        await awaitDashboardValue { !model.sizes.isEmpty }
        #expect(await transport.inspectCount == 1)
        model.refresh()
        #expect(model.sizes.isEmpty)
        await transport.gates.waitUntilEntered("inspect", count: 2, within: .seconds(8))
        #expect(await transport.inspectCount == 2)
    }

    private func configureWorker(_ model: DashboardMetricsModel) throws {
        let worker = try JSONDecoder().decode(
            DockerContainerSummary.self, from: Data(#"{"Id":"worker","Names":["/worker"],"State":"running"}"#.utf8))
        model.setRuntime(.init(state: .running, executable: "/fixture/container"))
        model.setInventory(.init(containers: [worker]))
    }

    private func makeModel(
        clock: DashboardIntegrationClock, transport: DashboardIntegrationTransport
    ) -> DashboardMetricsModel {
        DashboardMetricsModel(
            socketPath: "/fixture/dashboard.sock", transport: transport,
            sources: .init(
                now: { clock.now }, sleep: { try await clock.sleep(until: $0) },
                scan: { root, _ in
                    .init(
                        root: root, held: ["worker": .init(bytes: 32 * 1024 * 1024)],
                        helpers: [], complete: true, missing: [])
                },
                capacity: { _ in nil }, hostMemory: { 32 * 1024 * 1024 * 1024 }, hostCores: 8))
    }

    private func show(
        _ model: DashboardMetricsModel, status: DashboardIntegrationStatus, clock: DashboardIntegrationClock
    ) {
        model.setVisible(true, probe: { await status.probe(at: clock.now) }, latestStatus: { await status.latest })
    }

    private func hide(_ model: DashboardMetricsModel) {
        model.setVisible(false, probe: {}, latestStatus: { nil })
    }

}

actor DashboardIntegrationClock {
    private struct Sleeper {
        let time: ContinuousClock.Instant
        let continuation: CheckedContinuation<Void, any Error>
    }

    private let origin: ContinuousClock.Instant
    private let time: Mutex<ContinuousClock.Instant>

    init() {
        let start = ContinuousClock.now
        origin = start
        time = Mutex(start)
    }
    let sleepArrivals = StepGates()
    let sleepCancellations = StepGates()
    private var sleepers: [UUID: Sleeper] = [:]
    nonisolated var now: ContinuousClock.Instant { time.withLock { $0 } }

    func advance(_ seconds: Int) {
        let instant = time.withLock { value in
            value += .seconds(seconds)
            return value
        }
        let due = sleepers.filter { $0.value.time <= instant }
        for (id, sleeper) in due {
            sleepers.removeValue(forKey: id)
            sleeper.continuation.resume()
        }
    }

    var activeSleeps: Int { sleepers.count }

    func waitForCancellation(at deadline: ContinuousClock.Instant, count: Int) async {
        await sleepCancellations.waitUntilEntered(String(describing: deadline - origin), count: count)
    }

    func waitForSleeper(at deadline: ContinuousClock.Instant, count: Int = 1) async {
        await sleepArrivals.waitUntilEntered(String(describing: deadline - origin), count: count)
    }

    func sleep(until deadline: ContinuousClock.Instant) async throws {
        let id = UUID()
        try await withTaskCancellationHandler {
            try Task.checkCancellation()
            guard deadline > now else { return }
            try await withCheckedThrowingContinuation { continuation in
                sleepers[id] = .init(time: deadline, continuation: continuation)
                let key = String(describing: deadline - origin)
                Task { await sleepArrivals.pass(key) }
            }
        } onCancel: {
            Task { await self.cancel(id) }
        }
    }

    private func cancel(_ id: UUID) async {
        guard let sleeper = sleepers.removeValue(forKey: id) else { return }
        sleeper.continuation.resume(throwing: CancellationError())
        await sleepCancellations.pass(String(describing: sleeper.time - origin))
    }
}

actor DashboardIntegrationStatus {
    let gates = StepGates()
    private(set) var starts = 0
    private(set) var latest: DashboardRootReader.Observation?
    private var root: String? = "/fixture/runtime"

    func removeRoot() { root = nil }

    func probe(at start: ContinuousClock.Instant) async {
        starts += 1
        await gates.pass("status")
        latest = .init(
            read: .init(
                output: root.map { "status running\npaths.appRoot \($0)" } ?? "status stopped",
                startedAt: start, executable: "/fixture/container", generation: 0),
            root: root)
    }
}

actor DashboardIntegrationTransport: DockerAPITransport {
    private(set) var lists: [String] = []
    private(set) var timeouts: [Duration?] = []
    private var builderPresent = false
    private var samples = 0
    private(set) var inspectCount = 0
    var statsCount: Int { samples }
    let gates = StepGates()

    func setBuilderPresent() { builderPresent = true }

    func send(request: Data) async throws -> Data {
        try await send(request: request, timeout: nil)
    }

    func send(request: Data, timeout: Duration?) async throws -> Data {
        let path = String(String(decoding: request, as: UTF8.self).split(separator: " ")[1])
        if path.contains("/json?all=") || path.hasSuffix("/images/json") || path.hasSuffix("/volumes")
            || path.hasSuffix("/networks")
        {
            lists.append(path)
            timeouts.append(timeout)
            await gates.pass("list")
            let body =
                builderPresent
                ? #"[{"Id":"builder","Names":["/buildkit"],"State":"running","Image":"builder:latest"}]"#
                : "[]"
            return reply(body: body)
        }
        if path.contains("/containers/worker/stats?") {
            samples += 1
            let seconds = String(format: "%02d", samples * 5)
            let cpu = samples * samples * 650_000_000
            let bytes = samples * 2_500_000
            return reply(
                body:
                    """
                    {"id":"worker","read":"2026-12-30T00:00:\(seconds).000000000Z",
                      "cpu_stats":{"cpu_usage":{"total_usage":\(cpu)}},
                      "memory_stats":{"usage":1073741824,"stats":{"file":268435456}},
                      "networks":{"eth0":{"rx_bytes":\(bytes),"tx_bytes":0}},
                      "blkio_stats":{"io_service_bytes_recursive":[{"op":"Read","value":\(bytes)},{"op":"Write","value":0}]}}
                    """)
        }
        if path.hasSuffix("/containers/worker/json") {
            inspectCount += 1
            await gates.pass("inspect")
            return reply(body: #"{"Id":"worker","HostConfig":{"Memory":2147483648}}"#)
        }
        return reply(body: "{}", status: 404)
    }

    private func reply(body: String, status: Int = 200) -> Data {
        Data("HTTP/1.1 \(status) Fixture\r\nContent-Length: \(body.utf8.count)\r\n\r\n\(body)".utf8)
    }
}

@MainActor
func awaitDashboardValue(_ condition: () -> Bool) async {
    while !Task.isCancelled {
        let (events, continuation) = AsyncStream<Void>.makeStream()
        if withObservationTracking(
            condition,
            onChange: {
                continuation.yield()
                continuation.finish()
            })
        {
            continuation.finish()
            return
        }
        var changes = events.makeAsyncIterator()
        guard await changes.next() != nil else { return }
    }
}
