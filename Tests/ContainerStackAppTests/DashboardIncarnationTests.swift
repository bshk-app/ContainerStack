import ContainerStackCore
import Foundation
import Testing

@testable import ContainerStackApp

@MainActor @Suite(.timeLimit(.minutes(1)))
struct DashboardIncarnationTests {
    @Test func foreignReturnRestartsStatsAndLoadsEachSizeBeforeTheNextTick() async throws {
        let clock = DashboardIntegrationClock()
        let transport = DashboardIntegrationTransport()
        let model = DashboardAppHandoffTests().makeModel(
            clock: clock, transport: transport, gate: StepGates(),
            held: ["one": .init(bytes: 64, startIdentity: "A"), "two": .init(bytes: 32, startIdentity: "B")])
        await transport.setReplyID("docker-id-1", for: "one")
        await transport.setReplyID("docker-id-2", for: "two")
        let containers = """
            [{"Id":"docker-id-1","Names":["/one"],"State":"running"},
             {"Id":"docker-id-2","Names":["/two"],"State":"running"}]
            """
        await transport.setContainerReplies([containers])
        for name in ["one", "two"] {
            let limit: Int64 = name == "one" ? 1024 : 2048
            await transport.setInspectReplies([.limit(limit), .limit(2 * limit)], for: name)
        }
        await model.refreshContainers()
        model.setResourceDashboardVisible(true)
        defer { model.setResourceDashboardVisible(false) }
        let metrics = model.dashboardMetrics
        await awaitDashboardValue {
            metrics.round?.measurements.values.compactMap(\.stats).count == 2 && metrics.sizes.count == 2
        }
        #expect(await transport.statsCount == 2)
        #expect(await transport.inspectCount == 2)

        await clock.advance(1)
        model.applyState(socketResponds: true, foreignBridge: .init(socketPath: "/fixture/dashboard.sock"))
        await awaitDashboardValue { metrics.hasCurrentHost }
        #expect(metrics.round == nil)
        #expect(metrics.sizes.isEmpty)
        let returnTime = clock.now
        model.applyState(socketResponds: true)
        await awaitDashboardValue {
            metrics.round?.measurements.values.compactMap(\.stats).count == 2 && metrics.sizes.count == 2
        }
        let rows = metrics.presentation(runtime: .running).running
        #expect(rows.count == 2)
        #expect(rows.allSatisfy { $0.used != nil })
        #expect(rows.first { $0.name == "one" }?.size == .known(2048))
        #expect(rows.first { $0.name == "two" }?.size == .known(4096))
        #expect(await transport.statsCount == 4)
        #expect(await transport.inspectCount == 4)
        #expect(clock.now == returnTime)
    }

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
        let previousRoundID = metrics.round?.id
        await clock.advance(change == .temporarilyMissing ? 3 : 4)
        await awaitDashboardValue {
            metrics.round?.id != previousRoundID && metrics.round?.measurements.values.first?.stats?.read != nil
        }
        let next = try #require(metrics.presentation(runtime: .running).running.first)
        let lastPoint = try #require(metrics.round?.history.last)
        #expect(lastPoint.cores == (change == .replaced ? nil : next.displayedCPU))
        #expect(lastPoint.time == (change == .replaced ? start : clock.now))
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
        await awaitDashboardValue { metrics.sizes.count == 1 }
        let state = metrics.presentation(runtime: .running)
        let first = try #require(state.running.first)
        #expect(first.name == "worker")
        #expect(first.used != nil)
        #expect(first.size == .known(2 * 1024 * 1024 * 1024))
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

    @Test(arguments: [false, true])
    func rootlessRecoveryKeepsEachPublishedSampleAfterIdentityReset(fromForeign: Bool) async throws {
        let clock = DashboardIntegrationClock()
        let transport = DashboardIntegrationTransport()
        let model = DashboardAppHandoffTests().makeModel(
            clock: clock, transport: transport, gate: StepGates(),
            held: ["worker": .init(bytes: 64, startIdentity: "A")])
        let worker = #"[{"Id":"docker-id-1","Names":["/worker"],"State":"running"}]"#
        await transport.setReplyID("docker-id-1", for: "worker")
        await transport.setContainerReplies([worker, worker])
        await model.refreshContainers()
        model.setResourceDashboardVisible(true)
        defer { model.setResourceDashboardVisible(false) }
        let metrics = model.dashboardMetrics
        await awaitDashboardValue { metrics.round?.measurements.values.first?.stats != nil }
        #expect(metrics.targets.first?.startIdentity == "A")

        await clock.advance(1)
        model.steps.systemStatus = { _ in "status stopped" }
        if fromForeign {
            model.applyState(socketResponds: true, foreignBridge: .init(socketPath: "/fixture/dashboard.sock"))
        } else {
            model.applyState(socketResponds: false)
        }
        _ = await model.systemStatusOutput()
        #expect(metrics.host == nil)
        model.applyState(socketResponds: true)
        if fromForeign {
            await awaitDashboardValue { metrics.round != nil }
        } else {
            await model.refreshContainers()
            await awaitDashboardValue { metrics.round?.measurements.count == 1 }
        }
        let first = try #require(metrics.round)
        #expect(metrics.targets.first?.startIdentity == nil)
        #expect(first.measurements.values.first?.stats != nil)
        #expect(metrics.presentation(runtime: .running).running.first?.used != nil)
        let next = clock.now + .seconds(5)
        await clock.waitForSleeper(at: next)
        await clock.advance(5)
        await awaitDashboardValue { metrics.round?.id != first.id }
        #expect(metrics.round?.cpuIsComplete == true)
        #expect(metrics.presentation(runtime: .running).running.first?.displayedCPU != nil)
    }

    private func host(_ root: URL, identity: String) -> DashboardHostMetrics {
        .init(
            root: root, held: ["worker": .init(bytes: 64, startIdentity: identity)],
            helpers: [], complete: true, missing: [])
    }
}
