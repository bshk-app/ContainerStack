import AppKit
import ContainerStackCore
import SwiftUI
import Testing

@testable import ContainerStackApp

@MainActor
struct DashboardRenderedTextTests {
    @Test func stoppedContentsKeepsLongImageOnOneLineWithFullHelp() async throws {
        let image = "registry.example.com/analytics/postgresql-with-extensions:18"
        let short = ResourceDashboardRow(id: "database", name: "database", contents: "postgres:18")
        var long = short
        long.contents = image
        let single = try await renderOffscreen(table(short, columns: ResourceDashboardColumns.stopped), scheme: .light)
        let measured = try await renderOffscreen(table(long, columns: ResourceDashboardColumns.stopped), scheme: .light)
        #expect(measured.size.height == single.size.height)
        #expect(long.help(columns: ResourceDashboardColumns.stopped).contains(image))
        #expect(try await dashboardDrawsText("registry", in: measured, fontSize: 13))
        #expect(try await dashboardDrawsText("extensions:18", in: measured, fontSize: 13))
        let state = ResourceDashboardState(
            layout: .idle(.idle(hostCores: 10, hostMemory: 32 << 30)), stopped: [long], disk: .init())
        try await captureDashboardReviewRender(
            ResourceDashboardView(state: state, search: "", activate: { _ in }),
            named: "long-stopped-contents", width: 792)
    }

    @Test func subtitleDisappearsWhenItsAvailableWidthDropsBelow40Points() async throws {
        let title = "buildx_buildkit_rd-l5-builder0"
        let subtitle = "held until it stops"
        let row = ResourceDashboardRow(id: "builder", name: title, subtitle: subtitle, icon: .package)
        let columns = ResourceDashboardColumns.running(held: true, width: 744)
        let font = NSFont.systemFont(ofSize: 13, weight: .semibold)
        let nameWidth = ceil((title as NSString).size(withAttributes: [.font: font]).width)
        let width = columns.compactMap(\.width).reduce(0, +) + 2 * ResourceDashboardColumns.cellInset + 38 + nameWidth
        let narrow = table(row, columns: columns, width: width + 39)
        let wide = table(row, columns: columns, width: width + 41)
        let noSubtitle = table(
            .init(id: row.id, name: row.name, icon: row.icon), columns: columns, width: width + 39)
        let hidden = try await renderOffscreen(narrow, scheme: .light)
        let absent = try await renderOffscreen(noSubtitle, scheme: .light)
        #expect(hidden.tiffRepresentation == absent.tiffRepresentation)
        let visible = try await renderOffscreen(wide, scheme: .light)
        #expect(try await dashboardDrawsText("held", in: visible))
        #expect(row.help(columns: columns).contains(subtitle))
        let budgets = ResourceDashboardBudgets(cpu: .init(hostCores: 8, used: 0.1), memory: .init(host: 8))
        let state = ResourceDashboardState(layout: .busy(budgets), running: [row], disk: .init())
        try await captureDashboardReviewRender(
            ResourceDashboardView(state: state, search: "", activate: { _ in }),
            named: "subtitle-below-minimum", width: 792)
    }

    @Test func shortSubtitleFitsInsideThirtyFivePoints() async throws {
        let title = "buildx_buildkit_rd-l5-builder0"
        let subtitle = "nginx"
        let row = ResourceDashboardRow(id: "short", name: title, subtitle: subtitle, icon: .container)
        let columns = ResourceDashboardColumns.running(held: true, width: 744)
        let font = NSFont.systemFont(ofSize: 13, weight: .semibold)
        let nameWidth = ceil((title as NSString).size(withAttributes: [.font: font]).width)
        let width = columns.compactMap(\.width).reduce(0, +) + 2 * ResourceDashboardColumns.cellInset + 38 + nameWidth
        let image = try await renderOffscreen(table(row, columns: columns, width: width + 35), scheme: .light)
        #expect(try await dashboardDrawsText("nginx", in: image))
    }

    @Test func exactFractionalSubtitleWidthDoesNotHideTheSubtitle() async throws {
        let nameWidth: CGFloat = 93.2
        let subtitleWidth: CGFloat = 17.3
        let bounds = nameWidth + 5 + subtitleWidth
        #expect(bounds - (nameWidth + 5) < subtitleWidth)
        let row = DashboardRowNameLayout {
            Color.clear.frame(width: nameWidth, height: 20)
            Color.blue.frame(width: subtitleWidth, height: 12)
        }
        .fixedSize()
        .clipped()
        let bitmap = try await renderOffscreen(row.frame(width: 130, height: 24), scheme: .light)
        let blue = (0..<bitmap.pixelsWide).count { column in
            guard let color = bitmap.colorAt(x: column, y: bitmap.pixelsHigh / 2)?.usingColorSpace(.deviceRGB) else {
                return false
            }
            return color.blueComponent - color.redComponent > 0.25
        }
        let scale = CGFloat(bitmap.pixelsWide) / bitmap.size.width
        #expect(CGFloat(blue) / scale >= 16)
    }

