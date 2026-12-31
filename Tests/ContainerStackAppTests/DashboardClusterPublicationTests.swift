import ContainerStackCore
import Foundation
import Testing

@testable import ContainerStackApp

@MainActor @Suite(.timeLimit(.minutes(1)))
struct DashboardClusterPublicationTests {
    @Test func clusterWarningRequiresAFailureFromTheCurrentEpoch() async throws {
        let model = makeApp()
        model.clusters = section(list: { throw URLError(.networkConnectionLost) })
        await model.clusters.refresh()
        let warning = try #require(model.clusters.inventoryError)
        #expect(model.dashboardInventoryWarning == warning)

        model.clearInventoryForStop()
        #expect(model.clusters.inventoryError == warning)
        #expect(model.dashboardInventoryWarning == nil)

        await model.clusters.refresh()
        #expect(model.dashboardInventoryWarning == warning)
    }

    @Test func clusterListsStayUnknownAcrossRuntimeRestartUntilNextPoll() async throws {
        let cluster = try clusterFixture()
        let nodes = try nodeFixture()
        let model = makeApp()
        model.clusters = section(list: {
            .init(clusters: [cluster], nodes: Set(nodes.map(\.name)), nodeSummaries: nodes)
        })
        await model.clusters.refresh()
        #expect(model.dashboardInventory.clusters == [cluster])
        #expect(model.dashboardInventory.nodes == nodes)
        #expect(model.dashboardMetrics.inventory.clusters == [cluster])
        #expect(model.dashboardMetrics.inventory.nodes == nodes)

        let epoch = model.inventoryEpoch
        model.applyState(socketResponds: false)
        model.applyState(socketResponds: true)
        #expect(model.inventoryEpoch != epoch)
        #expect(model.dashboardInventory.clusters == nil)
        #expect(model.dashboardInventory.nodes == nil)
        #expect(model.dashboardMetrics.inventory.clusters == nil)
        #expect(model.dashboardMetrics.inventory.nodes == nil)
        #expect(model.clusters.availability == .capable)
        #expect(model.clusters.rows.map(\.id) == [cluster.name])

        await model.clusters.refresh()
        #expect(model.dashboardInventory.clusters == [cluster])
        #expect(model.dashboardInventory.nodes == nodes)
        #expect(model.dashboardMetrics.inventory.clusters == [cluster])
        #expect(model.dashboardMetrics.inventory.nodes == nodes)
    }

    @Test func anInFlightClusterReadCannotPublishIntoTheNewDashboardEpoch() async throws {
        let cluster = try clusterFixture()
        let nodes = try nodeFixture()
        let list = StepGates()
        let model = makeApp()
        model.clusters = section(list: {
            await list.pass("list")
            return .init(clusters: [cluster], nodes: Set(nodes.map(\.name)), nodeSummaries: nodes)
        })
        await list.hold("list")
        let old = Task { await model.clusters.refresh() }
        await list.waitUntilEntered("list")
        model.clearInventoryForStop()
        await list.release("list")
        _ = await old.value
        #expect(model.dashboardInventory.clusters == nil)
        #expect(model.dashboardInventory.nodes == nil)
        #expect(model.dashboardMetrics.inventory.clusters == nil)
        #expect(model.dashboardMetrics.inventory.nodes == nil)

        await model.clusters.refresh()
        #expect(model.dashboardInventory.clusters == [cluster])
        #expect(model.dashboardMetrics.inventory.nodes == nodes)
    }

    @Test func clusterRefreshFailureReachesTheMetricsWithoutAView() async throws {
        let cluster = try clusterFixture()
        let nodes = try nodeFixture()
        let model = makeApp()
        var fail = false
        model.clusters = section(list: {
            if fail { throw URLError(.networkConnectionLost) }
            return .init(clusters: [cluster], nodes: Set(nodes.map(\.name)), nodeSummaries: nodes)
        })
        await model.clusters.refresh()
        #expect(model.dashboardMetrics.inventory.clusters == [cluster])
        #expect(model.dashboardMetrics.inventory.nodes == nodes)
        fail = true
        await model.clusters.refresh()
        #expect(model.dashboardMetrics.inventory.clusters == nil)
        #expect(model.dashboardMetrics.inventory.nodes == nil)
    }

    private func makeApp() -> RuntimeViewModel {
        DashboardAppHandoffTests().makeModel(
            clock: DashboardIntegrationClock(), transport: DashboardIntegrationTransport(), gate: StepGates())
    }

    private func section(list: @escaping () async throws -> ClusterInventory) -> ClusterSectionModel {
        ClusterSectionModel(
            services: .init(
                capability: { .capable }, list: list, checkAPI: { _ in .notReady },
                run: { _, _ in }, stopForRestart: { _ in }))
    }

    private func nodeFixture() throws -> [DockerContainerSummary] {
        try JSONDecoder().decode(
            [DockerContainerSummary].self,
            from: Data(#"[{"Id":"id","Names":["/dev-worker-1"],"State":"running","Mounts":[]}]"#.utf8))
    }

    @Test
    func publishesNodeSummariesWithRecordsAndMarksFailureUnknown() async throws {
        let cluster = try clusterFixture()
        let nodes = try nodeFixture()
        var fail = false
        var lists = 0
        let model = ClusterSectionModel(
            services: .init(
                capability: { .capable },
                list: {
                    lists += 1
                    if fail { throw URLError(.networkConnectionLost) }
                    return ClusterInventory(
                        clusters: [cluster], nodes: Set(nodes.map(\.name)), nodeSummaries: nodes)
                },
                checkAPI: { _ in .notReady }, run: { _, _ in }, stopForRestart: { _ in }))
        #expect(model.dashboardClusterInventory == nil)
        await model.refresh()
        #expect(model.dashboardClusterInventory?.clusters == [cluster])
        #expect(model.dashboardClusterInventory?.nodes == nodes)
        fail = true
        await model.refresh()
        #expect(model.dashboardClusterInventory == nil)
        #expect(lists == 2)
    }
}
