import ContainerStackCore
import Foundation
import Testing

@testable import ContainerStackApp

@MainActor @Suite(.timeLimit(.minutes(1)))
struct DashboardIncarnationTests {
    enum IdentityChange: CaseIterable {
        case discovered, replaced, temporarilyMissing
    }

    @Test(arguments: IdentityChange.allCases)
    func hostIdentityChangesOnlyResetStatsForAConfirmedReplacement(change: IdentityChange) async throws {
        let clock = DashboardIntegrationClock()
        let transport = DashboardIntegrationTransport()
        let hostGate = StepGates()
        let held: [String: DashboardHeldVM] =
            change == .discovered
            ? [:] : ["worker": .init(bytes: 64, startIdentity: "A")]
        let model = DashboardAppHandoffTests().makeModel(
            clock: clock, transport: transport, gate: hostGate, held: held)
        await transport.setContainerReplies([#"[{"Id":"worker","Names":["/worker"],"State":"running"}]"#])
        await model.refreshContainers()
        let start = clock.now
        model.setResourceDashboardVisible(true)
        defer {
            model.setResourceDashboardVisible(false)
            Task { await hostGate.release("scan") }
        }
        let metrics = model.dashboardMetrics
        await awaitDashboardValue { metrics.round?.measurements.values.first?.stats != nil }
        await awaitDashboardValue { metrics.sizes.count == 1 }
        let first = try #require(metrics.presentation(runtime: .running).running.first)
        #expect(first.used != nil)
        #expect(first.cpuText == "Measuring")
        await clock.waitForSleeper(at: start + .seconds(5), count: 2)
        await hostGate.hold("scan")
        await clock.advance(1)
        let root = URL(filePath: "/fixture/runtime")
        switch change {
        case .discovered:
            metrics.setHost(host(root, identity: "A"))
        case .replaced:
            metrics.setHost(host(root, identity: "B"))
        case .temporarilyMissing:
            metrics.setHost(nil)
            #expect(metrics.presentation(runtime: .running).running.first?.used?.bytes == first.used?.bytes)
            await clock.advance(1)
            metrics.setHost(host(root, identity: "A"))
        }
        let updated = try #require(metrics.presentation(runtime: .running).running.first)
        #expect(updated.used?.bytes == (change == .replaced ? nil : first.used?.bytes))
        #expect(updated.cpuText == "Measuring")
        if change != .replaced { #expect(updated.memoryText == first.memoryText) }
        #expect(await transport.statsCount == 1)
        await clock.advance(change == .temporarilyMissing ? 3 : 4)
        await awaitDashboardValue {
            metrics.round?.measurements.values.first?.stats?.read != nil
                && metrics.round?.history.last?.time == clock.now
        }
        let next = try #require(metrics.presentation(runtime: .running).running.first)
        #expect(next.used?.bytes == first.used?.bytes)
        #expect(next.cpuText == (change == .replaced ? "Measuring" : "0.39"))
        #expect(await transport.statsCount == 2)
    }

    @Test func scanBeforeContainerListStartsWithKnownIdentity() async throws {
        let clock = DashboardIntegrationClock()
        let transport = DashboardIntegrationTransport()
        let model = DashboardAppHandoffTests().makeModel(
            clock: clock, transport: transport, gate: StepGates(),
            held: ["worker": .init(bytes: 64, startIdentity: "A")])
        await transport.setContainerReplies(["[]", #"[{"Id":"worker","Names":["/worker"],"State":"running"}]"#])
        await model.refreshContainers()
        let start = clock.now
        model.setResourceDashboardVisible(true)
        defer { model.setResourceDashboardVisible(false) }
        let metrics = model.dashboardMetrics
        await awaitDashboardValue { metrics.hasCurrentHost }
        #expect(metrics.presentation(runtime: .running).running.first?.name == "Other VMs")
        #expect(metrics.targets.isEmpty)
        #expect(await transport.statsCount == 0)

        await model.refreshContainers()
        await awaitDashboardValue { metrics.round?.measurements.values.first?.stats != nil }
        let state = metrics.presentation(runtime: .running)
        let first = try #require(state.running.first)
        #expect(first.name == "worker")
        #expect(first.used != nil)
        #expect(metrics.targets.first?.startIdentity == "A")
        #expect(state.running.count == 1)
        await clock.waitForSleeper(at: start + .seconds(5), count: 2)
        await clock.advance(1)
        metrics.setHost(host(URL(filePath: "/fixture/runtime"), identity: "A"))
        #expect(metrics.presentation(runtime: .running).running.first?.memoryText == first.memoryText)
        await clock.advance(4)
        await awaitDashboardValue { metrics.round?.cpuIsComplete == true }
        #expect(metrics.presentation(runtime: .running).running.first?.cpuText == "0.39")
        #expect(await transport.statsCount == 2)
    }

    private func host(_ root: URL, identity: String) -> DashboardHostMetrics {
        .init(
            root: root, held: ["worker": .init(bytes: 64, startIdentity: identity)],
            helpers: [], complete: true, missing: [])
    }
}
