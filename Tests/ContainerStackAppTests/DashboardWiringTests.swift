import AppKit
import ContainerStackCore
import Foundation
import SwiftUI
import Testing

@testable import ContainerStackApp

@MainActor @Suite(.serialized)
struct DashboardWiringTests {
    @Test func diskRecoveryWaitsForEveryListInTheNewEpoch() async throws {
        let gates = StepGates()
        let disk = DashboardDiskCoordinator {
            await gates.pass("disk")
            return try JSONDecoder().decode(DashboardDiskUsage.self, from: Data(#"{"LayersSize":0}"#.utf8))
        }
        let model = makeModel(disk: disk)
        let oldEpoch = model.inventoryEpoch
        model.applyState(socketResponds: true)
        model.setResourceDashboardVisible(true)
        defer { model.setResourceDashboardVisible(false) }

        model.dashboardListCompleted(.containers, epoch: oldEpoch, ids: [])
        model.dashboardListCompleted(.images, epoch: oldEpoch, ids: [])
        model.dashboardListCompleted(.volumes, epoch: oldEpoch, ids: [])
        await gates.waitUntilEntered("disk")
        try await waitFor { disk.snapshot != nil }

        model.applyState(socketResponds: false)
        let newEpoch = model.inventoryEpoch
        #expect(newEpoch != oldEpoch)
        model.applyState(socketResponds: true)
        model.dashboardListCompleted(.containers, epoch: newEpoch, ids: [])
        model.dashboardListCompleted(.images, epoch: newEpoch, ids: [])
        model.dashboardListCompleted(.volumes, epoch: oldEpoch, ids: [])
        #expect(await gates.count("disk") == 1)
        model.dashboardListCompleted(.volumes, epoch: newEpoch, ids: nil)
        try await waitFor { await gates.count("disk") == 2 && disk.snapshot?.inventory[.volumes] == nil }
        #expect(disk.snapshot?.inventory[.volumes] == nil)
    }

    @Test func visibleUnfocusedWindowQualifiesAndMinimizedOrHiddenNeverQualifies() {
        #expect(DashboardWindowVisibility.visible(orderedOnScreen: true, minimized: false, appHidden: false))
        #expect(!DashboardWindowVisibility.visible(orderedOnScreen: true, minimized: true, appHidden: false))
        #expect(!DashboardWindowVisibility.visible(orderedOnScreen: false, minimized: false, appHidden: false))
        #expect(!DashboardWindowVisibility.visible(orderedOnScreen: true, minimized: false, appHidden: true))
    }

    @Test func aVisibleDiskWalkLetsVolumeRemovalAndTheMonitorFinish() async throws {
        let gates = StepGates()
        await gates.hold("disk")
        let disk = DashboardDiskCoordinator {
            await gates.pass("disk")
            return try JSONDecoder().decode(DashboardDiskUsage.self, from: Data(#"{"LayersSize":0}"#.utf8))
        }
        let model = makeModel(disk: disk)
        model.steps.ping = { true }
        _ = await model.appRootAdvisory.fresh { nil }
        _ = await model.bridgeOwnerAdvisory.fresh { nil }
        model.applyState(socketResponds: true)
        model.setResourceDashboardVisible(true)
        let epoch = model.inventoryEpoch
        defer {
            model.setResourceDashboardVisible(false)
            Task { await gates.release("disk") }
        }
        model.dashboardListCompleted(.containers, epoch: epoch, ids: [])
        model.dashboardListCompleted(.images, epoch: epoch, ids: [])
        model.dashboardListCompleted(.volumes, epoch: epoch, ids: ["removed"])
        await gates.waitUntilEntered("disk")

        let volume = try JSONDecoder().decode(
            DockerVolumeSummary.self, from: Data(#"{"Name":"removed","Driver":"local"}"#.utf8))
        let action = Task {
            await model.remove(volume: volume)
            return true
        }
        let monitor = Task {
            await model.monitorTick()
            return true
        }
        #expect(await settled(action) == true)
        #expect(await settled(monitor) == true)
        #expect(model.runtimeState == .running)
        #expect(model.resourceMessage == "Removed volume removed.")
        #expect(model.busyResource == nil)
        #expect(!model.isLoading)
        #expect(disk.snapshot == nil)
        #expect(await gates.count("disk") == 1)
        await gates.release("disk")
        try await waitFor { await gates.count("disk") == 2 }
    }

    @Test func hiddenExplicitRefreshKeepsTheListsAndStartsNoDiskWalk() async {
        let gates = StepGates()
        let disk = DashboardDiskCoordinator {
            await gates.pass("disk")
            return try JSONDecoder().decode(DashboardDiskUsage.self, from: Data(#"{"LayersSize":0}"#.utf8))
        }
        let model = makeModel(disk: disk)
        await model.refreshFromRuntimeControls()
        #expect(!model.isLoading)
        #expect(model.dashboardInventoryEpochs[.images] == model.inventoryEpoch)
        #expect(model.dashboardInventoryEpochs[.volumes] == model.inventoryEpoch)
        #expect(model.dashboardInventoryEpochs[.containers] == model.inventoryEpoch)
        #expect(await gates.count("disk") == 0)
    }

    @Test func wiredScreensRenderOffscreen() async throws {
        let disk = DashboardDiskCoordinator {
            try JSONDecoder().decode(
                DashboardDiskUsage.self,
                from: Data(
                    """
                    {"LayersSize":4900000000,"Images":[],
                    "Containers":[{"Id":"worker","Names":["/worker"],"SizeRw":1900000000}],
                    "Volumes":[{"Name":"database","Driver":"local","UsageData":{"Size":2800000000,"RefCount":0}}]}
                    """.utf8))
        }
        disk.setRuntime(epoch: 0, reachable: true, root: URL(fileURLWithPath: "/fixture/runtime"))
        disk.setVisible(true)
        for list in DashboardDiskCoordinator.List.allCases { disk.publish(list, ids: [], epoch: 0) }
        try await waitFor { disk.snapshot != nil }
        disk.setVisible(false)
        for frame in Frame.allCases {
            let model = makeModel(disk: disk)
            let metrics = model.dashboardMetrics
            let root = URL(fileURLWithPath: "/fixture/runtime")
            let container = try JSONDecoder().decode(
                DockerContainerSummary.self,
                from: Data(
                    #"{"Id":"worker","Names":["/worker"],"Image":"alpine","State":"running"}"#.utf8))
            let network = try JSONDecoder().decode(
                DockerNetworkSummary.self, from: Data(#"{"Id":"abc","Name":"frontend","Driver":"nat"}"#.utf8))
            let helpers: [DashboardHelperBundle] =
                frame == .helpers
                ? [
                    .init(
                        name: "socktainer-dns-abc", metadata: .init(networkID: "abc"), running: true,
                        heldBytes: 161_480_704)
                ]
                : []
            metrics.setInventory(
                .init(
                    containers: frame == .busy ? [container] : [], networks: [network], images: [],
                    volumes: [], clusters: [], nodes: []))
            metrics.setBuilders([])
            metrics.setHost(.init(root: root, held: [:], helpers: helpers, complete: true, missing: []))
            let runtime: RuntimeState = frame == .offline ? .offline(RuntimeState.genericFailure) : .running
            disk.setRuntime(epoch: 0, reachable: runtime.isHealthy, root: root)
            let state: ResourceDashboardState
            if frame == .busy {
                state = try await sampleBusyFrame(container, disk: disk)
            } else {
                if frame == .offline {
                    metrics.setHost(
                        .init(
                            root: root,
                            held: [
                                "worker": .init(bytes: 832 * 1024 * 1024),
                                "database": .init(bytes: 906 * 1024 * 1024),
                            ],
                            helpers: [], complete: true, missing: []))
                }
                state = metrics.presentation(runtime: runtime)
            }
            #expect(state.sections == frame.sections)
            #expect(state.disk.total == 9_600_000_000)
            for scheme in [ColorScheme.dark, .light] {
                for width in [792, 890] {
                    try capture(state, frame: frame, scheme: scheme, width: width)
                }
            }
        }
    }

    private func sampleBusyFrame(
        _ container: DockerContainerSummary, disk: DashboardDiskCoordinator
    ) async throws -> ResourceDashboardState {
        let clock = DashboardIntegrationClock()
        let status = DashboardIntegrationStatus()
        let transport = DashboardIntegrationTransport()
        let metrics = DashboardMetricsModel(
            socketPath: "/fixture/dashboard.sock", transport: transport,
            sources: .init(
                now: { clock.now }, sleep: { try await clock.sleep(until: $0) },
                scan: { root, _ in
                    .init(
                        root: root, held: ["worker": .init(bytes: 896 * 1024 * 1024)],
                        helpers: [], complete: true, missing: [])
                },
                capacity: { _ in .init(total: 994_000_000_000, available: 112_000_000_000) },
                hostMemory: { 32 * 1024 * 1024 * 1024 }, hostCores: 10),
            coordinator: disk)
        metrics.setRuntime(.init(state: .running, executable: "/fixture/container"))
        metrics.setInventory(
            .init(containers: [container], networks: [], images: [], volumes: [], clusters: [], nodes: []))
        metrics.setVisible(true, probe: { await status.probe(at: clock.now) }, latestStatus: { await status.latest })
        defer { metrics.setVisible(false, probe: {}, latestStatus: { nil }) }
        try await waitFor { metrics.round?.measurements.values.contains(where: { $0.stats != nil }) == true }
        for tick in 2...5 {
            try await waitFor { await clock.hasSleeper(at: clock.now + .seconds(5)) }
            await clock.advance(5)
            try await waitFor { metrics.round?.history.count == tick }
        }
        let state = metrics.presentation(runtime: .running)
        #expect(state.budgets?.cpu.used ?? 0 > 0)
        #expect(state.running.first?.size == .known(2 * 1024 * 1024 * 1024))
        return state
    }

    private func makeModel(disk: DashboardDiskCoordinator? = nil) -> RuntimeViewModel {
        let socket = "/fixture/runtime/dashboard.sock"
        let transport = GatedDockerTransport(
            answers: [
                "/_ping": "OK", "/version": "{}", "/info": "{}", "/containers/json": "[]",
                "/images/json": "[]", "/volumes": #"{"Volumes":[]}"#, "/networks": "[]", "/volumes/removed": "",
            ])
        let metrics = DashboardMetricsModel(
            socketPath: socket, transport: transport,
            sources: .init(scan: { _, _ in nil }, capacity: { _ in nil }, hostMemory: { 32 * 1024 * 1024 * 1024 }),
            coordinator: disk)
        let model = RuntimeViewModel(
            socketPath: socket, startsRuntime: false,
            dockerContextStore: InMemoryDockerContext().store, dockerContextTakeoverPreference: .inMemory(),
            client: DockerAPIClient(transport: transport), dashboardMetrics: metrics)
        model.steps = FakeRuntime().steps()
        return model
    }

    private func waitFor(_ condition: () async -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(10)
        while !(await condition()) {
            try #require(ContinuousClock.now < deadline)
            try await Task.sleep(for: .milliseconds(5))
        }
    }

    private func capture(
        _ state: ResourceDashboardState, frame: Frame, scheme: ColorScheme, width: Int
    ) throws {
        let bitmap = try renderOffscreen(
            ResourceDashboardView(state: state, search: "", activate: { _ in }, reclaimSpace: {}),
            scheme: scheme, size: CGSize(width: width, height: 680))
        let png = try #require(bitmap.representation(using: .png, properties: [:]))
        #expect(png.count > 5_000)
        if let directory = ProcessInfo.processInfo.environment["WIRED_DASHBOARD_RENDER_DIR"] {
            let root = URL(fileURLWithPath: directory, isDirectory: true)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            let appearance = scheme == .dark ? "dark" : "light"
            try png.write(to: root.appending(path: "\(frame.rawValue)-\(appearance)-\(width).png"))
        }
    }

    private enum Frame: String, CaseIterable {
        case busy, idle, helpers, offline

        var sections: [ResourceDashboardState.Section] {
            switch self {
            case .busy: [.budgets, .running, .disk]
            case .idle: [.status, .disk, .stopped]
            case .helpers: [.status, .helpers, .disk, .stopped]
            case .offline: [.status, .disk]
            }
        }
    }
}
