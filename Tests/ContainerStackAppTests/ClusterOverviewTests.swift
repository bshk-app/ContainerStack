import ContainerStackCore
import Testing

@testable import ContainerStackApp

@MainActor
struct ClusterOverviewTests {
    @Test func failedInventoryShowsAnUnknownCountAndHidesRows() async throws {
        let fake = ClusterFake()
        fake.listFails = true
        let model = fake.model()
        await model.refresh()
        #expect(model.overview?.count == "–")
        #expect(model.overview?.rows.isEmpty == true)
        #expect(model.inventoryError == "cluster list: missing key status.state")

        fake.cluster = try clusterFixture()
        fake.listFails = false
        await model.refresh()
        #expect(model.overview?.count == "1 / 1")
        #expect(model.overview?.rows.count == 1)
        #expect(model.inventoryError == nil)

        fake.listFails = true
        await model.refresh()
        #expect(model.overview?.count == "–")
        #expect(model.overview?.rows.isEmpty == true)
        #expect(model.inventoryError == "cluster list: missing key status.state")
    }

    @Test func summaryUsesTheSharedInventoryAndHidesWhenUnsupported() async throws {
        let running = try clusterFixture()
        let stopped = try clusterFixture(
            name: "paused", state: "stopped", worker: "stopped", controlPlane: "stopped")
        var capability = ClusterCapability.capable
        var inventory = ClusterInventory()
        let model = ClusterSectionModel(
            services: ClusterSectionServices(
                capability: { capability }, list: { inventory }, checkAPI: { _ in .notReady },
                run: { _, _ in }, stopForRestart: { _ in }))
        #expect(model.overview == nil)
        await model.refresh()
        #expect(model.overview?.count == "0 / 0")
        #expect(model.overview?.rows.isEmpty == true)

        inventory = ClusterInventory(
            clusters: [running, stopped], nodes: Set((running.nodes + stopped.nodes).map(\.name)))
        await model.refresh()
        #expect(model.overview?.count == "1 / 2")
        #expect(
            model.overview?.rows.map(\.overviewDetail) == [
                "API not ready · v1.35.5 · 2 nodes · https://127.0.0.1:6445",
                "Stopped · v1.35.5 · 2 nodes · https://127.0.0.1:6445",
            ])

        capability = .noClusterStart
        await model.refresh()
        #expect(model.overview == nil)
    }
}
