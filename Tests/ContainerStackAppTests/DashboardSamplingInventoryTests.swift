import Foundation
import Testing

@testable import ContainerStackApp
@testable import ContainerStackCore

@MainActor @Suite(.timeLimit(.minutes(1)))
struct DashboardSamplingInventoryTests {
    enum HistoryHandoff: CaseIterable {
        case visibleRootChange, hiddenTwice, publishedReplacement, lastTargetLeaves
    }

    @Test(arguments: HistoryHandoff.allCases)
    func dashboardKeepsChartHistoryUntilTheNextPublication(scenario: HistoryHandoff) async throws {
        let clock = DashboardIntegrationClock()
        let transport = DashboardIntegrationTransport()
        let scans = StepGates()
        let model = DashboardAppHandoffTests().makeModel(clock: clock, transport: transport, gate: scans)
        await transport.setContainerReplies([Self.worker])
        await model.refreshContainers()
        model.setResourceDashboardVisible(true)
        defer {
            model.setResourceDashboardVisible(false)
            Task { await scans.release("scan") }
        }
        let metrics = model.dashboardMetrics
        await awaitDashboardValue { metrics.round?.measurements.values.first?.stats != nil }
        await clock.waitForSleeper(at: clock.now + .seconds(5), count: 2)
        await clock.advance(5)
        await awaitDashboardValue { metrics.round?.cpuIsComplete == true }
        let published = try #require(metrics.round)
        let measured = try #require(published.cpuCores)

        await clock.advance(1)
        await scans.hold("scan")
        switch scenario {
        case .visibleRootChange:
            model.steps.systemStatus = { _ in "status running\npaths.appRoot /fixture/replacement" }
            _ = await model.systemStatusOutput()
            #expect(metrics.host == nil)
            let interim = try #require(metrics.presentation(runtime: .running).budgets?.cpu)
            #expect(interim.statusText == "Measuring")
            #expect(interim.used == nil)
            #expect(interim.points.last?.cores == measured)
            #expect(interim.points.last?.secondsAgo == 1)
            await scans.release("scan")
            await awaitDashboardValue {
                metrics.round?.id != published.id && metrics.round?.measurements.values.first?.stats != nil
            }
            let afterScan = try #require(metrics.presentation(runtime: .running).budgets?.cpu.points)
            #expect(afterScan.suffix(2).map(\.cores) == [measured, nil])
        case .hiddenTwice:
            for _ in 1...2 {
                model.setResourceDashboardVisible(false)
                model.setResourceDashboardVisible(true)
                #expect(metrics.round == nil)
                let points = try #require(metrics.presentation(runtime: .running).budgets?.cpu.points)
                #expect(points.last?.cores == measured)
            }
        case .publishedReplacement:
            model.setResourceDashboardVisible(false)
            model.setResourceDashboardVisible(true)
            #expect(metrics.presentation(runtime: .running).budgets?.cpu.points.last?.cores == measured)
            metrics.publishRound(
                .init(
                    id: UUID(), runtime: published.runtime, measurements: [:],
                    history: [.init(time: clock.now, cores: 2)]))
            let points = try #require(metrics.presentation(runtime: .running).budgets?.cpu.points)
            #expect(points.map(\.cores) == [2])
            #expect(points.map(\.secondsAgo) == [0])
        case .lastTargetLeaves:
            model.supersedeInventoryReads()
            #expect(metrics.targets.isEmpty)
            #expect(metrics.round == nil)
            let points = try #require(metrics.presentation(runtime: .running).budgets?.cpu.points)
            #expect(points.last?.cores == measured)
            #expect(points.last?.secondsAgo == 1)
        }
    }

    @Test(arguments: [false, true])
    func foreignBridgeHidesTheChartUntilStatsAreAvailableAgain(hideBeforeBridge: Bool) async throws {
        let clock = DashboardIntegrationClock()
        let transport = DashboardIntegrationTransport()
        let scans = StepGates()
        let model = DashboardAppHandoffTests().makeModel(clock: clock, transport: transport, gate: scans)
        await transport.setContainerReplies([Self.worker])
        await model.refreshContainers()
        model.setResourceDashboardVisible(true)
        defer {
            model.setResourceDashboardVisible(false)
            Task { await scans.release("scan") }
        }
        let metrics = model.dashboardMetrics
        await awaitDashboardValue { metrics.round?.measurements.values.first?.stats != nil }
        await clock.waitForSleeper(at: clock.now + .seconds(5), count: 2)
        await clock.advance(5)
        await awaitDashboardValue { metrics.round?.cpuIsComplete == true }
        let measured = try #require(metrics.round?.cpuCores)

        await clock.advance(1)
        if hideBeforeBridge { model.setResourceDashboardVisible(false) }
        await scans.hold("scan")
        #expect(metrics.isResourceDashboardVisible == !hideBeforeBridge)
        let bridge = ForeignBridge(socketPath: "/fixture/dashboard.sock")
        model.applyState(socketResponds: true, foreignBridge: bridge)
        if hideBeforeBridge { model.setResourceDashboardVisible(true) }
        let foreign = try #require(metrics.presentation(runtime: .foreignBridge(bridge)).budgets?.cpu)
        #expect(foreign.statusText == "Not measured")
        #expect(foreign.points.isEmpty)

        model.applyState(socketResponds: true)
        let local = try #require(metrics.presentation(runtime: .running).budgets?.cpu)
        #expect(local.statusText == "Measuring")
        #expect(local.points.last?.cores == measured)
        #expect(local.points.last?.secondsAgo == 1)
    }

