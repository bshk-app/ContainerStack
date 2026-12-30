import ContainerStackCore
import Foundation
import Testing

@testable import ContainerStackApp

@MainActor
struct DashboardMetricsModelTests {
    @Test func idleRequiresBothInventoryAndFootprintCoverage() {
        let model = DashboardMetricsModel(socketPath: "/unused/dashboard.sock")
        let empty = DashboardMetricsInventory(
            containers: [], networks: [], images: [], volumes: [], clusters: [], nodes: [])
        let root = URL(fileURLWithPath: "/test/runtime")
        model.setInventory(empty)
        model.setBuilders([])
        #expect(model.presentation(runtime: .running).sections == [.budgets, .running, .disk])

        model.setHost(.init(root: root, held: [:], helpers: [], complete: true, missing: []))
        #expect(model.presentation(runtime: .running).sections == [.status, .disk, .stopped])
    }

    @Test func unknownInventoryPreventsIdleEvenWithAnEmptyHostScan() {
        let model = DashboardMetricsModel(socketPath: "/unused/dashboard.sock")
        model.setBuilders([])
        model.setHost(
            .init(root: URL(fileURLWithPath: "/test/runtime"), held: [:], helpers: [], complete: true, missing: []))
        #expect(model.presentation(runtime: .running).sections == [.budgets, .running, .disk])
    }
}
