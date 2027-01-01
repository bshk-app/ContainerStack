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
        let busy = model.presentation(runtime: .running)
        #expect(busy.sections == [.budgets, .running, .disk])
        #expect(busy.budgets != nil)

        model.setHost(.init(root: root, held: [:], helpers: [], complete: true, missing: []))
        let idle = model.presentation(runtime: .running)
        #expect(idle.sections == [.budgets, .running, .disk])
        #expect(idle.budgets == nil)
        #expect(idle.strip?.title == "No VMs are running")
    }

    @Test func unknownInventoryPreventsIdleEvenWithAnEmptyHostScan() {
        let model = DashboardMetricsModel(socketPath: "/unused/dashboard.sock")
        model.setBuilders([])
        model.setHost(
            .init(root: URL(fileURLWithPath: "/test/runtime"), held: [:], helpers: [], complete: true, missing: []))
        let busy = model.presentation(runtime: .running)
        #expect(busy.sections == [.budgets, .running, .disk])
        #expect(busy.budgets != nil)
    }

    @Test func reclaimButtonBelongsOnlyToIdleLayouts() {
        let model = DashboardMetricsModel(socketPath: "/unused/dashboard.sock")
        #expect(!model.presentation(runtime: .running).disk.canReclaim)

        model.setInventory(.init(containers: [], networks: [], images: [], volumes: [], clusters: [], nodes: []))
        model.setBuilders([])
        let root = URL(fileURLWithPath: "/fixture/runtime")
        model.setHost(.init(root: root, held: [:], helpers: [], complete: true, missing: []))
        #expect(model.presentation(runtime: .running).disk.canReclaim)

        model.setHost(
            .init(
                root: root, held: [:],
                helpers: [
                    .init(name: "socktainer-dns-abc", metadata: .init(networkID: "abc"), running: true, heldBytes: 64)
                ], complete: true, missing: []))
        #expect(model.presentation(runtime: .running).disk.canReclaim)
        #expect(!model.presentation(runtime: .offline("Fixture")).disk.canReclaim)
    }
}
