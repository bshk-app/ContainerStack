import ContainerStackCore
import Foundation
import Synchronization
import Testing

@testable import ContainerStackApp

@MainActor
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

        try await waitFor { await transport.lists.count == 1 }
        for tick in 1...3 {
            try await waitFor { await clock.hasSleeper(at: clock.now + .seconds(5)) }
            await clock.advance(5)
            try await waitFor { await transport.lists.count == tick + 1 }
        }
        let paths = await transport.lists
        #expect(paths.count == 4)
        #expect(paths.allSatisfy { $0.contains("all=1") && $0.contains("plugin") && $0.contains("builder") })
        #expect(await transport.timeouts.allSatisfy { $0 == .seconds(4) })

        hide(model)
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
        try await waitFor { model.builders != nil }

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
        try await waitFor { await clock.hasSleeper(at: clock.now + .seconds(5)) }
        await clock.advance(5)
        try await waitFor { model.builders?.count == 1 }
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
        try await waitFor { model.host != nil }
        #expect(model.presentation(runtime: offline).strip?.detail?.contains("1 VM still runs") == true)
        #expect(await status.starts == 1)

        await status.gates.hold("status")
        for tick in 1...6 {
            await clock.advance(5)
            if tick < 6 { try await waitFor { await clock.hasSleeper(at: clock.now + .seconds(5)) } }
        }
        try await waitFor { await status.starts == 2 }
        #expect(model.host != nil)
        #expect(model.presentation(runtime: offline).strip?.detail?.contains("1 VM still runs") == true)
        #expect(await status.starts == 2)

        await status.removeRoot()
        await status.gates.release("status")
        try await waitFor { model.host == nil }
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
        try await waitFor { await gates.count("original scan") == 1 }

        await clock.advance(1)
        let foreign = RuntimeState.foreignBridge(.init(socketPath: "/fixture/dashboard.sock"))
        model.setRuntime(.init(state: foreign, executable: "/fixture/container"))
        try await waitFor { model.host?.held["worker"]?.bytes == 2 }
        await gates.release("original scan")
        #expect(model.host?.held["worker"]?.bytes == 2)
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

    private func waitFor(_ condition: () async -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(10)
        while !(await condition()) {
            try #require(ContinuousClock.now < deadline)
            try await Task.sleep(for: .milliseconds(5))
        }
    }
}

actor DashboardIntegrationClock {
    private struct Sleeper {
        let time: ContinuousClock.Instant
        let continuation: CheckedContinuation<Void, any Error>
    }

    private let time = Mutex(ContinuousClock.now)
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

    func hasSleeper(at time: ContinuousClock.Instant) -> Bool {
        sleepers.values.contains { $0.time == time }
    }

    func sleep(until deadline: ContinuousClock.Instant) async throws {
        let id = UUID()
        try await withTaskCancellationHandler {
            try Task.checkCancellation()
            guard deadline > now else { return }
            try await withCheckedThrowingContinuation { continuation in
                sleepers[id] = .init(time: deadline, continuation: continuation)
            }
        } onCancel: {
            Task { await self.cancel(id) }
        }
    }

    private func cancel(_ id: UUID) {
        sleepers.removeValue(forKey: id)?.continuation.resume(throwing: CancellationError())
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
            return reply(body: #"{"Id":"worker","HostConfig":{"Memory":2147483648}}"#)
        }
        return reply(body: "{}", status: 404)
    }

    private func reply(body: String, status: Int = 200) -> Data {
        Data("HTTP/1.1 \(status) Fixture\r\nContent-Length: \(body.utf8.count)\r\n\r\n\(body)".utf8)
    }
}
