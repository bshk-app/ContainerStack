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

    @Test func runtimeFailureDetailAppearsOnlyWithTheOfflineLayout() throws {
        var offline = ResourceDashboardFixture.offline.state
        let reason = "The runtime helper could not start."
        offline.strip?.detail = reason
        #expect(WelcomeDashboardReadout(state: offline, visible: false).statusDetail == reason)

        var helpers = ResourceDashboardFixture.helpers.state
        helpers.strip?.detail = reason
        #expect(WelcomeDashboardReadout(state: helpers, visible: true).statusDetail == nil)
    }

    @Test func visibleBusyReadoutUsesDashboardHeaderText() {
        let readout = WelcomeDashboardReadout(state: busy, visible: true)
        #expect(readout.status == nil)
        #expect(readout.cpu == "at least 0.8 of 8 cores")
        #expect(readout.memoryTitle == "Memory held on this Mac by VMs")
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

    enum Layout: CaseIterable {
        case offline, busy, idle, helpers
    }

    @Test(arguments: Layout.allCases, [false, true])
    func readoutMatchesEachLayoutAndVisibility(layout: Layout, visible: Bool) {
        var state = busy
        switch layout {
        case .offline: state = ResourceDashboardFixture.offline.state
        case .busy: break
        case .idle: state = ResourceDashboardFixture.idle.state
        case .helpers: state = ResourceDashboardFixture.helpers.state
        }
        state.disk = busy.disk
        state.disk.measured = "Measured at 9:41 · Retry in 12 s"

        let readout = WelcomeDashboardReadout(state: state, visible: visible)
        let expectedStatus: String? =
            switch (layout, visible) {
            case (.offline, _), (.idle, true), (.helpers, true): state.strip?.title
            case (.busy, true): nil
            case (_, false): "Open the Dashboard to see the values."
            }
        #expect(readout.status == expectedStatus)
        if visible && layout == .idle {
            #expect(readout.cpu == "0 of 10 cores")
            #expect(readout.memory == "0 of 32 GB host memory")
        } else {
            #expect(readout.cpu == (layout == .busy && visible ? state.budgets?.cpu.headline.text : nil))
            #expect(readout.memory == (layout == .busy && visible ? state.budgets?.memory.headline.text : nil))
        }
        #expect(readout.disk == (visible ? state.disk.headline.text : nil))
        #expect(readout.diskMeasurement == (visible ? state.disk.measured : nil))
        #expect(readout.status != nil || readout.cpu != nil)
    }

    @Test func onlyVisibleIdleShowsZeroCPUAndMemoryWithTheStrip() {
        let state = ResourceDashboardFixture.idle.state
        let visible = WelcomeDashboardReadout(state: state, visible: true)
        #expect(visible.status == "No VMs are running")
        #expect(visible.cpuNumber?.value == "0")
        #expect(visible.memoryNumber?.value == "0")
        #expect(visible.memoryFraction == 0)
        let hidden = WelcomeDashboardReadout(state: state, visible: false)
        #expect(hidden.cpu == nil)
        #expect(hidden.memory == nil)
    }

    @Test func visibleBusyReadoutWithNoDiskTotalShowsDashboardStatus() {
        var state = busy
        state.disk.total = nil
        state.disk.measured = "Disk sizes unavailable · Updating"
        let readout = WelcomeDashboardReadout(state: state, visible: true)
        #expect(readout.disk == "—")
        #expect(readout.diskMeasurement == state.disk.measured)
    }

    @Test(arguments: [
        ResourceDashboardFixture.offline.state,
        ResourceDashboardFixture.idle.state,
        ResourceDashboardFixture.helpers.state,
    ])
    func visibleNonBusyReadoutWithNoDiskTotalOmitsDisk(_ fixture: ResourceDashboardState) throws {
        var state = fixture
        let strip = try #require(state.strip)
        state.disk.total = nil
        state.disk.measured = "Disk sizes unavailable · Updating"
        let readout = WelcomeDashboardReadout(state: state, visible: true)
        #expect(readout.status == strip.title)
        #expect(readout.disk == nil)
        #expect(readout.diskMeasurement == nil)
    }

    @Test func visibleBusyReadoutOmitsStripTitle() throws {
        var state = busy
        state.strip = try #require(ResourceDashboardFixture.offline.state.strip)
        #expect(WelcomeDashboardReadout(state: state, visible: true).status == nil)
    }

    @Test func memoryReadoutUsesTheConfiguredHeadlineWithoutAKnownRoot() throws {
        var state = busy
        var budgets = try #require(state.budgets)
        budgets.memory.rootKnown = false
        budgets.memory.configured = .init(bytes: 2 << 30)
        state.layout = .busy(budgets)
        let readout = WelcomeDashboardReadout(state: state, visible: true)
        #expect(readout.memoryTitle == "Memory configured for running VMs")
        #expect(readout.memory == budgets.memory.headline.text)
    }

    @Test(.timeLimit(.minutes(2))) func modelReadoutFollowsActualDashboardVisibility() async throws {
        let clock = DashboardIntegrationClock()
        let transport = DashboardIntegrationTransport()
        let model = DashboardAppHandoffTests().makeModel(
            clock: clock, transport: transport, gate: StepGates(), held: ["worker": .init(bytes: 1 << 30)])
        await transport.setContainerReplies([#"[{"Id":"worker","Names":["/worker"],"State":"running"}]"#])
        await model.refreshContainers()
        model.setResourceDashboardVisible(true)
        defer { model.setResourceDashboardVisible(false) }
        let metrics = model.dashboardMetrics
        await awaitDashboardValue { metrics.round?.measurements.values.first?.stats != nil }
        await clock.waitForSleeper(at: clock.now + .seconds(5), count: 2)
        await clock.advance(5)
        await awaitDashboardValue { metrics.round?.cpuIsComplete == true }
        let state = metrics.presentation(runtime: model.runtimeState, inventoryError: model.dashboardInventoryWarning)
        let budgets = try #require(state.budgets)
        #expect(budgets.cpu.used != nil)
        #expect(budgets.memory.held != nil)

        let visible = WelcomeDashboardReadout(model: model)
        #expect(visible.cpu == budgets.cpu.headline.text)
        #expect(visible.memory == budgets.memory.headline.text)

        model.setResourceDashboardVisible(false)
        let hidden = WelcomeDashboardReadout(model: model)
        #expect(hidden.status == "Open the Dashboard to see the values.")
        #expect(hidden.cpu == nil)
        #expect(hidden.memory == nil)
        #expect(hidden.disk == nil)
        #expect(hidden.diskMeasurement == nil)
    }

    @Test func runtimeThatHasNotStartedShowsOnlyTheDashboardStripStatus() throws {
        let model = RuntimeViewModel(startsRuntime: false)
        let state = model.dashboardMetrics.presentation(
            runtime: model.runtimeState, inventoryError: model.dashboardInventoryWarning)
        let strip = try #require(state.strip)
        let readout = WelcomeDashboardReadout(model: model)
        #expect(readout.status == strip.title)
        #expect(readout.cpu == nil)
        #expect(readout.memory == nil)
    }
}
