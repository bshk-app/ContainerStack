import AppKit
import ContainerStackCore
import SwiftUI
import Testing

@testable import ContainerStackApp

@MainActor
struct DashboardTextFitTests {
    @Test(arguments: [
        ResourceDashboardStrip(
            runtime: .detached(
                appRoot: "/Users/worker/Library/Application Support/ContainerStack/example-runtime/data")),
        ResourceDashboardStrip(
            runtime: .offline(
                String(repeating: "Docker socket could not reconnect to the Apple Container server. ", count: 4)),
            survivingVMs: "2 VMs still run and hold 1.7 GB on this Mac. Their CPU use is not known."),
    ])
    func runtimeDetailUsesMultipleLinesAtDesignSize(strip: ResourceDashboardStrip) throws {
        func height(_ strip: ResourceDashboardStrip) throws -> CGFloat {
            let state = ResourceDashboardState(layout: .offline, strip: strip, disk: .init())
            return try measure(DashboardStatusArea(state: state, startRuntime: {}, revealLog: {}), width: 744)
        }
        let short = ResourceDashboardStrip(title: strip.title, detail: "Short reason.", icon: strip.icon)
        #expect(try height(strip) > height(short) + 10)
    }

    @Test func inventoryWarningWrapsAtMinimumWidth() throws {
        let short = try measure(DashboardWarning(text: "Inventory unavailable."), width: 744)
        let long = try measure(
            DashboardWarning(
                text: String(
                    repeating:
                        "Could not read all Kubernetes cluster records from the current runtime. ", count: 8)),
            width: 744)
        #expect(long > short + 10)
    }

    @Test(arguments: [792, 1192])
    func incompleteDiskCoverageUsesSeparateWrappingStatements(width: Int) throws {
        let model = DashboardMetricsModel(socketPath: "/fixture/dashboard.sock")
        let nodes = try JSONDecoder().decode(
            [DockerContainerSummary].self,
            from: Data(#"[{"Id":"node","Names":["/demo"],"Labels":{"com.apple.container.plugin":"cluster"}}]"#.utf8))
        let references = DashboardReferenceInventory(
            containers: [], clusterNodes: nodes, appleBuilders: [], helpers: nil)
        let usage = try JSONDecoder().decode(DashboardDiskUsage.self, from: Data(#"{"LayersSize":0}"#.utf8))
        let accounting = DashboardDiskAccounting(snapshot: usage, containers: [], references: references)
        let state = model.diskPresentation(accounting, unusedImages: nil, runtime: .running, layout: .idle)
        let lines = state.coverage.split(separator: "\n")
        #expect(lines.count == 3)
        #expect(lines.contains { $0.contains("Cluster disks are not counted") })
        let pane = (CGFloat(width) - 48) / 3.12 - 32
        let single = try measure(DashboardBudgetLabel(text: "Disk coverage unknown"), width: pane)
        #expect(try measure(DashboardBudgetLabel(text: state.coverage), width: pane) >= single * 3)
    }

    @Test func uncountedCopyNamesOneVMAndCountsSeveral() {
        let name = "long-0123456789-container-name"
        #expect(DashboardUncountedVMs(names: [name]).detail == "\(name) is not counted")
        #expect(DashboardUncountedVMs(names: [name, "another"]).detail == "2 VMs are not counted")
    }

    @Test func runningStackUsesTheShortSubtitleOnlyWhenAllContainersRun() {
        #expect(DashboardCopy.runningStack(containers: 3, running: 3) == "Stack · 3 containers")
        #expect(DashboardCopy.runningStack(containers: 3, running: 1) == "Stack · 1 of 3 containers running")
        #expect(DashboardCopy.runningStack(containers: 1, running: 1) == "Stack · 1 container")
    }

    private func measure(_ view: some View, width: CGFloat) throws -> CGFloat {
        try renderOffscreen(view.font(.system(size: 13)).frame(width: width), scheme: .light).size.height
    }
}
