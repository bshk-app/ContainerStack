import AppKit
import ContainerStackCore
import SwiftUI
import Testing

@testable import ContainerStackApp

@MainActor
struct DashboardShellRenderTests {
    @Test(arguments: [ColorScheme.light, .dark], [834, 736])
    func actionStripWrapsTheMessageBelowItsFirstLineButtons(scheme: ColorScheme, width: Int) async throws {
        let short = OverviewActionResult(message: "alpine:3.22 exited with status 0.", output: "hello")
        let long = OverviewActionResult(
            message: String(repeating: "A long result message with several words. ", count: 12), output: "hello")
        let checking = OverviewActionResult(message: RuntimeViewModel.checkingRuntimeMessage, output: nil)
        let ordinary = OverviewActionResult(message: "Reclaimed space.", output: nil)
        let shortImage = try await renderStrip(short, name: "result", scheme: scheme, width: width)
        let longImage = try await renderStrip(long, name: "long-result", scheme: scheme, width: width)
        let checkingImage = try await renderStrip(checking, name: "checking", scheme: scheme, width: width)
        let ordinaryImage = try await renderStrip(ordinary, name: "ordinary", scheme: scheme, width: width)

        #expect(longImage.size.height >= shortImage.size.height + 24)
        #expect(checkingImage.size.height <= shortImage.size.height)
        #expect(ordinaryImage.size.height <= shortImage.size.height)
        let dismissColumns = (width - 32)..<(width - 12)
        #expect(hasContrastingInk(ordinaryImage, scheme: scheme, columns: dismissColumns))
        #expect(!hasContrastingInk(checkingImage, scheme: scheme, columns: dismissColumns))
        let outputColumns = (width - 135)..<(width - 40)
        #expect(hasContrastingInk(shortImage, scheme: scheme, columns: outputColumns))
        #expect(hasContrastingInk(longImage, scheme: scheme, columns: outputColumns, firstLine: true))
        #expect(hasContrastingInk(longImage, scheme: scheme, columns: dismissColumns, firstLine: true))
        #expect(!hasContrastingInk(ordinaryImage, scheme: scheme, columns: outputColumns))
    }

    @Test(arguments: [ColorScheme.light, .dark])
    func actionStripWrapsTheMessageBelowItsSingleDismissButton(scheme: ColorScheme) async throws {
        let width = 736
        let short = OverviewActionResult(message: "Operation failed.", output: nil)
        let lines = Array(repeating: short.message, count: 6)
        let long = OverviewActionResult(message: lines.joined(separator: "\n"), output: nil)
        let shortImage = try await renderStrip(short, name: "one-button-result", scheme: scheme, width: width)
        let longImage = try await renderStrip(long, name: "one-button-long-result", scheme: scheme, width: width)
        let line = try await renderOffscreen(Text(short.message).fontWeight(.semibold), scheme: scheme)
        let minimum = shortImage.size.height + CGFloat(lines.count - 1) * line.size.height - 5
        #expect(longImage.size.height >= minimum)
        #expect(hasContrastingInk(longImage, scheme: scheme, columns: (width - 32)..<(width - 12), firstLine: true))
    }

    @Test(arguments: [ColorScheme.light, .dark])
    func engineDetailsRenderFourRowsAndAnEmptyState(scheme: ColorScheme) async throws {
        let snapshot = try RuntimeHealthSnapshot(
            pingOK: true,
            version: JSONDecoder().decode(
                DockerVersion.self, from: Data(#"{"ApiVersion":"1.51","Version":"1.8.0"}"#.utf8)),
            info: JSONDecoder().decode(DockerInfo.self, from: Data(#"{"Architecture":"arm64"}"#.utf8)))
        let socket = "/tmp/containerstack-test/docker.sock"
        let populated = try await capture(
            RuntimeDetails(snapshot: snapshot, socketPath: socket), name: "engine", scheme: scheme, width: 522)
        let empty = try await capture(
            RuntimeDetails(snapshot: nil, socketPath: socket), name: "engine-empty", scheme: scheme, width: 522)

        #expect(populated.size.height >= empty.size.height + 48)
    }

    private func renderStrip(
        _ result: OverviewActionResult, name: String, scheme: ColorScheme, width: Int
    ) async throws -> NSBitmapImageRep {
        try await capture(
            OverviewActionStrip(result: result, showOutput: { _ in }, dismiss: {}), name: name, scheme: scheme,
            width: width)
    }

    private func capture(
        _ view: some View, name: String, scheme: ColorScheme, width: Int
    ) async throws -> NSBitmapImageRep {
        let bitmap = try await renderOffscreen(view.frame(width: CGFloat(width)), scheme: scheme)
        #expect(bitmap.size.width == CGFloat(width))
        #expect(hasContrastingInk(bitmap, scheme: scheme))
        if let directory = ProcessInfo.processInfo.environment["DASHBOARD_SHELL_RENDER_DIR"] {
            let root = URL(filePath: directory, directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            let appearance = scheme == .dark ? "dark" : "light"
            let png = try #require(bitmap.representation(using: .png, properties: [:]))
            try png.write(to: root.appending(path: "\(name)-\(appearance)-\(width).png"))
        }
        return bitmap
    }

    private func hasContrastingInk(
        _ bitmap: NSBitmapImageRep, scheme: ColorScheme, columns: Range<Int>? = nil, firstLine: Bool = false
    ) -> Bool {
        let scale = CGFloat(bitmap.pixelsWide) / bitmap.size.width
        let pixels =
            columns.map { points in
                Int(CGFloat(points.lowerBound) * scale)..<Int(CGFloat(points.upperBound) * scale)
            } ?? 0..<bitmap.pixelsWide
        let rows = firstLine ? min(bitmap.pixelsHigh, Int(28 * scale)) : bitmap.pixelsHigh
        return (0..<rows).contains { row in
            pixels.contains { column in
                guard let gray = bitmap.colorAt(x: column, y: row)?.usingColorSpace(.deviceGray) else { return false }
                return scheme == .dark ? gray.whiteComponent > 0.6 : gray.whiteComponent < 0.7
            }
        }
    }
}
