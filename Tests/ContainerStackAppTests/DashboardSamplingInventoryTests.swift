import ContainerStackCore
import Foundation
import Testing

@testable import ContainerStackApp

@MainActor @Suite(.timeLimit(.minutes(1)))
struct DashboardSamplingInventoryTests {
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
        if metrics.chartTime != nil { await awaitDashboardValue { metrics.chartTime == clock.now } }
        #expect(metrics.presentation(runtime: .running).budgets?.cpu.points.isEmpty == true)
        await transport.gates.hold("stats")
        await model.refreshContainers()
        await transport.gates.waitUntilEntered("stats", count: 3)
        let returning = metrics.presentation(runtime: .running)
        #expect(metrics.targets.first == key)
        #expect(returning.budgets?.memory.measuring == true)
        #expect(returning.running.first { $0.target == .container("worker") }?.cpuText == "Measuring")
        #expect(returning.running.first { $0.target == .container("worker") }?.used == nil)
    }

    private static let worker = #"[{"Id":"worker","Names":["/worker"],"State":"running"}]"#
    private static let cluster = """
        [{"configuration":{"name":"demo","kubernetesVersion":"1.33","remove":false,"sharedImageStore":false,
          "creationDate":"2026-12-28T00:00:00Z","nodes":[{"name":"node","roles":["worker"]}]},
          "status":{"state":"running","nodes":[{"name":"node","status":"running"}]}}]
        """
}
