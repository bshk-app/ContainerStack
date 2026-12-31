import ContainerStackCore
import Foundation
import SwiftUI
import Testing

@testable import ContainerStackApp

@MainActor @Suite(.timeLimit(.minutes(1)))
struct DashboardCoverageProjectionTests {
    @Test func mixedHelperCountRendersInBothAppearancesAndWidths() throws {
        let metrics = DashboardMetricsModel(socketPath: "/fixture/dashboard.sock")
        let worker = try JSONDecoder().decode(
            DockerContainerSummary.self,
            from: Data(#"{"Id":"docker-id-1","Names":["/worker"],"State":"running"}"#.utf8))
        let network = try JSONDecoder().decode(
            DockerNetworkSummary.self, from: Data(#"{"Id":"frontend-id","Name":"frontend"}"#.utf8))
        let mib = UInt64(1024 * 1024)
        let helper = DashboardHelperBundle(
            name: "socktainer-dns-helper", metadata: .init(networkID: network.id), running: true, heldBytes: 256 * mib)
        metrics.setInventory(.init(containers: [worker], networks: [network], clusters: [], nodes: []))
        metrics.setBuilders([])
        metrics.setHost(
            .init(
                root: URL(filePath: "/fixture/runtime"), held: ["worker": .init(bytes: 277 * mib)],
                helpers: [helper], complete: true, missing: []))
        let state = metrics.presentation(runtime: .running)
        #expect(state.runningSummary == "2 VMs, 1 of them a DNS helper")
        let view = ResourceDashboardView(state: state, search: "", activate: { _ in })
        for width in [792, 1192] {
            for scheme in [ColorScheme.light, .dark] {
                try captureDashboardReviewRender(view, named: "mixed-helper-count", width: width, scheme: scheme)
            }
        }
    }

    enum HeldEvidence: CaseIterable {
        case beforeScan, returned, unreadable
    }

    @Test(arguments: HeldEvidence.allCases)
    func heldHelpRequiresAnUnreadableVMInTheAcceptedScan(evidence: HeldEvidence) throws {
        let metrics = DashboardMetricsModel(socketPath: "/fixture/dashboard.sock")
        let worker = try JSONDecoder().decode(
            DockerContainerSummary.self,
            from: Data(#"{"Id":"docker-id-1","Names":["/worker"],"State":"running"}"#.utf8))
        let inventory = DashboardMetricsInventory(containers: [worker])
        metrics.setInventory(inventory)
        let root = URL(filePath: "/fixture/runtime")
        switch evidence {
        case .beforeScan: break
        case .returned:
            metrics.setHost(
                .init(root: root, held: ["worker": .init(bytes: 64)], helpers: [], complete: true, missing: []))
            metrics.setInventory(.init(containers: []))
            metrics.setInventory(inventory)
        case .unreadable:
            metrics.setHost(
                .init(root: root, held: ["worker": .init(bytes: nil)], helpers: [], complete: true, missing: ["worker"])
            )
        }

        let row = try #require(metrics.presentation(runtime: .running).running.first)
        #expect(row.held == nil)
        #expect(row.heldUnreadable == (evidence == .unreadable))
        let help = row.help(columns: [.name, .held])
        #expect(help.contains("The process of this VM could not be read") == (evidence == .unreadable))
    }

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