    @Test func emptySearchDrawsItsMessageWithoutTableHeaders() async throws {
        let columns = ResourceDashboardColumns.running(held: true, width: 744)
        let view = ResourceDashboardTable(
            rows: [], columns: columns, searchActive: true, searchText: "nomatch", activate: { _ in })
        #expect(view.emptySearchMessage == "Nothing matches “nomatch”.")
        let bitmap = try await renderOffscreen(view.frame(width: 744, height: 35), scheme: .light)
        #expect(try await dashboardDrawsText("Nothing matches “nomatch”.", in: bitmap))
        #expect(try await dashboardDrawsText("Held on Mac", in: bitmap, fontSize: 11.5, weight: .medium) == false)
    }

    @Test func zeroMeasurementsWithAKnownRootDrawNotMeasuredVMSize() async throws {
        let root = URL(filePath: "/fixture/runtime")
        let model = DashboardMetricsModel(socketPath: "/fixture/dashboard.sock")
        model.setHost(.init(root: root, held: ["other": .init(bytes: 100)], helpers: [], complete: true, missing: []))
        let state = model.presentation(runtime: .running)
        let budgets = try #require(state.budgets)
        #expect(budgets.memory.configuredLabel == "Not measured")
        let view = ResourceDashboardView(state: state, search: "", activate: { _ in })
        let bitmap = try await renderOffscreen(view, scheme: .light, size: CGSize(width: 792, height: 680))
        #expect(try await dashboardDrawsText("VM sizes", in: bitmap))
        #expect(try await dashboardDrawsText("Not measured", in: bitmap, monospaced: true))
    }

    @Test func singularLimitAndClusterWithoutVersionUseTheirFullCopy() async throws {
        let memory = ResourceDashboardBudgets.Memory(host: 8, withoutLimitNote: DashboardCopy.withoutLimit(1))
        let state = ResourceDashboardState(
            layout: .busy(.init(cpu: .init(hostCores: 8), memory: memory)), disk: .init())
        let view = ResourceDashboardView(state: state, search: "", activate: { _ in })
        let bitmap = try await renderOffscreen(view, scheme: .light, size: CGSize(width: 792, height: 680))
        #expect(memory.withoutLimitNote == "1 VM without a limit is not counted")
        #expect(try await dashboardDrawsText("1 VM without a limit", in: bitmap))
        #expect(DashboardCopy.clusterContents(nodes: 2, version: nil) == "2 nodes")
    }

    @Test func namesAndImageSubtitlesPreserveBothEndsOfTheirText() async throws {
        let columns = ResourceDashboardColumns.running(held: true, width: 744)
        let long = "begin-" + String(repeating: "wide", count: 20) + "-ZZZZ"
        let name = ResourceDashboardRow(id: "name", name: long)
        let titled = ResourceDashboardRow(id: "image", name: "worker", subtitle: long, subtitleIsImage: true)
        let label = ResourceDashboardRow(id: "label", name: "worker", subtitle: long)
        let nameImage = try await renderOffscreen(table(name, columns: columns), scheme: .light)
        let titledImage = try await renderOffscreen(table(titled, columns: columns), scheme: .light)
        let labelImage = try await renderOffscreen(table(label, columns: columns), scheme: .light)
        #expect(try await dashboardDrawsText("begin", in: nameImage, fontSize: 13, weight: .semibold))
        #expect(try await dashboardDrawsText("ZZZZ", in: nameImage, fontSize: 13, weight: .semibold))
        #expect(try await dashboardDrawsText("begin", in: titledImage))
        #expect(try await dashboardDrawsText("ZZZZ", in: titledImage))
        #expect(try await dashboardDrawsText("ZZZZ", in: labelImage) == false)
        #expect(name.help(columns: columns).contains(long))
        #expect(titled.help(columns: columns).contains(long))
    }

    @Test func firstSampleDrawsMeasuringAndDashesInTheThreeRateCells() async throws {
        let row = ResourceDashboardRow(id: "worker", name: "worker", stats: .measured, used: .init(bytes: 100))
        let measuring = ResourceDashboardRow(id: "waiting", name: "waiting", stats: .measuring)
        #expect(row.cpuText == "Measuring")
        for value in [row, measuring] {
            #expect(value.transferText(.network) == "—")
            #expect(value.transferText(.io) == "—")
        }
        let cpu = try await renderOffscreen(table(row, columns: [.cpu], width: 104), scheme: .light)
        #expect(try await dashboardDrawsText("Measuring", in: cpu, fontSize: 13))
        for column in [ResourceDashboardColumns.network, .io] {
            let bitmap = try await renderOffscreen(table(row, columns: [column], width: 108), scheme: .light)
            #expect(try await dashboardDrawsText("—", in: bitmap, fontSize: 13))
        }
        let budgets = ResourceDashboardBudgets(cpu: .init(hostCores: 8), memory: .init(host: 8))
        let state = ResourceDashboardState(layout: .busy(budgets), running: [row], disk: .init())
        try await captureDashboardReviewRender(
            ResourceDashboardView(state: state, search: "", activate: { _ in }),
            named: "first-sample-rate-cells", width: 890)
    }

