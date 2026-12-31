import AppKit
import SwiftUI

struct DashboardWindowVisibility: NSViewRepresentable {
    let report: (Bool) -> Void

    static func visible(orderedOnScreen: Bool, minimized: Bool, appHidden: Bool) -> Bool {
        orderedOnScreen && !minimized && !appHidden
    }

    func makeNSView(context: Context) -> Anchor {
        let view = Anchor()
        view.report = report
        return view
    }

    func updateNSView(_ view: Anchor, context: Context) { view.report = report }

    final class Anchor: NSView {
        var report: ((Bool) -> Void)?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            let notifications = NotificationCenter.default
            notifications.removeObserver(self)
            if let window {
                for event in [
                    NSWindow.didMiniaturizeNotification, NSWindow.didDeminiaturizeNotification,
                    NSWindow.didChangeOcclusionStateNotification, NSWindow.didBecomeKeyNotification,
                ] {
                    notifications.addObserver(self, selector: #selector(update), name: event, object: window)
                }
                notifications.addObserver(
                    self, selector: #selector(close), name: NSWindow.willCloseNotification, object: window)
                for event in [NSApplication.didHideNotification, NSApplication.didUnhideNotification] {
                    notifications.addObserver(self, selector: #selector(update), name: event, object: nil)
                }
            }
            DispatchQueue.main.async { [weak self] in self?.update() }
        }

        @objc private func close() { report?(false) }

        @objc private func update() {
            guard let window else {
                report?(false)
                return
            }
            report?(
                DashboardWindowVisibility.visible(
                    orderedOnScreen: window.isVisible, minimized: window.isMiniaturized,
                    appHidden: NSApplication.shared.isHidden))
        }
    }
}