    enum OccupiedHistoryReturn: CaseIterable {
        case recent, expired, changedRuntime, changedRoot
    }

    @Test(arguments: OccupiedHistoryReturn.allCases)
    func returningDashboardPreservesRecentHistoryAcrossRuntimeChanges(scenario: OccupiedHistoryReturn) async throws {
        let clock = DashboardIntegrationClock()
        let transport = DashboardIntegrationTransport()
        let scans = StepGates()
        let model = DashboardAppHandoffTests().makeModel(clock: clock, transport: transport, gate: scans)
        await transport.setContainerReplies([Self.worker])
        await model.refreshContainers()
        model.setResourceDashboardVisible(true)
        defer {
            model.setResourceDashboardVisible(false)
            Task { await scans.release("scan") }
        }
        let metrics = model.dashboardMetrics
        await awaitDashboardValue { metrics.round?.measurements.values.first?.stats != nil }
        await clock.waitForSleeper(at: clock.now + .seconds(5), count: 2)
        await clock.advance(5)
        await awaitDashboardValue { metrics.round?.cpuIsComplete == true }
        let previous = try #require(metrics.presentation(runtime: .running).budgets?.cpu)
        let measured = try #require(previous.used)
        #expect(previous.points.last?.cores == measured)

        await clock.advance(1)
        model.setResourceDashboardVisible(false)
        await clock.advance(scenario == .expired ? 301 : 149)
        if scenario == .changedRuntime {
            model.clearInventoryForStop()
            await transport.setContainerReplies([Self.worker])
            await model.refreshContainers()
        } else if scenario == .changedRoot {
            #expect(metrics.host?.root.path == "/fixture/runtime")
            model.steps.systemStatus = { _ in "status running\npaths.appRoot /fixture/replacement" }
            _ = await model.systemStatusOutput()
        }
        await scans.hold("scan")
        model.setResourceDashboardVisible(true)
        if scenario == .changedRoot {
            await awaitDashboardValue { metrics.host == nil }
        }
        let first = metrics.presentation(runtime: .running)
        let cpu = try #require(first.budgets?.cpu)
        #expect(first.running.first?.cpuText == "Measuring")
        #expect(first.running.first?.used == nil)
        #expect(cpu.statusText == "Measuring")
        #expect(cpu.used == nil)
        if scenario == .expired {
            #expect(cpu.points.isEmpty)
        } else {
            #expect(cpu.points.last?.cores == measured)
            #expect(cpu.points.last?.secondsAgo == 150)
        }
        if scenario == .changedRuntime || scenario == .changedRoot {
            await scans.release("scan")
            await awaitDashboardValue { metrics.round?.measurements.values.first?.stats != nil }
            if scenario == .changedRoot {
                #expect(metrics.host?.root.path == "/fixture/replacement")
            }
            let points = try #require(metrics.presentation(runtime: .running).budgets?.cpu.points)
            #expect(points.suffix(2).map(\.cores) == [measured, nil])
        }
    }

    enum EarlyTarget: CaseIterable {
        case builder, node, builderWithFailedContainers
    }

