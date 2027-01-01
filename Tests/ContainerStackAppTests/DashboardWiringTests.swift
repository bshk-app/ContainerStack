import AppKit
import ContainerStackCore
import Foundation
import SwiftUI
import Testing

@testable import ContainerStackApp

@MainActor @Suite(.serialized, .timeLimit(.minutes(1)))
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
        await awaitDashboardValue { disk.snapshot != nil }

        model.applyState(socketResponds: false)
        let newEpoch = model.inventoryEpoch
        #expect(newEpoch != oldEpoch)
        model.applyState(socketResponds: true)
        model.dashboardListCompleted(.containers, epoch: newEpoch, ids: [])
        model.dashboardListCompleted(.images, epoch: newEpoch, ids: [])
        model.dashboardListCompleted(.volumes, epoch: oldEpoch, ids: [])
        #expect(await gates.count("disk") == 1)
        model.dashboardListCompleted(.volumes, epoch: newEpoch, ids: nil)
        await gates.waitUntilEntered("disk", count: 2)
        await awaitDashboardValue { disk.snapshot?.inventory[.volumes] == nil && disk.phase == .idle }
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
        await gates.waitUntilEntered("disk", count: 2)
        await awaitDashboardValue { disk.phase == .idle }
        #expect(await gates.count("disk") == 2)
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
        #expect(disk.phase == .idle)
        #expect(await gates.count("disk") == 0)
    }

    @Test func clearedOfflineInventoryKeepsSnapshotButMarksUsageUnknown() async throws {
        let disk = DashboardDiskCoordinator {
            try JSONDecoder().decode(
                DashboardDiskUsage.self,
                from: Data(
                    #"{"LayersSize":4900000000,"Images":[{"Id":"alpine"}],"Containers":[],"Volumes":[]}"#.utf8))
        }
        let model = makeModel(disk: disk)
        let metrics = model.dashboardMetrics
        model.applyState(socketResponds: true)
        model.setResourceDashboardVisible(true)
        defer { model.setResourceDashboardVisible(false) }
        let epoch = model.inventoryEpoch
        model.dashboardListCompleted(.images, epoch: epoch, ids: ["alpine"])
        model.dashboardListCompleted(.containers, epoch: epoch, ids: [])
        model.dashboardListCompleted(.volumes, epoch: epoch, ids: [])
        await awaitDashboardValue { disk.snapshot != nil }

        model.applyState(socketResponds: false)
        #expect(metrics.inventory.images == nil)
        #expect(metrics.inventory.containers == nil)
        #expect(metrics.inventory.volumes == nil)
        let state = metrics.presentation(runtime: model.runtimeState)
        #expect(state.disk.total == 4_900_000_000)
        #expect(state.disk.breakdown.first { $0.name == "Images" }?.note == "Unused unknown")
        #expect(state.disk.breakdown.first { $0.name == "Containers" }?.note == "Stopped unknown")
        #expect(state.disk.breakdown.first { $0.name == "Volumes" }?.note == "Unused unknown")
    }

    @Test func aFailedListRemovesDashboardCoverageUntilItPublishesAgain() {
        let model = makeModel()
        let epoch = model.inventoryEpoch
        for list in [RuntimeViewModel.DashboardList.images, .containers, .volumes] {
            model.dashboardListCompleted(list, epoch: epoch, ids: [])
            model.dashboardListCompleted(list, epoch: epoch, ids: nil)
        }
        #expect(model.dashboardInventory.images == [])
        #expect(model.dashboardInventory.containers == [])
        #expect(model.dashboardInventory.volumes == [])
        #expect(model.dashboardInventory.failedLists == [.images, .containers, .volumes])
        model.dashboardListCompleted(.images, epoch: epoch, ids: [])
        #expect(model.dashboardInventory.failedLists == [.containers, .volumes])
    }

    @Test func filteredPingDoesNotScanButPublishedDownAndUpDo() async {
        let gates = StepGates()
        let clock = DashboardIntegrationClock()
        let transport = GatedDockerTransport(answers: ["/containers/json": "[]"])
        let metrics = DashboardMetricsModel(
            socketPath: "/fixture/dashboard.sock", transport: transport,
            sources: .init(
                now: { clock.now }, sleep: { try await clock.sleep(until: $0) },
                scan: { root, _ in
                    await gates.pass("scan")
                    return .init(root: root, held: [:], helpers: [], complete: true, missing: [])
                }, capacity: { _ in nil }))
        let model = RuntimeViewModel(
            socketPath: "/fixture/dashboard.sock", startsRuntime: false,
            dockerContextStore: InMemoryDockerContext().store, dockerContextTakeoverPreference: .inMemory(),
            client: DockerAPIClient(transport: transport), dashboardMetrics: metrics)
        model.steps = FakeRuntime().steps()
        model.steps.ping = { false }
        model.steps.systemStatus = { _ in
            await gates.pass("status")
            return "status running\npaths.appRoot /fixture/runtime"
        }
        model.applyState(socketResponds: true)
        model.setResourceDashboardVisible(true)
        defer { model.setResourceDashboardVisible(false) }
        await awaitDashboardValue { metrics.hasCurrentHost }

        await model.probeRuntime()
        #expect(model.runtimeState == .running)
        #expect(await gates.count("status") == 1)
        #expect(await gates.count("scan") == 1)

        await clock.advance(1)
        await model.probeRuntime()
        #expect(!model.runtimeState.isHealthy)
        await gates.waitUntilEntered("status", count: 2)
        await gates.waitUntilEntered("scan", count: 2)

        await clock.advance(1)
        model.applyState(socketResponds: true)
        await gates.waitUntilEntered("status", count: 3)
        await gates.waitUntilEntered("scan", count: 3)
        await awaitDashboardValue { metrics.hasCurrentHost }
        #expect(await gates.count("status") == 3)
        #expect(await gates.count("scan") == 3)
    }

    @Test func dashboardReusesClusterPublicationWithoutAnotherNativeList() async {
        let gates = StepGates()
        let model = makeModel()
        model.clusters = ClusterSectionModel(
            services: .init(
                capability: { .capable },
                list: {
                    await gates.pass("cluster list")
                    return .init()
                },
                checkAPI: { _ in .ready }, run: { _, _ in }, stopForRestart: { _ in }))
        await model.clusters.refresh()
        model.applyState(socketResponds: true)
        model.setResourceDashboardVisible(true)
        defer { model.setResourceDashboardVisible(false) }
        await awaitDashboardValue { model.dashboardMetrics.hasCurrentBuilders }
        #expect(model.dashboardMetrics.inventory.clusters == [])
        #expect(model.dashboardMetrics.inventory.nodes == [])
        #expect(await gates.count("cluster list") == 1)
    }

    @Test func wiredScreensRenderOffscreen() async throws {
        for frame in Frame.allCases {
            let root = URL(fileURLWithPath: "/fixture/runtime")
            let usage = try renderDiskUsage(frame)
            let disk = DashboardDiskCoordinator { usage }
            disk.setRuntime(epoch: 0, reachable: true, root: root)
            disk.setVisible(true)
            disk.publish(.containers, ids: Set(usage.containers?.map(\.id) ?? []), epoch: 0)
            disk.publish(.images, ids: Set(usage.images?.map(\.id) ?? []), epoch: 0)
            disk.publish(.volumes, ids: Set(usage.volumes?.map(\.name) ?? []), epoch: 0)
            await awaitDashboardValue { disk.snapshot != nil }
            disk.setVisible(false)

            let state: ResourceDashboardState
            if frame.isBusy {
                state = try await sampleBusyFrame(usage, disk: disk, legacyMemory: frame == .legacyBusy)
            } else {
                state = try await sampleQuietFrame(frame, usage: usage, disk: disk)
            }
            #expect(state.sections == frame.sections)
            #expect(state.disk.total == (frame.isBusy || frame == .offline ? 9_600_000_000 : 7_700_000_000))
            #expect(state.disk.freeText == (frame.isBusy ? "112 GB free of 994 GB" : "31 GB free of 994 GB"))
            let imageNote = state.disk.kinds.first { $0.name == "Images" }?.note
            #expect(imageNote == frame.imageNote)
            if frame == .idle {
                #expect(state.strip?.title == "No VMs are running")
                #expect(!state.disk.showSummary)
                #expect(state.disk.breakdownTitle == "Not in use")
                #expect(state.disk.canReclaim)
            }
            if frame == .offline { #expect(state.disk.measured?.hasSuffix(" · Stale") == true) }
            if frame.isBusy {
                #expect(state.disk.kinds.allSatisfy { $0.note == nil })
                #expect(state.runningMemoryLegend == (frame == .legacyBusy ? DashboardCopy.memoryWithCacheLegend : nil))
            }
            #expect(
                state.disk.largest.first?.name == "project-backups-for-an-application-with-a-long-database-volume-name")

            for scheme in [ColorScheme.dark, .light] {
                for width in [792, 890, 1192] {
                    try await capture(state, frame: frame, scheme: scheme, width: width)
                }
            }
        }
    }

    private func renderDiskUsage(_ frame: Frame) throws -> DashboardDiskUsage {
        let containers =
            frame.isBusy || frame == .offline
            ? """
            [{"Id":"worker","Names":["/worker"],"Image":"alpine:latest","ImageID":"sha256:alpine",
              "State":"running","Mounts":[],"SizeRw":1900000000}]
            """
            : "[]"
        let images =
            frame == .helpers
            ? #"[{"Id":"sha256:alpine","RepoTags":["alpine:latest"]},{"Id":"sha256:dns","RepoTags":["socktainer-dns:embedded"]}]"#
            : #"[{"Id":"sha256:alpine","RepoTags":["alpine:latest"]}]"#
        return try JSONDecoder().decode(
            DashboardDiskUsage.self,
            from: Data(
                """
                {"LayersSize":4900000000,"Images":\(images),"Containers":\(containers),
                 "Volumes":[{"Name":"project-backups-for-an-application-with-a-long-database-volume-name",
                    "Driver":"local","UsageData":{"Size":2800000000,"RefCount":0}}]}
                """.utf8))
    }

    private func sampleQuietFrame(
        _ frame: Frame, usage: DashboardDiskUsage, disk: DashboardDiskCoordinator
    ) async throws -> ResourceDashboardState {
        let runtime: RuntimeState = frame == .offline ? .offline(RuntimeState.genericFailure) : .running
        let status = DashboardIntegrationStatus()
        let helpers: [DashboardHelperBundle] =
            frame == .helpers
            ? [
                .init(
                    name: "socktainer-dns-abc", metadata: .init(networkID: "abc", imageDigest: "sha256:dns"),
                    running: true, heldBytes: 161_480_704)
            ]
            : []
        let held: [String: DashboardHeldVM] =
            frame == .offline
            ? ["worker": .init(bytes: 832 * 1024 * 1024), "database": .init(bytes: 906 * 1024 * 1024)] : [:]
        let metrics = DashboardMetricsModel(
            socketPath: "/fixture/dashboard.sock", transport: DashboardIntegrationTransport(),
            sources: .init(
                scan: { root, _ in .init(root: root, held: held, helpers: helpers, complete: true, missing: []) },
                capacity: { _ in .init(total: 994_000_000_000, available: 31_000_000_000) }),
            coordinator: disk)
        metrics.setRuntime(.init(state: runtime, executable: "/fixture/container"))
        if runtime.isHealthy {
            let network = try JSONDecoder().decode(
                DockerNetworkSummary.self, from: Data(#"{"Id":"abc","Name":"frontend","Driver":"nat"}"#.utf8))
            metrics.setInventory(
                .init(
                    containers: usage.containers, networks: [network], images: usage.images,
                    volumes: usage.volumes, clusters: [], nodes: []))
        }
        metrics.setVisible(
            true, probe: { await status.probe(at: .now) }, latestStatus: { await status.latest })
        defer { metrics.setVisible(false, probe: {}, latestStatus: { nil }) }
        await awaitDashboardValue {
            metrics.capacity != nil && metrics.host != nil && (!runtime.isHealthy || metrics.builders != nil)
        }
        return metrics.presentation(runtime: runtime)
    }

    private func sampleBusyFrame(
        _ usage: DashboardDiskUsage, disk: DashboardDiskCoordinator, legacyMemory: Bool
    ) async throws -> ResourceDashboardState {
        let clock = DashboardIntegrationClock()
        let status = DashboardIntegrationStatus()
        let transport = DashboardIntegrationTransport()
        if legacyMemory { await transport.useLegacyMemoryStats() }
        let metrics = DashboardMetricsModel(
            socketPath: "/fixture/dashboard.sock", transport: transport,
            sources: .init(
                now: { clock.now }, sleep: { try await clock.sleep(until: $0) },
                scan: { root, _ in
                    .init(
                        root: root, held: ["worker": .init(bytes: 1024 * 1024 * 1024)],
                        helpers: [], complete: true, missing: [])
                },
                capacity: { _ in .init(total: 994_000_000_000, available: 112_000_000_000) },
                hostMemory: { 32 * 1024 * 1024 * 1024 }, hostCores: 10),
            coordinator: disk)
        metrics.setRuntime(.init(state: .running, executable: "/fixture/container"))
        metrics.setInventory(
            .init(
                containers: usage.containers, networks: [], images: usage.images, volumes: usage.volumes, clusters: [],
                nodes: []))
        metrics.setVisible(true, probe: { await status.probe(at: clock.now) }, latestStatus: { await status.latest })
        defer { metrics.setVisible(false, probe: {}, latestStatus: { nil }) }
        await awaitDashboardValue { metrics.round?.measurements.values.contains(where: { $0.stats != nil }) == true }
        for tick in 2...5 {
            await clock.waitForSleeper(at: clock.now + .seconds(5), count: 2)
            await clock.advance(5)
            await awaitDashboardValue { metrics.round?.history.count == tick }
        }
        let state = metrics.presentation(runtime: .running)
        #expect(state.budgets?.cpu.used ?? 0 > 0)
        #expect(state.showsCache != legacyMemory)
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

    private func capture(
        _ state: ResourceDashboardState, frame: Frame, scheme: ColorScheme, width: Int
    ) async throws {
        let bitmap = try await renderOffscreen(
            ResourceDashboardView(
                state: state, search: "", activate: { _ in }, reclaimSpace: {},
                startRuntime: frame == .offline ? {} : nil, revealLog: frame == .offline ? {} : nil),
            scheme: scheme, size: CGSize(width: width, height: 680))
        let png = try #require(bitmap.representation(using: .png, properties: [:]))
        if let directory = ProcessInfo.processInfo.environment["WIRED_DASHBOARD_RENDER_DIR"] {
            let root = URL(fileURLWithPath: directory, isDirectory: true)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            let appearance = scheme == .dark ? "dark" : "light"
            try png.write(to: root.appending(path: "\(frame.rawValue)-\(appearance)-\(width).png"))
        }
    }

    private enum Frame: String, CaseIterable {
        case busy
        case legacyBusy = "busy-legacy"
        case idle, helpers, offline

        var isBusy: Bool { self == .busy || self == .legacyBusy }

        var imageNote: String? {
            switch self {
            case .busy, .legacyBusy: nil
            case .idle: "1 of 1 unused"
            case .helpers: "1 of 2 unused"
            case .offline: "Unused unknown"
            }
        }

        var sections: [ResourceDashboardState.Section] {
            switch self {
            case .busy, .legacyBusy: [.budgets, .running, .disk]
            case .idle: [.budgets, .running, .disk, .stopped]
            case .helpers: [.status, .helpers, .disk]
            case .offline: [.status, .disk]
            }
        }
    }
}
