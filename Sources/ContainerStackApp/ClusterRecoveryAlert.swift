import AppKit

@MainActor
enum ClusterRecoveryAlert {
    static func choose(_ names: [String]) async -> Set<String> {
        guard !names.isEmpty, let window = NSApp.keyWindow ?? NSApp.mainWindow else { return [] }
        let alert = NSAlert()
        alert.messageText = "Start Kubernetes clusters again?"
        alert.informativeText = "The runtime restarted. Choose which previously running clusters to start."
        let choices = names.map { NSButton(checkboxWithTitle: $0, target: nil, action: nil) }
        let list = NSStackView(views: choices)
        list.orientation = .vertical
        list.alignment = .leading
        list.spacing = 6
        let size = list.fittingSize
        list.frame.size = size
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 320, height: min(220, size.height + 8)))
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = size.width > 310
        scroll.documentView = list
        alert.accessoryView = scroll
        alert.addButton(withTitle: "Keep Stopped").keyEquivalent = "\r"
        alert.addButton(withTitle: "Start Selected").keyEquivalent = ""
        let response = await alert.beginSheetModal(for: window)
        guard response == .alertSecondButtonReturn else { return [] }
        return Set(choices.filter { $0.state == .on }.map(\.title))
    }
}