    private func table(
        _ row: ResourceDashboardRow, columns: [ResourceDashboardColumns], width: CGFloat = 744
    ) -> some View {
        ResourceDashboardTable(rows: [row], columns: columns, searchActive: false, activate: { _ in })
            .frame(width: width)
    }
}

@MainActor
func dashboardDrawsText(
    _ text: String, in bitmap: NSBitmapImageRep, fontSize: CGFloat = 12,
    weight: Font.Weight = .regular, monospaced: Bool = false
) async throws -> Bool {
    let label = Text(text).font(.system(size: fontSize, weight: weight))
    let reference = try await renderOffscreen(
        (monospaced ? label.monospacedDigit() : label)
            .foregroundStyle(AppTheme.resolve(.light).textSecondary)
            .fixedSize().padding(3), scheme: .light)
    return try dashboardDrawsReference(reference, in: bitmap)
}

@MainActor
func dashboardDrawsReference(_ reference: NSBitmapImageRep, in bitmap: NSBitmapImageRep) throws -> Bool {
    try DashboardTextBitmap(bitmap).contains(DashboardTextBitmap(reference))
}

@MainActor
func trailingDashboardInkWidth(_ bitmap: NSBitmapImageRep, columns: CGFloat) throws -> CGFloat {
    let image = try DashboardTextBitmap(bitmap)
    let scale = CGFloat(bitmap.pixelsWide) / bitmap.size.width
    return CGFloat(image.trailingInkWidth(columns: Int((columns * scale).rounded()))) / scale
}

private struct DashboardTextBitmap {
    private let width: Int
    private let height: Int
    private let luminance: [UInt8]

    init(_ bitmap: NSBitmapImageRep) throws {
        let width = bitmap.pixelsWide
        let height = bitmap.pixelsHigh
        let image = try #require(bitmap.cgImage)
        var bytes = [UInt8](repeating: 255, count: width * height)
        try bytes.withUnsafeMutableBytes { pixels in
            let context = try #require(
                CGContext(
                    data: pixels.baseAddress, width: width, height: height, bitsPerComponent: 8,
                    bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(),
                    bitmapInfo: CGImageAlphaInfo.none.rawValue))
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        }
        self.width = width
        self.height = height
        luminance = bytes
    }

    private func ink(column: Int, row: Int) -> Bool { luminance[row * width + column] < 183 }

    private func nearInk(column: Int, row: Int) -> Bool {
        ink(column: column, row: row)
            || (column > 0 && ink(column: column - 1, row: row))
            || (column + 1 < width && ink(column: column + 1, row: row))
    }

    func trailingInkWidth(columns: Int) -> Int {
        let inkColumns = (max(0, width - columns)..<width).filter { column in
            (0..<height).contains { row in ink(column: column, row: row) }
        }
        guard let first = inkColumns.first, let last = inkColumns.last else { return 0 }
        return last - first + 1
    }

    func contains(_ template: Self) -> Bool {
        let points = (0..<template.height).flatMap { row in
            (0..<template.width).compactMap { column in
                template.ink(column: column, row: row) ? (column: column, row: row) : nil
            }
        }
        guard !points.isEmpty, template.width <= width, template.height <= height else { return false }
        let anchors = stride(from: 0, to: points.count, by: max(1, points.count / 12)).map { points[$0] }
        let midpoint = template.width / 2
        let left = points.filter { $0.column < midpoint }
        let right = points.filter { $0.column >= midpoint }
        typealias Pixel = (column: Int, row: Int)
        func matched(_ points: [Pixel], column: Int, row: Int, fraction: Double) -> Bool {
            let hits = points.count { nearInk(column: column + $0.column, row: row + $0.row) }
            return Double(hits) >= fraction * Double(points.count)
        }
        for row in 0...(height - template.height) {
            for column in 0...(width - template.width) where matched(anchors, column: column, row: row, fraction: 0.7) {
                guard matched(left, column: column, row: row, fraction: 0.88),
                    matched(right, column: column, row: row, fraction: 0.88)
                else { continue }
                let coverage = points.count { ink(column: column + $0.column, row: row + $0.row) }
                if Double(coverage) >= Double(points.count) * 0.45 { return true }
            }
        }
        return false
    }
}
