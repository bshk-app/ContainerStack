import ContainerStackCore
import Foundation
import SwiftUI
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
        try captureAvailabilityRenders(metrics.presentation(runtime: .running), named: "other-vms-only")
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
        if verifiedRoot {
            await awaitDashboardValue { metrics.hasCurrentHost }
        } else {
            await clock.waitForSleeper(at: clock.now + .seconds(5))
            await clock.advance(5)
            await clock.waitForSleeper(at: clock.now + .seconds(5))
        }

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
        try captureAvailabilityRenders(state, named: verifiedRoot ? "foreign-local-root" : "foreign-unverified-root")
    }

    private func captureAvailabilityRenders(_ state: ResourceDashboardState, named name: String) throws {
        let view = ResourceDashboardView(state: state, search: "", activate: { _ in })
        for scheme in [ColorScheme.light, .dark] {
            for width in [792, 1192] {
                try captureDashboardReviewRender(view, named: name, width: width, scheme: scheme)
            }
        }
    }

    @Test func foreignEntryReverifiesHeldMemoryAndReturnKeepsIt() async throws {
        let clock = DashboardIntegrationClock()
        let transport = DashboardIntegrationTransport()
        let scans = StepGates()
        let status = StepGates()
        let model = DashboardAppHandoffTests().makeModel(clock: clock, transport: transport, gate: scans)
        await transport.setContainerReplies([Self.worker])
        await model.refreshContainers()
        model.setResourceDashboardVisible(true)
        defer {
            model.setResourceDashboardVisible(false)
            Task {
                await status.release("proof")
                await scans.release("scan")
            }
        }
        let metrics = model.dashboardMetrics
        await awaitDashboardValue { metrics.hasCurrentHost }
        let prior = try #require(metrics.presentation(runtime: .running).running.first?.held?.bytes)
        let previousScans = await scans.count("scan")
        await status.hold("proof")
        await scans.hold("scan")
        model.steps.systemStatus = { _ in
            await status.pass("proof")
            return "status running\npaths.appRoot /fixture/runtime"
        }

        await clock.advance(1)
        let bridge = ForeignBridge(socketPath: "/fixture/dashboard.sock")
        let foreign = RuntimeState.foreignBridge(bridge)
        model.applyState(socketResponds: true, foreignBridge: bridge)
        await status.waitUntilEntered("proof")
        #expect(metrics.presentation(runtime: foreign).running.first?.held == nil)
        #expect(!metrics.presentation(runtime: foreign).showsHeld)
        await status.release("proof")
        await scans.waitUntilEntered("scan", count: previousScans + 1)
        #expect(metrics.presentation(runtime: foreign).running.first?.held == nil)
        await scans.release("scan")
        await awaitDashboardValue { metrics.hasCurrentHost }
        #expect(metrics.presentation(runtime: foreign).running.first?.held?.bytes == prior)

        await status.hold("proof")
        await clock.advance(1)
        model.applyState(socketResponds: true)
        await status.waitUntilEntered("proof", count: 2)
        #expect(metrics.presentation(runtime: .running).showsHeld)
        #expect(metrics.presentation(runtime: .running).running.first?.held?.bytes == prior)
    }

    @Test(arguments: [false, true])
    func unknownRootOmitsTheHeldOmissionLine(foreign: Bool) throws {
        let model = DashboardMetricsModel(socketPath: "/fixture/dashboard.sock")
        let container = try JSONDecoder().decode(
            [DockerContainerSummary].self, from: Data(Self.worker.utf8))
        model.setInventory(.init(containers: container))
        let runtime = foreign ? RuntimeState.foreignBridge(.init(socketPath: "/fixture/dashboard.sock")) : .running
        let memory = try #require(model.presentation(runtime: runtime).budgets?.memory)
        #expect(!memory.rootKnown)
        #expect(memory.heldUnavailable != nil)
        #expect(memory.missing.isEmpty)
        #expect(ResourceDashboardFixture.unknownRoot.state.budgets?.memory.missing == memory.missing)
    }

    @Test(arguments: [false, true])
    func unknownVMSizeIsNotShownAsAPartialZero(verifiedRoot: Bool) throws {
        let model = DashboardMetricsModel(socketPath: "/fixture/dashboard.sock")
        let runtime = RuntimeState.foreignBridge(.init(socketPath: "/fixture/dashboard.sock"))
        model.setRuntime(.init(state: runtime))
        model.setInventory(.init(containers: [], clusters: [], nodes: []))
        if verifiedRoot {
            model.setHost(
                .init(root: URL(filePath: "/fixture/runtime"), held: [:], helpers: [], complete: true, missing: []))
        }
        let memory = try #require(model.presentation(runtime: runtime).budgets?.memory)
        #expect(memory.rootKnown == verifiedRoot)
        #expect(memory.configured == nil)
        #expect(memory.configuredLabel == "Not measured")
    }

    private static let worker = #"[{"Id":"worker","Names":["/worker"],"State":"running"}]"#

}
