import ContainerStackCore
import Foundation
import Testing

@testable import ContainerStackApp

@MainActor
struct DashboardStatsAvailabilityTests {
    @Test func dashboardMeasuresUntilFirstContainerListOutcome() async throws {
        let clock = DashboardIntegrationClock()
        let transport = DashboardIntegrationTransport()
        let model = DashboardAppHandoffTests().makeModel(
            clock: clock, transport: transport, gate: StepGates(), held: ["other": .init(bytes: 64)])
        await transport.setContainerReplies(["[]"])
        model.setResourceDashboardVisible(true)
        defer { model.setResourceDashboardVisible(false) }
        let metrics = model.dashboardMetrics
        await awaitDashboardValue { metrics.hasCurrentHost && metrics.hasCurrentBuilders }

        let pending = try #require(metrics.presentation(runtime: .running).budgets)
        #expect(!metrics.inventory.hasContainerListOutcome)
        #expect(pending.cpu.statusText == "Measuring")
        #expect(pending.memory.measuring)

        await model.refreshContainers()
        let state = metrics.presentation(runtime: .running)
        let settled = try #require(state.budgets)
        #expect(state.running.map(\.name) == ["Other VMs"])
        #expect(metrics.inventory.hasContainerListOutcome)
        #expect(settled.cpu.statusText == "Not measured")
        #expect(!settled.memory.measuring)
    }

    @Test func otherVMsOnlyNeverShowMeasuring() async throws {
        let clock = DashboardIntegrationClock()
        let transport = DashboardIntegrationTransport()
        let model = DashboardAppHandoffTests().makeModel(
            clock: clock, transport: transport, gate: StepGates(), held: ["other": .init(bytes: 64)])
        await transport.setContainerReplies(["[]"])
        await model.refreshContainers()
        model.setResourceDashboardVisible(true)
        defer { model.setResourceDashboardVisible(false) }
        let metrics = model.dashboardMetrics
        await awaitDashboardValue { metrics.hasCurrentHost && metrics.hasCurrentBuilders }

        for delay in [0, 10] {
            await clock.advance(delay)
            let state = metrics.presentation(runtime: .running)
            let budgets = try #require(state.budgets)
            #expect(state.running.map(\.name) == ["Other VMs"])
            #expect(metrics.targets.isEmpty)
            #expect(budgets.cpu.statusText == "Not measured")
            #expect(!budgets.memory.measuring)
            #expect(await transport.statsCount == 0)
        }
    }

    @Test(arguments: [false, true])
    func foreignBridgeDoesNotMeasureGuestsAndOnlyShowsVerifiedHeldMemory(verifiedRoot: Bool) async throws {
        let clock = DashboardIntegrationClock()
        let transport = DashboardIntegrationTransport()
        let scans = StepGates()
        let model = DashboardAppHandoffTests().makeModel(clock: clock, transport: transport, gate: scans)
        await transport.setContainerReplies([#"[{"Id":"worker","Names":["/worker"],"State":"running"}]"#])
        await model.refreshContainers()
        let appRoot = verifiedRoot ? "/fixture/runtime" : "relative"
        model.steps.systemStatus = { _ in "status running\npaths.appRoot \(appRoot)" }
        let bridge = ForeignBridge(socketPath: "/fixture/dashboard.sock")
        let foreign = RuntimeState.foreignBridge(bridge)
        model.applyState(socketResponds: true, foreignBridge: bridge)
        model.setResourceDashboardVisible(true)
        defer { model.setResourceDashboardVisible(false) }
        _ = await model.systemStatusOutput()
        let metrics = model.dashboardMetrics
        if verifiedRoot { await awaitDashboardValue { metrics.hasCurrentHost } }

        let state = metrics.presentation(runtime: foreign)
        let budgets = try #require(state.budgets)
        let row = try #require(state.running.first { $0.target == .container("worker") })
        #expect(state.strip?.title == foreign.title)
        #expect(budgets.cpu.statusText == "Not measured")
        #expect(!budgets.memory.measuring)
        #expect(row.cpuText == "—")
        #expect(row.displayedCPU == nil)
        #expect(row.memoryText.hasPrefix("— /"))
        #expect(row.displayedUsed == nil)
        #expect(state.showsHeld == verifiedRoot)
        #expect((row.held != nil) == verifiedRoot)
        #expect((budgets.memory.held != nil) == verifiedRoot)
        #expect(await scans.count("scan") == (verifiedRoot ? 1 : 0))
        #expect(await transport.statsCount == 0)
        try captureDashboardReviewRender(
            ResourceDashboardView(state: state, search: "", activate: { _ in }),
            named: verifiedRoot ? "foreign-local-root" : "foreign-unverified-root", width: 792)
    }
}
