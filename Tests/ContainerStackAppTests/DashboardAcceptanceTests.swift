import Foundation
import Testing

@testable import ContainerStackApp
@testable import ContainerStackCore

@MainActor @Suite(.timeLimit(.minutes(1)))
struct DashboardAcceptanceTests {
    private let root = URL(fileURLWithPath: "/fixture/runtime")

    @Test func helperOnlyProjectionUsesPublishedNetworkAndStoppedDiskEvidence() async throws {
        let disk = DashboardDiskCoordinator {
            try JSONDecoder().decode(
                DashboardDiskUsage.self,
                from: Data(
                    #"{"LayersSize":0,"Containers":[{"Id":"worker","Names":["/worker"],"SizeRw":2048}],"Volumes":[]}"#
                        .utf8))
        }
        let model = makeModel(disk: disk)
        let container = try JSONDecoder().decode(
            DockerContainerSummary.self,
            from: Data(
                #"{"Id":"worker","Names":["/worker"],"State":"exited","Mounts":[],"Labels":{"com.docker.compose.project":"demo"}}"#
                    .utf8))
        let networks = try JSONDecoder().decode(
            [DockerNetworkSummary].self,
            from: Data(
                #"[{"Id":"managed","Name":"frontend","Labels":{"com.docker.compose.project":"demo"}},{"Id":"external","Name":"public"}]"#
                    .utf8))
        model.setInventory(
            .init(containers: [container], networks: networks, images: [], volumes: [], clusters: [], nodes: []))
        model.setBuilders([])
        let helpers = ["managed", "external", "missing-id"].map {
            DashboardHelperBundle(
                name: "socktainer-dns-\($0)", metadata: .init(networkID: $0), running: true,
                heldBytes: 32 * 1024 * 1024)
        }
        model.setHost(.init(root: root, held: [:], helpers: helpers, complete: true, missing: []))
        disk.setRuntime(epoch: 0, reachable: true, root: root)
        disk.setVisible(true)
        defer { disk.setVisible(false) }
        for list in DashboardDiskCoordinator.List.allCases { disk.publish(list, ids: [], epoch: 0) }
        await awaitDashboardValue { disk.snapshot != nil }

        let state = model.presentation(runtime: .running)
        #expect(state.sections == [.status, .helpers, .disk, .stopped])
        #expect(state.strip?.title == "No containers are running. 3 DNS helper VMs still hold 96 MB on this Mac.")
        #expect(state.runningSummary == "3 VMs, all DNS helpers")
        #expect(state.helperColumns == [.name, .stop, .held])
        #expect(state.running.first { $0.target == .stack("demo") }?.children.first?.stop == .compose)
        #expect(state.running.first { $0.target == .network("external") }?.stop == .removeNetwork)
        #expect(
            state.running.first { $0.target == .network("missing-id") }?.stop == .unavailable(networkID: "missing-id"))
        #expect(state.stopped.first?.contents == "1 container, DNS helper runs")
        #expect(state.stopped.first?.disk == 2048)
        let degraded = model.presentation(runtime: .degraded(networks: []))
        #expect(degraded.budgets?.memory.helperCoverage == "DNS helpers: held memory only")
        #expect(degraded.budgets?.memory.sizeNote?.contains("256 MB") == true)
    }

    @Test(arguments: [
        RuntimeState.starting, .degraded(networks: []), .detached(appRoot: "/fixture/missing"),
        .foreignBridge(.init(socketPath: "/fixture/dashboard.sock")),
    ])
    func runtimeStripsAndUnknownRootComeFromProduction(runtime: RuntimeState) {
        let model = makeModel()
        let state = model.presentation(runtime: runtime)
        #expect(state.strip?.title == runtime.title)
        #expect(state.strip?.detail == runtime.detail)
        #expect(!state.showsHeld)
        #expect(state.disk.total == nil)
        #expect(state.disk.measured == "Disk sizes unavailable")
        if runtime.isHealthy {
            #expect(state.budgets?.memory.heldUnavailable == "Memory held on this Mac is not available")
            #expect(state.budgets?.memory.configuredLabel == "Not measured")
        }
    }

    @Test func visibleRefreshKeepsTheOldDiskMeasurementWhileUpdating() async {
        let gates = StepGates()
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        let disk = DashboardDiskCoordinator(
            now: { .zero }, wallNow: { date }, sleepUntil: { _ in },
            request: {
                await gates.pass("disk")
                return try JSONDecoder().decode(DashboardDiskUsage.self, from: Data(#"{"LayersSize":42}"#.utf8))
            })
        let model = makeModel(disk: disk)
        model.setRuntime(.init(state: .running))
        model.setVisible(true, probe: {}, latestStatus: { nil })
        defer {
            model.setVisible(false, probe: {}, latestStatus: { nil })
            Task { await gates.release("disk") }
        }
        for list in DashboardDiskCoordinator.List.allCases { disk.publish(list, ids: [], epoch: 0) }
        await awaitDashboardValue { disk.snapshot != nil }
        let prior = model.presentation(runtime: .running).disk.measured
        await gates.hold("disk")
        model.refresh()
        await gates.waitUntilEntered("disk", count: 2)
        let updating = model.presentation(runtime: .running).disk
        #expect(updating.measured == prior.map { $0 + " · Updating" })
        #expect(updating.total == 42)
        model.setRuntime(.init(state: .offline("Fixture"), epoch: 1))
        let offline = model.presentation(runtime: .offline("Fixture")).disk
        #expect(offline.measured == prior.map { $0 + " · Stale" })
    }

    private func makeModel(disk: DashboardDiskCoordinator? = nil) -> DashboardMetricsModel {
        .init(socketPath: "/fixture/dashboard.sock", transport: DashboardIntegrationTransport(), coordinator: disk)
    }
}
