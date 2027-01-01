import AppKit
import SwiftUI
import Testing

@testable import ContainerStackApp

@MainActor
struct DashboardRenderRegressionTests {
    @Test(arguments: [358, 407])
    func notesStayOnOneLineAndTheLargestDiskFillKeepsAtLeast24Points(width: Int) async throws {
        let single = DashboardDiskItems(
            items: [.init(name: "Volumes", bytes: 42, note: "Unused unknown", target: nil)],
            nameWidth: 62, activate: { _ in })
        let long = DashboardDiskItems(
            items: [.init(name: "Volumes", bytes: 42, note: "≥ 123.4 MB unused · Incomplete", target: nil)],
            nameWidth: 62, activate: { _ in })
        let shortImage = try await renderOffscreen(single.frame(width: CGFloat(width)), scheme: .light)
        let longImage = try await renderOffscreen(long.frame(width: CGFloat(width)), scheme: .light)
        #expect(longImage.size.height == shortImage.size.height)
        let noteImage = try await renderOffscreen(long.frame(width: CGFloat(width), height: 30), scheme: .light)
        let note = "≥ 123.4 MB unused · Incomplete"
        let expected = (note as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 12)]).width
        #expect(try abs(trailingDashboardInkWidth(noteImage, columns: ceil(expected)) - expected) < 3)
        #expect(dashboardBlueWidth(longImage) >= 24)
    }

    @Test func diskMeterStaysAtLeastTwentyFourPointsWhenTheRowIsConstrained() async throws {
        let item = ResourceDashboardDisk.Item(
            name: "Volumes", bytes: 42, note: "≥ 123.4 MB unused · Incomplete", target: nil)
        let width = DashboardDiskItems.noteWidth(for: [item]) + 62 + 48 + 30 + 12
        let view = DashboardDiskItems(items: [item], nameWidth: 62, activate: { _ in })
        let image = try await renderOffscreen(view.frame(width: width), scheme: .light)
        #expect(dashboardBlueWidth(image) >= 24)
    }

    private func dashboardBlueWidth(_ bitmap: NSBitmapImageRep) -> CGFloat {
        let scale = CGFloat(bitmap.pixelsWide) / bitmap.size.width
        let bluePixels =
            (0..<bitmap.pixelsHigh).map { pixelY in
                (0..<bitmap.pixelsWide).count { pixelX in
                    guard let color = bitmap.colorAt(x: pixelX, y: pixelY)?.usingColorSpace(.deviceRGB) else {
                        return false
                    }
                    return color.blueComponent - color.redComponent > 0.25
                }
            }.max() ?? 0
        return CGFloat(bluePixels) / scale
    }

    @Test func idleCPUDoesNotFillTheOnlyRowAndLargestBusyRowSetsTheScale() {
        func fraction(_ value: Double, rows: [ResourceDashboardRow]) -> Double {
            let state = ResourceDashboardState(
                layout: .idle(.idle(hostCores: 10, hostMemory: 32 << 30)), running: rows, disk: .init())
            return ResourceDashboardTable.cpuFraction(value, largest: state.runningCPUScale)
        }
        func row(_ value: Double) -> ResourceDashboardRow {
            .init(id: "\(value)", name: "\(value)", cpu: value)
        }
        #expect(abs(fraction(0.004, rows: [row(0.004)]) - 0.04) < 0.0001)
        #expect(fraction(0.05, rows: [row(0.05)]) == 0.5)
        var busy = row(2.18)
        busy.children = [row(6.7)]
        #expect(fraction(2.18, rows: [busy, row(0.03)]) == 1)
        #expect(fraction(0.03, rows: [busy, row(0.03)]) == 0.03 / 2.18)
    }

    @Test(arguments: [false, true])
    func visibleMemoryHeaderStaysShortAtMinimumWidth(showsCache: Bool) throws {
        let title = ResourceDashboardTable.memoryColumnTitle(showsCache: showsCache)
        let available = try #require(ResourceDashboardColumns.memory.width) - 2 * ResourceDashboardColumns.cellInset
        let textWidth = ("\(title) ↓" as NSString)
            .size(withAttributes: [.font: NSFont.systemFont(ofSize: 11.5, weight: .medium)]).width
        #expect(title == "Memory used / VM size")
        #expect(textWidth <= available)
    }

    @Test func diskNamesGrowToFitAndAreCappedAtHalfThePane() {
        let short = ResourceDashboardDisk.Item(name: "worker", bytes: 42, note: nil, target: nil)
        let long = ResourceDashboardDisk.Item(
            name: "buildx_buildkit_containerstack_state", bytes: 42, note: nil, target: nil)
        let width = DashboardDiskItems.resourceNameWidth(for: [short], paneWidth: 350)
        #expect(
            width == ceil(("worker" as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 12)]).width))
        #expect(DashboardDiskItems.resourceNameWidth(for: [short, long], paneWidth: 350) == 175)
    }

    @Test func clearingSearchFromNoMatchesDiscardsSearchDisclosure() {
        let disclosure = DashboardDisclosure()
        let row = ResourceDashboardRow(id: "parent", name: "parent")
        let columns = ResourceDashboardColumns.running(held: true, width: 744)
        func table(_ rows: [ResourceDashboardRow], searching: Bool) -> some View {
            ResourceDashboardTable(
                rows: rows, columns: columns, searchActive: searching, activate: { _ in },
                disclosure: disclosure
            )
            .frame(width: 744, height: 100)
        }
        let host = NSHostingView(rootView: table([row], searching: true))
        host.frame = NSRect(x: 0, y: 0, width: 744, height: 100)
        func draw() {
            host.layoutSubtreeIfNeeded()
            if let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
                host.cacheDisplay(in: host.bounds, to: bitmap)
            }
        }
        draw()
        disclosure.set(false, for: row.id, searching: true)
        host.rootView = table([], searching: true)
        draw()
        #expect(!disclosure.expanded("parent", default: true, searching: true))
        host.rootView = table([], searching: false)
        draw()
        host.rootView = table([row], searching: true)
        draw()
        #expect(disclosure.expanded("parent", default: true, searching: true))
    }

    @Test func emptyStoppedSectionHasNoColumnHeaders() {
        var state = ResourceDashboardState(
            layout: .idle(.idle(hostCores: 10, hostMemory: 32 << 30)), disk: .init())
        #expect(state.stoppedRowsForTable(search: "") == nil)
        #expect(!state.sections.contains(.stopped))

        state.stopped = [.init(id: "worker", name: "worker")]
        #expect(state.sections.contains(.stopped))
        #expect(state.stoppedRowsForTable(search: "")?.map(\.id) == ["worker"])
        #expect(state.stoppedRowsForTable(search: "missing")?.isEmpty == true)
    }
}
