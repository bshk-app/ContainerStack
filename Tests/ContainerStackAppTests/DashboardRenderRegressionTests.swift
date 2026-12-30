import AppKit
import SwiftUI
import Testing

@testable import ContainerStackApp

@MainActor
struct DashboardRenderRegressionTests {
    @Test(arguments: [358, 407])
    func diskNotesStayOnOneLineAtBothWidths(width: Int) throws {
        func height(note: String) throws -> CGFloat {
            let item = ResourceDashboardDisk.Item(name: "Volumes", bytes: 42, note: note, target: nil)
            let view = DashboardDiskItems(items: [item], nameWidth: 62, activate: { _ in })
            return try renderOffscreen(view.frame(width: CGFloat(width)), scheme: .light).size.height
        }

        #expect(try height(note: "Unused unknown · Incomplete") == height(note: "Unused"))
    }

    @Test(arguments: ["Unused unknown", "Stopped unknown", "≥ 123.4 MB unused · Incomplete"])
    func idleDiskNoteColumnFitsFullText(note: String) {
        let item = ResourceDashboardDisk.Item(name: "Volumes", bytes: 42, note: note, target: nil)
        let textWidth = (note as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 12)]).width
        #expect(DashboardDiskItems.noteWidth(for: [item]) >= textWidth)
    }

    @Test func idleCPUDoesNotFillTheOnlyRowAndLargestBusyRowSetsTheScale() {
        #expect(abs(ResourceDashboardTable.cpuFraction(0.004, largest: 0.004) - 0.04) < 0.0001)
        #expect(ResourceDashboardTable.cpuFraction(0.05, largest: 0.05) == 0.5)
        #expect(ResourceDashboardTable.cpuFraction(2.18, largest: 2.18) == 1)
        #expect(ResourceDashboardTable.cpuFraction(0.03, largest: 2.18) == 0.03 / 2.18)
    }

    @Test(arguments: [false, true])
    func visibleMemoryHeaderStaysShortAtMinimumWidth(showsCache: Bool) throws {
        let title = ResourceDashboardTable.memoryColumnTitle(showsCache: showsCache)
        let available = try #require(ResourceDashboardColumns.memory.width) - 2 * ResourceDashboardColumns.cellInset
        let textWidth = (title as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 11.5)]).width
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
            layout: .idle, disk: .init())
        #expect(state.stoppedRowsForTable(search: "") == nil)
        #expect(!state.sections.contains(.stopped))

        state.stopped = [.init(id: "worker", name: "worker")]
        #expect(state.stoppedRowsForTable(search: "")?.map(\.id) == ["worker"])
        #expect(state.stoppedRowsForTable(search: "missing")?.isEmpty == true)
    }
}
