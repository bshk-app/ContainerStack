import AppKit
import SwiftUI
import Testing

@testable import ContainerStackApp

@MainActor
func nextOffscreenRenderTurn() async {
    await withCheckedContinuation { continuation in
        DispatchQueue.main.async { continuation.resume() }
    }
}

@MainActor
func renderOffscreen(
    _ view: some View, scheme: ColorScheme, size: CGSize? = nil
) async throws -> NSBitmapImageRep {
    await nextOffscreenRenderTurn()
    _ = NSApplication.shared
    let theme = AppTheme.resolve(scheme)
    let host = NSHostingView(
        rootView:
            view
            .environment(\.colorScheme, scheme)
            .environment(\.appTheme, theme)
            .background(theme.windowBackground))
    host.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
    host.setFrameSize(size ?? host.fittingSize)
    host.layoutSubtreeIfNeeded()
    let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
    host.cacheDisplay(in: host.bounds, to: bitmap)
    return bitmap
}
