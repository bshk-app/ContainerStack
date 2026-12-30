import Foundation
import Testing

@testable import ContainerStackApp
@testable import ContainerStackCore

@MainActor
struct DashboardWiringReviewTests {
    private let root = URL(fileURLWithPath: "/fixture/runtime")

    @Test func unverifiedFootprintIsExcludedAndMarksBothTotalsPartial() throws {
        let model = makeModel()
        let worker = try container()
        let scan = VMFootprintReader(boundary: IncompleteFootprint()).scan(root: root.path)
        try #require(scan.issues.count == 1)
        let host = DashboardHostMetrics.project(scan, root: root, helpers: [])
        #expect(host.held.keys.sorted() == ["worker"])
        #expect(host.missing.isEmpty)
        model.setInventory(.init(containers: [worker], networks: [], clusters: [], nodes: []))
        model.setHost(host)

        let state = model.presentation(runtime: .running)
        #expect(state.runningSummary == "1 VM")
        #expect(state.running.map(\.name) == ["project"])
        #expect(state.budgets?.memory.coveredHeld?.memory == "at least 64 MB")
        #expect(state.running.first?.heldText == "≥ 64 MB")
        #expect(state.running.first?.children.first?.heldText == "64 MB")

        let helper = DashboardHelperBundle(
            name: "socktainer-dns-abc", metadata: .init(networkID: "abc"), running: true, heldBytes: 64)
        model.setInventory(.init(containers: [], networks: [], clusters: [], nodes: []))
        model.setHost(.init(root: root, held: [:], helpers: [], complete: false, missing: []))
        #expect(model.presentation(runtime: .running).budgets != nil)
        model.setHost(.init(root: root, held: [:], helpers: [helper], complete: false, missing: []))
        #expect(model.presentation(runtime: .running).budgets != nil)
    }

