import ContainerStackCore
import Foundation
import Testing

@testable import ContainerStackApp

@MainActor @Suite(.timeLimit(.minutes(1)))
struct DashboardCoverageProjectionTests {
    @Test(arguments: [1, 3])
    func cpuHeaderCountsAndNamesEachUnmatchedVM(otherCount: Int) async throws {
        let clock = DashboardIntegrationClock()
        let transport = DashboardIntegrationTransport()
        let otherNames = (1...otherCount).map { "unmatched-\($0)" }
        let held = Dictionary(
            uniqueKeysWithValues: (otherNames + ["worker"]).map { ($0, DashboardHeldVM(bytes: 64)) })
        let model = DashboardAppHandoffTests().makeModel(
            clock: clock, transport: transport, gate: StepGates(), held: held)
        let worker = #"{"Id":"worker","Names":["/worker"],"State":"running"}"#
        let pending = #"{"Id":"pending","Names":["/pending"],"State":"running"}"#
        await transport.setContainerReplies(["[\(worker)]", "[\(worker),\(pending)]"])
        await model.refreshContainers()
        model.setResourceDashboardVisible(true)
        defer { model.setResourceDashboardVisible(false) }
        let metrics = model.dashboardMetrics
        await awaitDashboardValue { metrics.round?.measurements.values.first?.stats != nil }
        await clock.waitForSleeper(at: clock.now + .seconds(5), count: 2)
        await clock.advance(5)
        await awaitDashboardValue { metrics.round?.cpuIsComplete == true }
        if otherCount == 3 { await model.refreshContainers() }

        let cpu = try #require(metrics.presentation(runtime: .running).budgets?.cpu)
        #expect(cpu.used != nil)
        let expected = otherCount == 1 ? otherNames : otherNames + ["pending"]
        #expect(Set(cpu.uncountedVMs) == Set(expected))
        let note = DashboardUncountedVMs(names: cpu.uncountedVMs)
        #expect(note.detail == (otherCount == 1 ? "unmatched-1 is not counted" : "4 VMs are not counted"))
        for name in expected { #expect(note.fullLabel.contains(name)) }
    }
}