    @Test(arguments: EarlyTarget.allCases)
    func coldLaunchWaitsForTheFirstContainerListEvenWithAnEarlyTarget(early: EarlyTarget) async throws {
        let clock = DashboardIntegrationClock()
        let transport = DashboardIntegrationTransport()
        let model = DashboardAppHandoffTests().makeModel(clock: clock, transport: transport, gate: StepGates())
        let root = FileManager.default.temporaryDirectory
        model.steps.systemStatus = { _ in "status running\npaths.appRoot \(root.path)" }
        model.applyState(socketResponds: false)
        let first = early == .builderWithFailedContainers ? "invalid response" : Self.worker
        await transport.setContainerReplies([first])
        await transport.gates.hold("containers-1")
        await transport.gates.hold("networks")

        let earlyID: String
        if early == .node {
            let cluster = try #require(
                KubernetesCluster.decodeList(Data(Self.cluster.utf8)).first)
            let node = try JSONDecoder().decode(
                DockerContainerSummary.self,
                from: Data(#"{"Id":"node","Names":["/node"],"State":"running"}"#.utf8))
            model.clusters = ClusterSectionModel(
                services: .init(
                    capability: { .capable },
                    list: { ClusterInventory(clusters: [cluster], nodeSummaries: [node]) },
                    checkAPI: { _ in .ready }, run: { _, _ in }, stopForRestart: { _ in }))
            await model.clusters.refresh()
            earlyID = "node"
        } else {
            await transport.setBuilderPresent()
            earlyID = "builder"
        }
        let turn = model.admit(.start, origin: .launch)
        let launch = Task { await model.execute(.start, turn) }
        let start = clock.now
        model.setResourceDashboardVisible(true)
        defer {
            model.setResourceDashboardVisible(false)
            Task {
                await transport.gates.release("containers-1")
                await transport.gates.release("networks")
            }
        }
        await transport.gates.waitUntilEntered("containers-1")
        let metrics = model.dashboardMetrics
        await awaitDashboardValue {
            metrics.hasCurrentHost && metrics.targets.count == 1 && metrics.sizes.count == 1
        }
        #expect(metrics.inventory.containers == nil)
        await clock.waitForSleeper(at: start + .seconds(5))
        let premature = await transport.statsCount
        #expect(premature == 0)
        if premature != 0 {
            await transport.gates.release("containers-1")
            await transport.gates.release("networks")
            _ = await launch.value
            return
        }
        await clock.advance(1)
        await transport.gates.release("containers-1")
        await transport.gates.waitUntilEntered("networks")
        let expected = early == .builderWithFailedContainers ? Set([earlyID]) : Set([earlyID, "worker"])
        await awaitDashboardValue { metrics.targets.count == expected.count && metrics.sizes.count == expected.count }
        await awaitDashboardValue { metrics.round != nil }
        let sampled = Set((metrics.round?.measurements ?? [:]).compactMap { $0.value.stats?.id })
        #expect(sampled == expected)
        #expect(metrics.round?.cpuCores == nil)
        await transport.gates.release("networks")
        #expect(await launch.value == .completed(true))
        guard sampled == expected else { return }
        await clock.waitForSleeper(at: clock.now + .seconds(5))
        await clock.advance(5)
        await awaitDashboardValue { metrics.round?.cpuIsComplete == true }
        #expect(await transport.statsCount == 2 * expected.count)
    }

    @Test func emptyTargetsClearMeasurementsAndLeaveAnAgingChartGap() async {
        let clock = DashboardIntegrationClock()
        let transport = DashboardIntegrationTransport()
        let model = DashboardAppHandoffTests().makeModel(
            clock: clock, transport: transport, gate: StepGates(), held: ["other": .init(bytes: 64)])
        await transport.setContainerReplies([Self.worker, "[]", Self.worker])
        await model.refreshContainers()
        model.setResourceDashboardVisible(true)
        defer {
            model.setResourceDashboardVisible(false)
            Task { await transport.gates.release("stats") }
        }
        let metrics = model.dashboardMetrics
        await awaitDashboardValue { metrics.round?.measurements.values.first?.stats != nil }
        let key = metrics.targets.first
        await clock.waitForSleeper(at: clock.now + .seconds(5), count: 2)
        await clock.advance(5)
        await awaitDashboardValue { metrics.round?.cpuIsComplete == true }
        let stop = clock.now
        await clock.waitForSleeper(at: stop + .seconds(5), count: 2)
        await model.refreshContainers()
        await clock.waitForCancellation(at: stop + .seconds(5), count: 1)
        await awaitDashboardValue { metrics.round != nil }
        let empty = metrics.presentation(runtime: .running)
        #expect(metrics.round?.measurements.isEmpty ?? true)
        #expect(empty.budgets?.cpu.points.last?.cores == nil)
        #expect(empty.budgets?.cpu.points.last?.secondsAgo == 0)

        await clock.advance(301)
        await clock.waitForSleeper(at: clock.now + .seconds(5))
        let expired = clock.now
        #expect(metrics.chartTime == expired)
        #expect(metrics.presentation(runtime: .running).budgets?.cpu.points.isEmpty == true)
        await clock.advance(5)
        await clock.waitForSleeper(at: clock.now + .seconds(5))
        #expect(metrics.chartTime == expired)
        await transport.gates.hold("stats")
        await model.refreshContainers()
        await transport.gates.waitUntilEntered("stats", count: 3)
        let returning = metrics.presentation(runtime: .running)
        #expect(metrics.targets.first == key)
        #expect(returning.budgets?.memory.measuring == true)
        #expect(returning.running.first { $0.target == .container("worker") }?.cpuText == "Measuring")
        #expect(returning.running.first { $0.target == .container("worker") }?.used == nil)
    }

    enum HistoryReturn: CaseIterable {
        case stoppedBeforeHiding, stoppedWhileHidden, restartedWithoutVMs
    }

    @Test(arguments: HistoryReturn.allCases)
    func emptyDashboardRestoresHistoryAfterVisibilityOrRuntimeChange(scenario: HistoryReturn) async {
        let clock = DashboardIntegrationClock()
        let transport = DashboardIntegrationTransport()
        let scans = StepGates()
        let model = DashboardAppHandoffTests().makeModel(
            clock: clock, transport: transport, gate: scans, held: ["other": .init(bytes: 64)])
        await transport.setContainerReplies([Self.worker, "[]"])
        await model.refreshContainers()
        model.setResourceDashboardVisible(true)
        defer { model.setResourceDashboardVisible(false) }
        let metrics = model.dashboardMetrics
        await awaitDashboardValue { metrics.round?.measurements.values.first?.stats != nil }
        await clock.waitForSleeper(at: clock.now + .seconds(5), count: 2)
        await clock.advance(5)
        await awaitDashboardValue { metrics.round?.cpuIsComplete == true }

        await clock.advance(1)
        switch scenario {
        case .stoppedBeforeHiding:
            await model.refreshContainers()
            await awaitDashboardValue { metrics.round?.measurements.isEmpty == true }
            model.setResourceDashboardVisible(false)
            await clock.advance(1)
            model.setResourceDashboardVisible(true)
        case .stoppedWhileHidden:
            model.setResourceDashboardVisible(false)
            await model.refreshContainers()
            await clock.advance(1)
            model.setResourceDashboardVisible(true)
        case .restartedWithoutVMs:
            model.clearInventoryForStop()
            model.applyState(socketResponds: false)
            await clock.advance(1)
            model.applyState(socketResponds: true)
            await model.refreshContainers()
        }
        let scanCount = await scans.count("scan")
        await clock.advance(5)
        await scans.waitUntilEntered("scan", count: scanCount + 1)
        await awaitDashboardValue { metrics.round?.measurements.isEmpty == true }
        let points = metrics.presentation(runtime: .running).budgets?.cpu.points ?? []
        #expect(metrics.targets.isEmpty)
        #expect(metrics.round?.measurements.isEmpty == true)
        #expect(points.contains { $0.cores != nil })
        #expect(points.last?.cores == nil)
    }

    @Test func supersededEmptyConfigurationStillResetsTheReturningTarget() async {
        let clock = DashboardIntegrationClock()
        let transport = DashboardIntegrationTransport()
        let model = DashboardAppHandoffTests().makeModel(clock: clock, transport: transport, gate: StepGates())
        await transport.setContainerReplies([Self.worker])
        await model.refreshContainers()
        let metrics = model.dashboardMetrics
        model.setResourceDashboardVisible(true)
        defer { model.setResourceDashboardVisible(false) }
        await awaitDashboardValue { metrics.round?.measurements.values.first?.stats != nil }
        await clock.waitForSleeper(at: clock.now + .seconds(5), count: 2)
        await clock.advance(5)
        await awaitDashboardValue { metrics.round?.cpuIsComplete == true }
        await clock.waitForSleeper(at: clock.now + .seconds(5), count: 2)
        await clock.advance(1)

        let original = metrics.inventory
        var empty = original
        empty.containers = []
        metrics.setInventory(empty)
        metrics.setInventory(original)
        await awaitDashboardValue { metrics.sizes.count == 1 }
        await clock.advance(4)
        await awaitDashboardValue { metrics.round?.measurements.values.first?.stats != nil }
        #expect(metrics.targets.count == 1)
        #expect(metrics.round?.cpuCores == nil)
        #expect(metrics.round?.history.contains { $0.cores == nil } == true)
    }

    private static let worker = #"[{"Id":"worker","Names":["/worker"],"State":"running"}]"#
    private static let cluster = """
        [{"configuration":{"name":"demo","kubernetesVersion":"1.33","remove":false,"sharedImageStore":false,
          "creationDate":"2026-12-28T00:00:00Z","nodes":[{"name":"node","roles":["worker"]}]},
          "status":{"state":"running","nodes":[{"name":"node","status":"running"}]}}]
        """
}