    @Test func cpuAndGroupDistinguishBaselineFailureAndPendingChildren() throws {
        let model = makeModel()
        model.publishRound(round([:]))
        #expect(model.presentation(runtime: .running).budgets?.cpu.statusText == "Measuring")
        model.setInventory(.init(containers: [try container()]))
        let vm = try #require(model.targets.first)
        let stats = try JSONDecoder().decode(
            DashboardStats.self, from: Data(#"{"id":"worker","read":"2026-12-30T00:00:00.000000000Z"}"#.utf8))
        model.publishRound(round([vm: .init(stats: stats, rates: .unavailable, retryAt: nil)]))
        #expect(model.presentation(runtime: .running).budgets?.cpu.statusText == "Measuring")
        #expect(model.presentation(runtime: .running).running.first?.cpuText == "")
        model.publishRound(round([vm: .init(stats: nil, rates: .unavailable, retryAt: nil)]))
        #expect(model.presentation(runtime: .running).running.first?.cpuText == "Measuring")
        model.publishRound(round([vm: .init(stats: nil, rates: .unavailable, retryAt: .now)]))
        let failed = model.presentation(runtime: .running)
        #expect(failed.budgets?.cpu.statusText == "No data")
        #expect(failed.running.first?.cpuText == "No data")
    }

    @Test func helperOnlyStackInBusyLayoutHasNoGuestDataOrSize() throws {
        let model = makeModel()
        let worker = try container(state: "exited")
        let networks = try JSONDecoder().decode(
            [DockerNetworkSummary].self,
            from: Data(
                #"[{"Id":"abc","Name":"frontend","Labels":{"com.docker.compose.project":"project"}}]"#.utf8))
        model.setInventory(.init(containers: [worker], networks: networks))
        model.setHost(
            .init(
                root: root, held: [:],
                helpers: [
                    .init(name: "socktainer-dns-abc", metadata: .init(networkID: "abc"), running: true, heldBytes: 64)
                ], complete: true, missing: []))
        model.publishRound(round([:]))
        let group = try #require(model.presentation(runtime: .running).running.first)
        #expect(group.cpuText == "—")
        #expect(group.memoryText == "— not reported")
        #expect(group.size == .unknown)
    }

    @Test func noClusterStartIsKnownEmptyButUnavailableIsUnknown() async {
        for capability in [ClusterCapability.noClusterStart, .probeUnavailable] {
            let model = ClusterSectionModel(
                services: .init(
                    capability: { capability },
                    list: {
                        Issue.record("Unexpected cluster list")
                        return .init()
                    },
                    checkAPI: { _ in .ready }, run: { _, _ in }, stopForRestart: { _ in }))
            await model.refresh()
            #expect((model.dashboardClusterInventory?.clusters == []) == (capability == .noClusterStart))
        }
    }

    @Test func busyKindsOmitNotesAndPartialIdleSubtotalsAreQualified() throws {
        let model = makeModel()
        let worker = try container(state: "exited")
        let second = try container(id: "second", state: "exited")
        let accounting = DashboardDiskAccounting(
            snapshot: try JSONDecoder().decode(
                DashboardDiskUsage.self,
                from: Data(
                    #"{"LayersSize":0,"Containers":[{"Id":"worker","SizeRw":2048},{"Id":"second"}],"Volumes":[]}"#.utf8)
            ),
            containers: [worker, second])
        let busy = model.diskPresentation(
            accounting, unusedImages: nil, runtime: .running,
            layout: .busy(.init(cpu: .init(hostCores: 8, used: 0), memory: .init(host: 8))))
        #expect(busy.kinds.count == 4)
        #expect(busy.kinds.allSatisfy { $0.note == nil })
        let idle = model.diskPresentation(accounting, unusedImages: nil, runtime: .running, layout: .idle)
        #expect(idle.breakdown.first { $0.name == "Containers" }?.note?.hasPrefix("≥ 2") == true)
    }

    @Test func discoveredProjectWinsOverARegisteredStackUsingAnotherFile() {
        let registered = ComposeStack(name: "project", fileURL: URL(fileURLWithPath: "/fixture/A.yaml"))
        let discovered = ComposeStack(name: "project", fileURL: URL(fileURLWithPath: "/fixture/B.yaml"))
        let inventory = DashboardRouting.Inventory(stackIDs: DashboardRouting.stackIDs([registered, discovered]))
        #expect(DashboardRouting.resolve(.stack("project"), inventory: inventory).selection == .stack(discovered.id))
    }

    @Test func nodeFocusIsConsumedOnlyOnceAndCanBeRequestedAgain() {
        let route = DashboardRouting.resolve(
            .node(cluster: "dev", name: "worker"),
            inventory: .init(clusterNodes: ["dev": ["worker"]]))
        var navigation = DashboardNavigation()
        var resources = ResourceSelection()
        _ = route.apply(navigation: &navigation, resources: &resources)

        #expect(resources.takeClusterNode(among: ["worker"]) == "worker")
        #expect(resources.takeClusterNode(among: ["worker"]) == nil)
        #expect(resources.clusterName == "dev")

        _ = route.apply(navigation: &navigation, resources: &resources)
        #expect(resources.takeClusterNode(among: ["worker"]) == "worker")
    }

    @Test(arguments: [RuntimeOperation.start, .restartBridge(replacingSibling: false)])
    func healthyLifecycleCompletionReloadsOpenStacks(operation: RuntimeOperation) async {
        let transport = GatedDockerTransport(answers: [
            "/_ping": "OK", "/version": "{}", "/info": "{}", "/containers/json": "[]",
            "/images/json": "[]", "/volumes": #"{"Volumes":[]}"#, "/networks": "[]",
        ])
        let model = RuntimeViewModel(
            socketPath: "/fixture/dashboard.sock", startsRuntime: false,
            dockerContextStore: InMemoryDockerContext().store, dockerContextTakeoverPreference: .inMemory(),
            client: DockerAPIClient(transport: transport))
        let runtime = FakeRuntime()
        runtime.socketAnswers = true
        runtime.agentIsRegistered = true
        model.steps = runtime.steps()
        model.applyState(socketResponds: true)
        let before = model.stackRefreshRevision
        let result = await model.run(operation, origin: .user)
        #expect(result == .completed(true))
        #expect(model.stackRefreshRevision == before + 1)
    }

    @Test(arguments: [false, true])
    func emptyTablesHaveNoColumnHeaders(searching: Bool) {
        let table = ResourceDashboardTable(
            rows: [], columns: ResourceDashboardColumns.running(held: true, width: 890), searchActive: searching,
            activate: { _ in })
        #expect(!table.showsColumnHeaders)
    }

    @Test func chartHoverResolvesTheLatestValueAtThePointer() {
        var hover = DashboardChartHover()
        hover.move(to: 0)
        #expect(hover.point(in: [.init(secondsAgo: 0, cores: 1)])?.cores == 1)
        #expect(hover.point(in: [.init(secondsAgo: 0, cores: 2)])?.cores == 2)
        #expect(hover.point(in: []) == nil)
    }

    @Test func unreadableBuilderIsNamedOnceInHeldCoverage() throws {
        let model = makeModel()
        let builder = try JSONDecoder().decode(
            DockerContainerSummary.self,
            from: Data(
                #"{"Id":"apple","Names":["/buildkit"],"State":"running"}"#.utf8))
        model.setBuilders([builder])
        model.setHost(
            .init(
                root: root, held: ["buildkit": .init(bytes: nil)],
                helpers: [], complete: true, missing: ["buildkit"]))
        #expect(model.presentation(runtime: .running).budgets?.memory.missing == ["Image builder"])
    }

    @Test func commitmentCopyUsesApprovedWarningsAndUnknownBand() {
        #expect(
            DashboardCopy.commitmentWarning(.approaching)
                == "VM sizes are above 50% of host memory. VMs that fill up can slow other apps.")
        #expect(
            DashboardCopy.commitmentWarning(.high)
                == "VM sizes are above 80% of host memory. VMs that fill up can put this Mac under memory pressure.")
        #expect(DashboardCopy.sizeNotMeasured == "Not measured")
    }

    @Test func startingAndStaleFixturesUseMeasurementCopy() {
        #expect(ResourceDashboardFixture.starting.state.disk.measured == "Disk sizes unavailable · Updating")
        #expect(ResourceDashboardFixture.offline.state.disk.measured?.hasSuffix(" · Stale") == true)
        #expect(ResourceDashboardFixture.idle.state.stoppedSummary.isEmpty)
    }

    private func makeModel() -> DashboardMetricsModel {
        .init(socketPath: "/fixture/dashboard.sock", transport: DashboardIntegrationTransport())
    }

    private func container(id: String = "worker", state: String = "running") throws -> DockerContainerSummary {
        try JSONDecoder().decode(
            DockerContainerSummary.self,
            from: Data(
                #"{"Id":"\#(id)","Names":["/\#(id)"],"State":"\#(state)","Labels":{"com.docker.compose.project":"project"}}"#
                    .utf8))
    }

    private func round(_ samples: [DashboardVM: DashboardMeasurement]) -> DashboardRound {
        .init(id: UUID(), runtime: "", measurements: samples, history: [])
    }
}

private struct IncompleteFootprint: VMFootprintReader.Boundary {
    func canonicalPath(_ path: String) throws(VMFootprintReader.Failure) -> String { path }
    func processIDs() throws(VMFootprintReader.Failure) -> [Int32] { [11, 12] }
    func identity(_ pid: Int32) throws(VMFootprintReader.Failure) -> VMFootprintReader.Identity {
        .init(pid: pid, startSeconds: 1, startMicroseconds: 1, bsdName: "")
    }
    func executable(_ pid: Int32) throws(VMFootprintReader.Failure) -> String {
        "/fixture/com.apple.Virtualization.VirtualMachine.xpc/Contents/MacOS/com.apple.Virtualization.VirtualMachine"
    }
    func vnodeDescriptors(_ pid: Int32) throws(VMFootprintReader.Failure) -> [Int32] { [1] }
    func vnodePath(_ pid: Int32, descriptor: Int32) throws(VMFootprintReader.Failure) -> VMFootprintReader.VnodePath? {
        guard pid == 11 else { throw .systemCall("vnode path", 1) }
        return .init(path: "/fixture/runtime/containers/worker/rootfs.ext4", isCurrent: true)
    }
    func physicalFootprint(_ pid: Int32) throws(VMFootprintReader.Failure) -> UInt64 { 64 * 1024 * 1024 }
}
