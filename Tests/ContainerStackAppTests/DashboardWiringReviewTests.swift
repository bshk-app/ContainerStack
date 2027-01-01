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
        model.setInventory(.init(containers: []))
        model.publishRound(round([:]))
        #expect(model.presentation(runtime: .running).budgets?.cpu.statusText == "Not measured")
        model.setInventory(.init(containers: [try container()]))
        let vm = try #require(model.targets.first)
        let stats = try JSONDecoder().decode(
            DashboardStats.self, from: Data(#"{"id":"worker","read":"2026-12-30T00:00:00.000000000Z"}"#.utf8))
        model.publishRound(round([vm: .init(stats: stats, rates: .unavailable, retryAt: nil)]))
        #expect(model.presentation(runtime: .running).budgets?.cpu.statusText == "Measuring")
        let baseline = model.presentation(runtime: .running).running.first
        #expect(baseline?.cpuText == "Measuring")
        #expect(baseline?.stats == .measured)
        model.publishRound(round([vm: .init(stats: nil, rates: .unavailable, retryAt: nil)]))
        let pending = model.presentation(runtime: .running).running.first
        #expect(pending?.cpuText == "Measuring")
        #expect(pending?.stats == .measuring)
        model.publishRound(round([vm: .init(stats: nil, rates: .unavailable, retryAt: .now)]))
        let failed = model.presentation(runtime: .running)
        #expect(failed.budgets?.cpu.statusText == "No data")
        #expect(failed.running.first?.cpuText == "No data")
        model.setInventory(.init(containers: [try container(), try container(id: "second")]))
        let second = try #require(model.targets.first { $0.target.expectedDockerID == "second" })
        model.publishRound(
            round([
                vm: .init(stats: nil, rates: .unavailable, retryAt: .now),
                second: .init(stats: stats, rates: .unavailable, retryAt: nil),
            ]))
        #expect(model.presentation(runtime: .running).budgets?.cpu.statusText == "Measuring")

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

    @Test func budgetKindsOmitNotesAndPartialHelperSubtotalsAreQualified() throws {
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
        let idle = model.diskPresentation(
            accounting, unusedImages: nil, runtime: .running, layout: .idle(.idle(hostCores: 8, hostMemory: 0)))
        #expect(idle.kinds.first { $0.target == .diskKind(.images) }?.note == "Unused unknown")
        let helpers = model.diskPresentation(accounting, unusedImages: nil, runtime: .running, layout: .helpers)
        #expect(helpers.breakdown.first { $0.name == "Containers" }?.note?.hasPrefix("≥ 2") == true)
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
        #expect(model.stackRefreshRevision > before)
        #expect(model.dashboardInventory.containers == [])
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
                == "VM sizes reach 50% of host memory. VMs that fill up can slow other apps.")
        #expect(
            DashboardCopy.commitmentWarning(.high)
                == "VM sizes reach 80% of host memory. VMs that fill up can put this Mac under memory pressure.")
        #expect(DashboardCopy.sizeNotMeasured == "Not measured")
    }

    @Test func warningTextsAreAccurateAtTheExactThresholds() {
        let half = DashboardMemory.commitment(sizes: [.known(50)], hostBytes: 100)
        let fourFifths = DashboardMemory.commitment(sizes: [.known(80)], hostBytes: 100)
        #expect(half.band == .approaching)
        #expect(fourFifths.band == .high)
        #expect(
            DashboardCopy.commitmentWarning(half.band)
                == "VM sizes reach 50% of host memory. VMs that fill up can slow other apps.")
        #expect(
            DashboardCopy.commitmentWarning(fourFifths.band)
                == "VM sizes reach 80% of host memory. VMs that fill up can put this Mac under memory pressure.")
    }

    @Test func stoppedSummaryAndRowCopyDescribePublishedKinds() throws {
        let model = makeModel()
        let rows = try JSONDecoder().decode(
            [DockerContainerSummary].self,
            from: Data(
                """
                [{"Id":"worker","Names":["/worker"],"Image":"alpine","State":"exited"},
                 {"Id":"stack-member","Names":["/stack-member"],"State":"exited","Labels":{"com.docker.compose.project":"demo"}},
                 {"Id":"builder","Names":["/buildx_buildkit_demo"],"State":"exited"}]
                """.utf8))
        let cluster = try clusterRecord(state: "stopped")
        let nodes = try JSONDecoder().decode(
            [DockerContainerSummary].self,
            from: Data(
                #"[{"Id":"node","Names":["/dev"],"State":"exited","Labels":{"com.apple.container.plugin":"cluster"}}]"#
                    .utf8))
        model.setInventory(.init(containers: rows, networks: [], clusters: cluster, nodes: nodes))
        model.setBuilders([])
        model.setHost(.init(root: root, held: [:], helpers: [], complete: true, missing: []))
        let state = model.presentation(runtime: .running)
        let stopped = Dictionary(uniqueKeysWithValues: state.stopped.map { ($0.name, $0) })
        #expect(state.stoppedSummary == "2 containers, 1 builder, 1 cluster")
        #expect(stopped["worker"]?.subtitle == "Container")
        #expect(stopped["worker"]?.contents == "alpine")
        #expect(stopped["demo"]?.subtitle == "Stack")
        #expect(stopped["demo"]?.contents == "1 container")
        #expect(stopped["buildx_buildkit_demo"]?.subtitle == "Builder")
        #expect(stopped["buildx_buildkit_demo"]?.contents == "1 container")
        #expect(stopped["dev"]?.subtitle == "Cluster")
        #expect(stopped["dev"]?.contents == "1 node · v1.35.5")

        model.setInventory(.init(containers: [], networks: [], clusters: [], nodes: []))
        let empty = model.presentation(runtime: .running)
        #expect(!empty.sections.contains(.stopped))
        #expect(empty.stoppedRowsForTable(search: "") == nil)
    }

    @Test func runningRowsDescribeClusterSharedBuildersAndOtherVMs() throws {
        let model = makeModel()
        let containers = try JSONDecoder().decode(
            [DockerContainerSummary].self,
            from: Data(
                """
                [{"Id":"shared","Names":["/shared"],"State":"running","Labels":{"containerstack.shared.group":"shared"}},
                 {"Id":"session","Names":["/session"],"State":"running",
                  "Labels":{"containerstack.session.group":"shared","containerstack.session.container":"shared"}},
                 {"Id":"builder","Names":["/buildx_buildkit_demo"],"Image":"buildx:latest","State":"running"}]
                """.utf8))
        let nodes = try JSONDecoder().decode(
            [DockerContainerSummary].self,
            from: Data(
                #"[{"Id":"node","Names":["/dev"],"State":"running","Labels":{"com.apple.container.plugin":"cluster"}}]"#
                    .utf8))
        let builders = try JSONDecoder().decode(
            [DockerContainerSummary].self,
            from: Data(
                #"[{"Id":"apple","Names":["/buildkit"],"State":"running","Image":"builder:latest"}]"#.utf8))
        model.setInventory(
            .init(containers: containers, networks: [], clusters: try clusterRecord(state: "running"), nodes: nodes))
        model.setBuilders(builders)
        model.setHost(.init(root: root, held: ["unlisted": .init(bytes: 64)], helpers: [], complete: true, missing: []))
        let rows = Dictionary(uniqueKeysWithValues: model.presentation(runtime: .running).running.map { ($0.name, $0) })
        #expect(rows["dev"]?.subtitle == "Cluster · 1 node")
        #expect(rows["shared"]?.subtitle == "1 VM, 1 session")
        #expect(rows["buildx_buildkit_demo"]?.subtitle == "held until it stops")
        #expect(rows["Image builder"]?.subtitle == "held until it stops")
        #expect(rows["Other VMs"]?.subtitle == "1 VM not in any list")
    }

    private func clusterRecord(state: String) throws -> [KubernetesCluster] {
        try KubernetesCluster.decodeList(
            Data(
                """
                [{"configuration":{"name":"dev","kubernetesVersion":"v1.35.5","remove":false,"sharedImageStore":false,
                  "creationDate":"2026-12-28T00:00:00Z","nodes":[{"name":"dev","roles":["worker"]}]},
                  "status":{"state":"\(state)","nodes":[{"name":"dev","status":"\(state)"}]}}]
                """.utf8))
    }

    @Test func startingProjectionShowsUnavailableDiskMeasurement() {
        let subject = makeModel()
        subject.setRuntime(.init(state: .starting))
        let state = subject.presentation(runtime: .starting)
        #expect(state.disk.measured == "Disk sizes unavailable")
        #expect(state.sections == [.status, .disk])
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
