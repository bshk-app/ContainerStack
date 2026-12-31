import ContainerStackCore
import Foundation
import Testing

@testable import ContainerStackApp

@MainActor @Suite(.timeLimit(.minutes(2)))
struct DashboardRetainedInventoryTests {
    @Test func offlineSurvivorCopyWaitsForTheEntryScan() async throws {
        let subject = try Fixture(containers: [], held: ["survivor": 64])
        let offline = RuntimeState.offline("Fixture")
        subject.metrics.setRuntime(.init(state: offline, executable: "/fixture/container"))
        subject.show()
        await awaitDashboardValue { subject.metrics.hasCurrentHost }
        #expect(subject.metrics.presentation(runtime: offline).strip?.detail?.contains("1 VM still runs") == true)
        subject.hide()
        await subject.clock.advance(1)
        await subject.scans.hold("scan")
        subject.show()
        defer { subject.hide() }

        #expect(subject.metrics.hasRetainedHost)
        #expect(subject.metrics.presentation(runtime: offline).strip?.detail == "Fixture")
        await subject.scans.release("scan")
        await awaitDashboardValue { subject.metrics.hasCurrentHost }
        #expect(subject.metrics.presentation(runtime: offline).strip?.detail?.contains("1 VM still runs") == true)
    }

    @Test func entryScanChangesHelpersLayoutWhenItFindsAnUnmatchedVM() async throws {
        let helper = DashboardHelperBundle(
            name: "socktainer-dns-helper", metadata: .init(networkID: "frontend-id"), running: true, heldBytes: 64)
        let subject = try Fixture(containers: [], held: [:], helpers: [helper])
        let network = try JSONDecoder().decode(
            DockerNetworkSummary.self, from: Data(#"{"Id":"frontend-id","Name":"frontend"}"#.utf8))
        subject.metrics.setInventory(.init(containers: [], networks: [network], clusters: [], nodes: []))
        subject.show()
        await subject.ready()
        #expect(subject.state.sections.contains(.helpers))
        subject.hide()
        await subject.clock.advance(1)
        await subject.held.set(["new-vm": 128])
        await subject.scans.hold("scan")
        await subject.transport.gates.hold("list")
        subject.show()
        defer {
            subject.hide()
            Task {
                await subject.scans.release("scan")
                await subject.transport.gates.release("list")
            }
        }

        let first = subject.state
        #expect(first.sections.contains(.helpers))
        #expect(first.running.first?.target == .network("frontend-id"))
        await subject.scans.release("scan")
        await awaitDashboardValue { subject.metrics.hasCurrentHost }
        #expect(!subject.metrics.hasCurrentBuilders)
        #expect(!subject.state.sections.contains(.helpers))
        #expect(subject.state.running.first { $0.name == "Other VMs" }?.held?.bytes == 128)
        #expect(subject.state.budgets?.memory.held?.bytes == 192)
    }

    @Test func restartWhileHiddenDiscardsRetainedHostAndIdleEvidenceOnReturn() async throws {
        let subject = try Fixture(containers: ["worker"], held: ["worker": 64])
        subject.show()
        await subject.ready()
        #expect(subject.state.running.first?.held?.bytes == 64)
        subject.hide()
        subject.metrics.setInventory(try Fixture.inventory([]))
        subject.metrics.setRuntime(.init(state: .running, epoch: 1, executable: "/fixture/container"))
        await subject.clock.advance(1)
        await subject.scans.hold("scan")
        await subject.transport.gates.hold("list")
        subject.show()
        defer { subject.hide() }

        let first = subject.state
        #expect(first.budgets != nil)
        #expect(first.budgets?.memory.held == nil)
        #expect(!first.showsHeld)
        #expect(first.running.isEmpty)
        await subject.scans.release("scan")
        await subject.transport.gates.release("list")
    }

    @Test func runtimeChangeWhileIdleRequiresBothFreshInventoryReads() async throws {
        for scanFirst in [true, false] {
            let subject = try Fixture(containers: [], held: [:])
            subject.show()
            defer { subject.hide() }
            await subject.ready()
            #expect(subject.state.strip?.title == "No VMs are running")
            await subject.clock.advance(1)
            await subject.scans.hold("scan")
            await subject.transport.gates.hold("list")
            subject.metrics.setRuntime(.init(state: .running, epoch: 1, executable: "/fixture/container"))
            #expect(subject.state.budgets != nil)

            if scanFirst {
                await subject.scans.release("scan")
                await awaitDashboardValue { subject.metrics.hasCurrentHost }
            } else {
                await subject.transport.gates.release("list")
                await awaitDashboardValue { subject.metrics.hasCurrentBuilders }
            }
            #expect(subject.state.budgets != nil)
            await subject.scans.release("scan")
            await subject.transport.gates.release("list")
            await subject.ready()
            #expect(subject.state.strip?.title == "No VMs are running")
        }
    }

    @Test func removedOwnerIsSuppressedUntilTheNextScanSettles() async throws {
        let subject = try Fixture(containers: ["worker"], held: ["worker": 64])
        subject.show()
        defer { subject.hide() }
        await subject.ready()
        #expect(subject.state.running.first?.held?.bytes == 64)

        subject.metrics.setInventory(try Fixture.inventory([]))
        #expect(subject.state.running.isEmpty)
        #expect(subject.state.strip?.title == "No VMs are running")
        #expect(subject.state.budgets == nil)

        await subject.scan(["worker": 96])
        #expect(subject.state.running.map(\.name) == ["Other VMs"])
        #expect(subject.state.running.first?.held?.bytes == 96)
        #expect(subject.state.budgets?.memory.held?.bytes == 96)
        await subject.scan([:])
        #expect(subject.state.strip?.title == "No VMs are running")
        #expect(subject.state.running.isEmpty)
    }

    @Test func removingAnotherOwnerPreservesUnmatchedAndStillOwnedHeldValues() async throws {
        let subject = try Fixture(
            containers: ["leaving", "remaining"], held: ["leaving": 64, "remaining": 32, "other": 16])
        subject.show()
        defer { subject.hide() }
        await subject.ready()

        subject.metrics.setInventory(try Fixture.inventory(["remaining"]))
        let state = subject.state
        #expect(state.running.first { $0.target == .container("remaining") }?.held?.bytes == 32)
        #expect(state.running.first { $0.name == "Other VMs" }?.otherVMs.map(\.id) == ["other"])
        #expect(state.running.first { $0.name == "Other VMs" }?.held?.bytes == 16)
        #expect(state.budgets?.memory.held?.bytes == 48)
    }

    enum Reentry: CaseIterable {
        case stopped, sameRunningVM, alreadyIdle
    }

    @Test(arguments: Reentry.allCases)
    func firstFrameAfterReentryUsesRetainedInventory(scenario: Reentry) async throws {
        let subject = try Fixture(
            containers: scenario == .alreadyIdle ? [] : ["worker"],
            held: scenario == .alreadyIdle ? [:] : ["worker": 64])
        subject.show()
        await subject.ready()
        subject.hide()
        if scenario == .stopped {
            await subject.held.set([:])
            subject.metrics.setInventory(try Fixture.inventory([]))
        }
        await subject.clock.advance(30)
        await subject.scans.hold("scan")
        await subject.transport.gates.hold("list")
        subject.show()
        defer { subject.hide() }
        let first = subject.state
        if scenario == .sameRunningVM {
            #expect(first.running.map(\.name) == ["worker"])
            #expect(first.running.first?.held?.bytes == 64)
        } else {
            #expect(first.strip?.title == "No VMs are running")
            #expect(first.running.isEmpty)
            #expect(first.budgets == nil)
        }
        await subject.scans.release("scan")
        await subject.transport.gates.release("list")
    }

    @Test func newBuilderOnEntryReplacesRetainedIdleState() async throws {
        let subject = try Fixture(containers: [], held: [:])
        subject.show()
        await subject.ready()
        subject.hide()
        await subject.transport.setBuilderPresent()
        await subject.transport.gates.hold("list")
        subject.show()
        defer { subject.hide() }
        #expect(subject.state.strip?.title == "No VMs are running")
        await subject.transport.gates.waitUntilEntered("list", count: 2)
        await subject.transport.gates.release("list")
        await awaitDashboardValue { subject.state.running.contains { $0.target == .appleBuilder } }
        #expect(subject.state.budgets != nil)
    }

    @Test func foreignReentryStartsWithVerifiedHeldValues() async throws {
        let subject = try Fixture(containers: ["worker"], held: ["worker": 64])
        let foreign = RuntimeState.foreignBridge(.init(socketPath: "/fixture/dashboard.sock"))
        subject.metrics.setRuntime(.init(state: foreign, executable: "/fixture/container"))
        subject.show()
        await awaitDashboardValue { subject.metrics.hasCurrentHost }
        subject.hide()
        await subject.clock.advance(1)
        await subject.scans.hold("scan")
        await subject.transport.gates.hold("list")
        subject.show()
        defer { subject.hide() }

        let first = subject.metrics.presentation(runtime: foreign)
        #expect(first.showsHeld)
        #expect(first.running.first?.held?.bytes == 64)
        #expect(first.budgets?.memory.held?.bytes == 64)
        await subject.scans.release("scan")
        await subject.transport.gates.release("list")
    }

    @Test func helpersReentryStartsInHelpersLayoutUntilABuilderAppears() async throws {
        let helper = DashboardHelperBundle(
            name: "socktainer-dns-helper", metadata: .init(networkID: "frontend-id"), running: true, heldBytes: 64)
        let subject = try Fixture(containers: [], held: [:], helpers: [helper])
        let network = try JSONDecoder().decode(
            DockerNetworkSummary.self, from: Data(#"{"Id":"frontend-id","Name":"frontend"}"#.utf8))
        subject.metrics.setInventory(.init(containers: [], networks: [network], clusters: [], nodes: []))
        subject.show()
        await subject.ready()
        #expect(subject.state.sections.contains(.helpers))
        subject.hide()
        await subject.clock.advance(1)
        await subject.scans.hold("scan")
        await subject.transport.gates.hold("list")
        await subject.transport.setBuilderPresent()
        subject.show()
        defer { subject.hide() }

        let first = subject.state
        #expect(first.sections.contains(.helpers))
        #expect(first.running.first?.target == .network("frontend-id"))
        #expect(first.budgets == nil)
        await subject.transport.gates.release("list")
        await awaitDashboardValue { subject.state.running.contains { $0.target == .appleBuilder } }
        #expect(subject.state.budgets != nil)
        await subject.scans.release("scan")
    }

    @Test func launchNeedsTheFirstScanAndBuilderListToConfirmIdle() async throws {
        let subject = try Fixture(containers: [], held: [:])
        await subject.scans.hold("scan")
        await subject.transport.gates.hold("list")
        subject.show()
        defer { subject.hide() }
        await subject.scans.waitUntilEntered("scan")
        #expect(subject.state.budgets != nil)
        await subject.scans.release("scan")
        await awaitDashboardValue { subject.metrics.hasCurrentHost }
        #expect(subject.state.budgets != nil)
        await subject.transport.gates.release("list")
        await awaitDashboardValue { subject.state.strip?.title == "No VMs are running" }
    }
}

@MainActor
private struct Fixture {
    let clock = DashboardIntegrationClock()
    let transport = DashboardIntegrationTransport()
    let status = DashboardIntegrationStatus()
    let scans = StepGates()
    let held: HeldFixture
    let metrics: DashboardMetricsModel

    init(containers: [String], held bytes: [String: UInt64], helpers: [DashboardHelperBundle] = []) throws {
        held = HeldFixture(bytes)
        let held = held
        let scans = scans
        let clock = clock
        metrics = DashboardMetricsModel(
            socketPath: "/fixture/dashboard.sock", transport: transport,
            sources: .init(
                now: { clock.now }, sleep: { try await clock.sleep(until: $0) },
                scan: { root, _ in
                    await scans.pass("scan")
                    return .init(root: root, held: await held.values, helpers: helpers, complete: true, missing: [])
                }, capacity: { _ in nil }))
        metrics.setRuntime(.init(state: .running, executable: "/fixture/container"))
        metrics.setInventory(try Self.inventory(containers))
    }

    var state: ResourceDashboardState { metrics.presentation(runtime: .running) }

    func show() {
        let status = status
        let clock = clock
        metrics.setVisible(true, probe: { await status.probe(at: clock.now) }, latestStatus: { await status.latest })
    }

    func hide() { metrics.setVisible(false, probe: {}, latestStatus: { nil }) }

    func ready() async {
        await awaitDashboardValue { metrics.hasCurrentHost && metrics.hasCurrentBuilders }
    }

    func scan(_ bytes: [String: UInt64]) async {
        let next = await scans.count("scan") + 1
        await clock.waitForSleeper(at: clock.now + .seconds(5))
        await held.set(bytes)
        await clock.advance(5)
        await scans.waitUntilEntered("scan", count: next)
        await awaitDashboardValue { metrics.host?.held.mapValues(\.bytes) == bytes.mapValues(Optional.some) }
    }

    static func inventory(_ names: [String]) throws -> DashboardMetricsInventory {
        let rows = names.map { #"{"Id":"\#($0)","Names":["/\#($0)"],"State":"running"}"# }
        let containers = try JSONDecoder().decode(
            [DockerContainerSummary].self,
            from: Data(
                ("["
                    + rows.joined(separator: ",") + "]").utf8))
        return .init(containers: containers, networks: [], clusters: [], nodes: [])
    }
}

private actor HeldFixture {
    private(set) var values: [String: DashboardHeldVM]

    init(_ bytes: [String: UInt64]) {
        values = bytes.mapValues { .init(bytes: $0) }
    }

    func set(_ bytes: [String: UInt64]) {
        values = bytes.mapValues { .init(bytes: $0) }
    }
}
