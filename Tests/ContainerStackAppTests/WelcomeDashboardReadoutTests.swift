import Testing

@testable import ContainerStackApp

@MainActor
struct WelcomeDashboardReadoutTests {
    private let busy = ResourceDashboardState(
        layout: .busy(
            .init(
                cpu: .init(hostCores: 8, used: 0.8, missing: ["worker"]),
                memory: .init(host: 16 << 30, held: .init(bytes: 1 << 30, partial: true)))),
        disk: .init(measured: "Measured at 9:41 · Stale", total: 2_500_000_000, hasCompleteTotal: false))

    @Test func visibleBusyReadoutUsesDashboardHeaderText() {
        let readout = WelcomeDashboardReadout(state: busy, visible: true)
        #expect(readout.status == nil)
        #expect(readout.cpu == "at least 0.8 of 8 cores")
        #expect(readout.memory == "at least 1.0 of 16 GB host memory")
        #expect(readout.disk == "reported 2.5 GB")
        #expect(readout.diskMeasurement == "Measured at 9:41 · Stale")
    }

    @Test func visibleReadoutUsesDashboardSamplingStatus() throws {
        var state = busy
        var budgets = try #require(state.budgets)
        budgets.cpu.used = nil
        state.layout = .busy(budgets)
        #expect(WelcomeDashboardReadout(state: state, visible: true).cpu == "Measuring")
        budgets.cpu.expectsStats = false
        state.layout = .busy(budgets)
        #expect(WelcomeDashboardReadout(state: state, visible: true).cpu == "Not measured")
    }

    @Test(arguments: [
        ResourceDashboardState.Layout.busy(
            .init(cpu: .init(hostCores: 8, used: 1), memory: .init(host: 16 << 30, held: .init(bytes: 1 << 30)))),
        .idle, .helpers,
    ])
    func readoutWithNoActiveBudgetsKeepsOnlyTheDiskSnapshot(layout: ResourceDashboardState.Layout) {
        var state = busy
        state.layout = layout
        let readout = WelcomeDashboardReadout(state: state, visible: state.budgets == nil)
        #expect(readout.status == "Open the Dashboard to see the values.")
        #expect(readout.cpu == nil)
        #expect(readout.memory == nil)
        #expect(readout.disk == "reported 2.5 GB")
        #expect(readout.diskMeasurement == "Measured at 9:41 · Stale")
    }

    @Test func runtimeThatHasNotStartedShowsOnlyTheDashboardStripStatus() throws {
        let model = RuntimeViewModel(startsRuntime: false)
        var state = model.dashboardMetrics.presentation(
            runtime: model.runtimeState, inventoryError: model.dashboardInventoryWarning)
        let strip = try #require(state.strip)
        state.disk = busy.disk
        let readout = WelcomeDashboardReadout(state: state, visible: false)
        #expect(readout.status == strip.title)
        #expect(readout.cpu == nil)
        #expect(readout.memory == nil)
        #expect(readout.disk == nil)
        #expect(readout.diskMeasurement == nil)
    }
}
