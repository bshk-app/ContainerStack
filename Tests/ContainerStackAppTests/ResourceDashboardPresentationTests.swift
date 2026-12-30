import AppKit
import SwiftUI
import Testing

@testable import ContainerStackApp

@MainActor @Suite(.serialized)
struct ResourceDashboardPresentationTests {
    @Test func busyAndIdleSectionOrder() {
        #expect(ResourceDashboardFixture.busy.state.sections == [.budgets, .running, .disk])
        #expect(ResourceDashboardBudgetBand.Pane.allCases.map(\.rawValue) == ["CPU", "Memory", "Disk"])
        #expect(ResourceDashboardFixture.idle.state.sections == [.status, .disk, .stopped])
        #expect(ResourceDashboardFixture.helpers.state.sections == [.status, .helpers, .disk, .stopped])
        #expect(ResourceDashboardFixture.busy.state.disk.breakdownTitle == "Not in use")
        #expect(ResourceDashboardFixture.idle.state.disk.breakdownTitle == "By kind")
        #expect(ResourceDashboardFixture.idle.state.strip?.title == "No VMs are running")
        #expect(ResourceDashboardFixture.other.state.sections.contains(.running))
    }

    @Test func runningMeasurementsAndWidths() throws {
        let wide = ResourceDashboardColumns.running(held: true, width: 800)
        #expect(wide == [.name, .cpu, .held, .memory, .network, .io])
        let narrow = ResourceDashboardColumns.running(held: true, width: 799)
        #expect(narrow == [.name, .cpu, .held, .memory, .network])
        #expect(ResourceDashboardColumns.running(held: false, width: 799) == [.name, .cpu, .memory, .network])
        let busy = try api(.busy)
        #expect(busy.help(columns: narrow).contains("Disk I/O 85 kB/s"))
        #expect(!busy.help(columns: wide).contains("Disk I/O"))
        let first = try api(.first)
        #expect(first.cpuText == "Measuring")
        let second = try api(.second)
        #expect(second.memoryText == "604 MB / 1 GB")
        #expect(second.transferText(.network).isEmpty)
        #expect(second.transferText(.io).isEmpty)
        let cluster = try #require(ResourceDashboardFixture.busy.state.running.first { $0.name == "dev" })
        #expect(cluster.transferText(.network) == "Not measured")
        let networkLabel = cluster.transferText(.network) as NSString
        let labelWidth = networkLabel.size(withAttributes: [.font: NSFont.systemFont(ofSize: 13)]).width
        let networkWidth = try #require(ResourceDashboardColumns.network.width)
        #expect(networkWidth - 2 * ResourceDashboardColumns.cellInset >= ceil(labelWidth))
        let web = try #require(
            ResourceDashboardFixture.busy.state.running.flatMap(\.children).first { $0.name == "web" })
        #expect(web.transferText(.io) == "0")
        #expect(web.help(columns: narrow).contains("Disk I/O 0"))
        let failed = try api(.failed)
        #expect(failed.cpuText == "No data")
        #expect(failed.memoryText == "— / 1 GB")
        #expect(failed.heldText == busy.heldText)
        let parent = try #require(ResourceDashboardFixture.failed.state.running.first { $0.name == "shop" })
        #expect(parent.cpuText.hasPrefix("≥ "))
        #expect(ResourceDashboardFixture.failed.state.budgets?.cpu.missing == ["api"])
        #expect(ResourceDashboardFixture.failed.state.budgets?.cpu.points.last?.cores == nil)
        let unreadable = try #require(
            ResourceDashboardFixture.unreadableHeld.state.running
                .flatMap(\.children).first { $0.name == "postgres" })
        #expect(unreadable.heldText == "—")
        #expect(ResourceDashboardFixture.unreadableHeld.state.budgets?.memory.missing == ["postgres"])
        #expect(
            ResourceDashboardFixture.unknownRoot.state.budgets?.memory.heldUnavailable
                == "Memory held on this Mac is not available")
    }

    @Test func builderAndSharedVMDetailsFitAtBothWidths() throws {
        for width: CGFloat in [842, 744] {
            let columns = ResourceDashboardColumns.running(held: true, width: width)
            let nameWidth = width - columns.compactMap(\.width).reduce(0, +)
            for name in ["buildx builder", "mcp-catalog"] {
                let row = try #require(ResourceDashboardFixture.first.state.running.first { $0.name == name })
                let subtitle = try #require(row.subtitle)
                let nameSize = (row.name as NSString).size(
                    withAttributes: [.font: NSFont.systemFont(ofSize: 13, weight: .semibold)]).width
                let subtitleSize = (subtitle as NSString).size(
                    withAttributes: [.font: NSFont.systemFont(ofSize: 12)]).width
                let reserved = 2 * ResourceDashboardColumns.cellInset + 20 + 14 + 2 * 7
                #expect(nameWidth >= ceil(nameSize + subtitleSize) + reserved)
            }
        }
    }

    @Test func helperAndRuntimeCopy() throws {
        let helpers = ResourceDashboardFixture.helpers.state
        #expect(helpers.strip?.title == "No containers are running. 3 DNS helper VMs still hold 794 MB on this Mac.")
        #expect(helpers.runningSummary == "3 VMs, all DNS helpers")
        #expect(ResourceDashboardColumns.helpers == [.name, .stop, .held])
        #expect(ResourceDashboardColumns.stopped == [.name, .contents, .disk])
        #expect(
            helpers.running.flatMap(\.children).first?.instruction == "docker compose down also removes its containers")
        #expect(helpers.running.last?.instruction == "Remove the network")
        let unavailable = try #require(ResourceDashboardFixture.unavailableHelper.state.running.last)
        #expect(unavailable.stop == .unavailable(networkID: String(repeating: "84be64d5", count: 8)))
        #expect(unavailable.heldText == "—")
        #expect(helpers.stopped.first?.contents == "7 containers, DNS helper runs")
        #expect(ResourceDashboardFixture.offlineWithoutRoot.state.strip?.detail?.contains("VMs still run") == false)
        #expect(ResourceDashboardFixture.busy.state.helperNote?.contains("also removes its containers") == true)
        for fixture in ResourceDashboardFixture.allCases {
            guard let runtime = fixture.runtime else { continue }
            let strip = try #require(fixture.state.strip)
            #expect(strip.title == runtime.title)
            if let detail = runtime.detail { #expect(strip.detail?.hasPrefix(detail) == true) }
        }
        #expect(ResourceDashboardFixture.offline.state.strip?.detail?.contains("2 VMs still run and hold") == true)
        #expect(ResourceDashboardFixture.offline.state.disk.measured?.contains("14:32") == true)
        #expect(ResourceDashboardFixture.starting.state.disk.total == nil)
    }

    @Test func searchKeepsOwnersAndUsesTypedTargets() throws {
        let state = ResourceDashboardFixture.busy.state
        let rows = state.filtered(state.running, search: "postgres")
        #expect(rows.map(\.name) == ["shop"])
        #expect(rows.first?.children.map(\.name) == ["postgres"])
        #expect(rows.first?.target == .stack("shop"))
        #expect(rows.first?.children.first?.target == .container("postgres"))
    }

    @Test func renderEveryFixture() throws {
        _ = NSApplication.shared
        for fixture in ResourceDashboardFixture.allCases {
            for scheme in [ColorScheme.dark, .light] {
                try capture(fixture, scheme: scheme, minimum: false)
                try capture(fixture, scheme: scheme, minimum: true)
            }
        }
    }

    private func api(_ fixture: ResourceDashboardFixture) throws -> ResourceDashboardRow {
        try #require(fixture.state.running.flatMap(\.children).first { $0.name == "api" })
    }

    private func capture(_ fixture: ResourceDashboardFixture, scheme: ColorScheme, minimum: Bool) throws {
        let width: CGFloat = minimum ? 1040 : 1100
        let height: CGFloat = minimum ? 680 : 800
        let sidebar: CGFloat = minimum ? 248 : 210
        let theme = AppTheme.resolve(scheme)
        let content = VStack(spacing: 0) {
            Color.clear.frame(height: 52)
            Hairline()
            HStack(spacing: 0) {
                Color.clear.frame(width: sidebar - 1)
                Hairline(axis: .vertical)
                ResourceDashboardView(state: fixture.state, search: "", activate: { _ in }, reclaimSpace: {})
            }
        }
        .environment(\.colorScheme, scheme)
        .environment(\.appTheme, theme)
        .background(theme.windowBackground)
        let host = NSHostingView(rootView: content)
        host.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
        host.frame = NSRect(x: 0, y: 0, width: width, height: height)
        host.layoutSubtreeIfNeeded()
        let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        let png = try #require(bitmap.representation(using: .png, properties: [:]))
        #expect(bitmap.pixelsWide >= Int(width))
        #expect(bitmap.pixelsHigh >= Int(height))
        #expect(png.count > 5_000)
        if let directory = ProcessInfo.processInfo.environment["RESOURCE_DASHBOARD_RENDER_DIR"] {
            let folder = URL(filePath: directory, directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let appearance = scheme == .dark ? "dark" : "light"
            let size = minimum ? "minimum" : "normal"
            try png.write(to: folder.appending(path: "\(fixture.rawValue)-\(appearance)-\(size).png"))
        }
    }
}
