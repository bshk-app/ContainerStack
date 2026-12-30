import ContainerStackCore
import Foundation
import Testing

@testable import ContainerStackApp

@MainActor
struct DashboardClusterPublicationTests {
    @Test
    func publishesNodeSummariesWithRecordsAndMarksFailureUnknown() async throws {
        let cluster = try clusterFixture()
        let nodes = try JSONDecoder().decode(
            [DockerContainerSummary].self,
            from: Data(#"[{"Id":"id","Names":["/dev-worker-1"],"State":"running","Mounts":[]}]"#.utf8))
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
