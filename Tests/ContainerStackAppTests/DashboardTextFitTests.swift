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
        try capture(
            .init(layout: .offline, strip: strip, disk: .init()),
            named: strip.title == "Runtime unavailable" ? "offline-strip" : "detached-strip",
            startRuntime: {}, revealLog: {})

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
        try capture(
            .init(
                layout: .idle, disk: .init(),
                inventoryError: String(
                    repeating:
                        "Could not read all Kubernetes cluster records from the current runtime. ", count: 8)),
            named: "inventory-warning")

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
        let budgets = ResourceDashboardBudgets(cpu: .init(hostCores: 8, used: 0.1), memory: .init(host: 8))
        let busy = model.diskPresentation(accounting, unusedImages: nil, runtime: .running, layout: .busy(budgets))
        try capture(.init(layout: .busy(budgets), disk: busy), named: "disk-coverage", width: width)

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

    @Test(arguments: [
        ["long-0123456789-container-name"],
        ["long-0123456789-container-name", "another-missing-vm"],
    ])
    func cpuNamesAppearOnlyBesideAValueAndKeepTheirFullHelp(names: [String]) throws {
        var cpu = ResourceDashboardBudgets.CPU(hostCores: 8, used: nil, missing: names)
        #expect(cpu.uncountedVMs.isEmpty)
        cpu.used = 0.8
        #expect(cpu.uncountedVMs == names)
        let line = DashboardUncountedVMs(names: cpu.uncountedVMs)
        for name in names { #expect(line.fullLabel.contains(name)) }
        let image = try renderOffscreen(line.frame(width: 206, height: 28), scheme: .light)
        if names.count == 1 {
            let suffix = "is not counted"
            let expected = (suffix as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 12)]).width
            let onlySuffix = try renderOffscreen(DashboardUncountedVMs(names: [""]).padding(3), scheme: .light)
            let measured = try trailingDashboardInkWidth(onlySuffix, columns: onlySuffix.size.width)
            #expect(abs(expected - measured) <= 3)
            let paddedLine = try renderOffscreen(line.frame(width: 206, height: 28).padding(5), scheme: .light)
            #expect(try dashboardDrawsReference(onlySuffix, in: paddedLine))
        } else {
            #expect(try dashboardDrawsText("2 VMs are not counted", in: image))
        }
        let budgets = ResourceDashboardBudgets(cpu: cpu, memory: .init(host: 8))
        try capture(.init(layout: .busy(budgets), disk: .init()), named: "cpu-uncounted-\(names.count)")
    }

    @Test(arguments: [1, 3])
    func stackRowKeepsItsFullNameAndSubtitleAsHelp(running: Int) throws {
        let expected = running == 3 ? "Stack · 3 containers" : "Stack · 1 of 3 containers running"
        let subtitle = DashboardCopy.runningStack(containers: 3, running: running)
        #expect(subtitle == expected)
        let row = ResourceDashboardRow(
            id: "stack", name: "abcdefghijkl", subtitle: subtitle, icon: .layers, target: .stack("demo"))
        let columns = ResourceDashboardColumns.running(held: true, width: 744)
        let help = row.help(columns: columns)
        #expect(help.contains("abcdefghijkl"))
        #expect(help.contains(expected))
        for width: CGFloat in running == 3 ? [744] : [744, 1144] {
            let columns = ResourceDashboardColumns.running(held: true, width: width)
            let table = ResourceDashboardTable(rows: [row], columns: columns, searchActive: false, activate: { _ in })
            let image = try renderOffscreen(table.frame(width: width), scheme: .light)
            let complete = try dashboardDrawsText(expected, in: image)
            #expect(complete == (running == 3 || width == 1144))
            if running == 1, width == 744 {
                #expect(try dashboardDrawsText("Stack · 1 of 3", in: image))
                var middleCut = row
                middleCut.subtitleIsImage = true
                let other = ResourceDashboardTable(
                    rows: [middleCut], columns: columns, searchActive: false, activate: { _ in })
                #expect(
                    try image.tiffRepresentation
                        != renderOffscreen(other.frame(width: width), scheme: .light)
                        .tiffRepresentation)
            }
        }
        let budgets = ResourceDashboardBudgets(cpu: .init(hostCores: 8, used: 0.1), memory: .init(host: 8))
        try capture(.init(layout: .busy(budgets), running: [row], disk: .init()), named: "stack-\(running)-of-3")
    }

    @Test func legacyMemoryLabelWrapsBesideAFixedWidthValue() throws {
        let narrow: CGFloat = 197
        let regular = try measure(DashboardValueLine(name: "VM sizes", value: "1 GB"), width: narrow)
        let legacy = try measure(
            DashboardValueLine(name: DashboardMemory.CacheBasis.withFileCache.header, value: "1 GB"), width: narrow)
        #expect(legacy > regular + 8)
    }

    private func capture(
        _ state: ResourceDashboardState, named name: String, width: Int = 792,
        startRuntime: (() -> Void)? = nil, revealLog: (() -> Void)? = nil
    ) throws {
        guard let directory = ProcessInfo.processInfo.environment["WIRED_DASHBOARD_RENDER_DIR"] else { return }
        let view = ResourceDashboardView(
            state: state, search: "", activate: { _ in }, startRuntime: startRuntime, revealLog: revealLog)
        let image = try renderOffscreen(view, scheme: .light, size: CGSize(width: width, height: 680))
        let png = try #require(image.representation(using: .png, properties: [:]))
        let folder = URL(filePath: directory, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try png.write(to: folder.appending(path: "layout-\(name)-\(width).png"))
    }

    @Test func smallPositiveFillIsAtLeastAsWideAsItsBarIsHigh() throws {
        #expect(DashboardMeter.fillWidths(fractions: [0.01, 0], width: 24, height: 8) == [8, 0])
        let nearFull = DashboardMeter.fillWidths(fractions: [0.99, 0.01, 0], width: 24, height: 8)
        #expect(nearFull == [16, 8, 0])
        #expect(DashboardMeter.fillWidths(fractions: [0, 0], width: 24, height: 8) == [0, 0])
        let image = try renderOffscreen(DashboardMeter(used: 0.01).frame(width: 24), scheme: .light)
        let scale = CGFloat(image.pixelsWide) / image.size.width
        let columns = (0..<image.pixelsWide).filter { column in
            guard let color = image.colorAt(x: column, y: image.pixelsHigh / 2)?.usingColorSpace(.deviceRGB) else {
                return false
            }
            return color.blueComponent - color.redComponent > 0.25
        }
        #expect(CGFloat(columns.count) / scale >= 8)
        let disk = ResourceDashboardDisk(
            total: 100,
            kinds: [
                .init(name: "Builder", bytes: 0, target: nil),
                .init(name: "Images", bytes: 100, target: nil),
                .init(name: "Containers", bytes: 0, target: nil),
                .init(name: "Volumes", bytes: 1, target: nil),
            ], showSummary: false)
        let budgets = ResourceDashboardBudgets(cpu: .init(hostCores: 8, used: 0.1), memory: .init(host: 8))
        try capture(.init(layout: .busy(budgets), disk: disk), named: "small-disk-fill")
    }

    private func measure(_ view: some View, width: CGFloat) throws -> CGFloat {
        try renderOffscreen(view.font(.system(size: 13)).frame(width: width), scheme: .light).size.height
    }
}
