import AppKit
import SwiftUI
import Testing

@testable import ContainerStackApp

@MainActor
struct DashboardRenderRegressionTests {
    @Test(arguments: [234, 358])
    func diskNotesUseMoreThanOneLineWhenNeeded(width: Int) throws {
        func height(note: String) throws -> CGFloat {
            let item = ResourceDashboardDisk.Item(name: "Volumes", bytes: 42, note: note, target: nil)
            let view = DashboardDiskItems(items: [item], nameWidth: 62, activate: { _ in })
            return try renderOffscreen(view.frame(width: CGFloat(width)), scheme: .light).size.height
        }

        #expect(try height(note: "Unused unknown · Incomplete") > height(note: "Unused"))
    }

    @Test func emptyStoppedSectionHasNoColumnHeaders() {
        var state = ResourceDashboardState(
            layout: .idle, stoppedSummary: "No stopped containers or clusters", disk: .init())
        #expect(state.stoppedRowsForTable(search: "") == nil)
        #expect(state.stoppedSummary == "No stopped containers or clusters")

        state.stopped = [.init(id: "worker", name: "worker")]
        #expect(state.stoppedRowsForTable(search: "")?.map(\.id) == ["worker"])
        #expect(state.stoppedRowsForTable(search: "missing") == nil)
    }
}
