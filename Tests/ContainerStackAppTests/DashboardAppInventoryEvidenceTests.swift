import ContainerStackCore
import Foundation
import Testing

@testable import ContainerStackApp

@MainActor @Suite(.timeLimit(.minutes(1)))
struct DashboardAppInventoryEvidenceTests {
    private static let running = #"[{"Id":"docker-id-1","Names":["/worker"],"State":"running"}]"#

    @Test(arguments: [false, true])
    func overlappingContainerReadsRecordTheOlderSuccessUnderTheNewerFailure(returns: Bool) async {
        let transport = DashboardIntegrationTransport()
        let model = DashboardAppHandoffTests().makeModel(
            clock: DashboardIntegrationClock(), transport: transport, gate: StepGates(),
            held: ["worker": .init(bytes: 277, startIdentity: "old-pid")])
        await transport.setContainerReplies([Self.running, "[]", "invalid", returns ? Self.running : "[]"])
        await model.refreshContainers()
        model.setResourceDashboardVisible(true)
        defer { model.setResourceDashboardVisible(false) }
        let metrics = model.dashboardMetrics
        await awaitDashboardValue { metrics.hasCurrentHost && metrics.hasCurrentBuilders }
        #expect(metrics.presentation(runtime: .running).running.first?.held?.bytes == 277)

        await transport.gates.hold("containers-2")
        let older = Task { await model.refreshContainers() }
        await transport.gates.waitUntilEntered("containers-2")
        await model.refreshContainers()
        await transport.gates.release("containers-2")
        await older.value
        #expect(metrics.inventory.failedLists.contains(.containers))
        #expect(metrics.inventory.containers?.isEmpty == true)
        let afterOlderSuccess = metrics.presentation(runtime: .running)
        #expect(afterOlderSuccess.running.isEmpty)
        #expect(afterOlderSuccess.budgets?.memory.held?.bytes == 0)

        await model.refreshContainers()
        let final = metrics.presentation(runtime: .running)
        #expect(!metrics.inventory.failedLists.contains(.containers))
        if returns {
            #expect(final.running.map(\.name) == ["worker"])
            #expect(final.running.first?.held == nil)
            #expect(final.budgets?.memory.held == nil)
            #expect(metrics.targets.first?.startIdentity == nil)
        } else {
            #expect(final.running.isEmpty)
            #expect(final.budgets?.memory.held?.bytes != 277)
        }
    }

    @Test func hiddenContainerRefreshRecordsAStopAndReturnWithTheSameID() async {
        let transport = DashboardIntegrationTransport()
        let scans = StepGates()
        let model = DashboardAppHandoffTests().makeModel(
            clock: DashboardIntegrationClock(), transport: transport, gate: scans,
            held: ["worker": .init(bytes: 277, startIdentity: "old-pid")])
        await transport.setContainerReplies([Self.running, "[]", Self.running])
        await model.refreshContainers()
        model.setResourceDashboardVisible(true)
        let metrics = model.dashboardMetrics
        await awaitDashboardValue { metrics.hasCurrentHost && metrics.hasCurrentBuilders }
        #expect(metrics.presentation(runtime: .running).running.first?.held?.bytes == 277)
        model.setResourceDashboardVisible(false)
        await scans.hold("scan")
        defer {
            model.setResourceDashboardVisible(false)
            Task { await scans.release("scan") }
        }

        await model.refreshContainers()
        await model.refreshContainers()
        model.setResourceDashboardVisible(true)
        let first = metrics.presentation(runtime: .running)
        #expect(first.running.map(\.name) == ["worker"])
        #expect(first.running.first?.held == nil)
        #expect(first.budgets?.memory.held == nil)
        #expect(metrics.targets.first?.startIdentity == nil)
    }
}
