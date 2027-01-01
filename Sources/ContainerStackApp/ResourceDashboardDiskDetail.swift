import AppKit
import SwiftUI

struct ResourceDashboardDiskDetail: View {
    let disk: ResourceDashboardDisk
    let activate: (ResourceDashboardTarget) -> Void
    let reclaimSpace: (() -> Void)?
    let contentWidth: CGFloat

    @Environment(\.appTheme) private var theme
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                DashboardSectionHeading(title: "Disk", detail: disk.measured ?? DashboardCopy.diskUnavailable)
                Spacer()
                if disk.canReclaim, let reclaimSpace {
                    Button("Reclaim Space…", action: reclaimSpace)
                }
            }
            if disk.showSummary { summary }
            if disk.total != nil {
                HStack(alignment: .top, spacing: 28) {
                    breakdown(disk.breakdownTitle, items: disk.breakdown, nameWidth: disk.showSummary ? 62 : 112)
                    breakdown(
                        "Largest volumes and containers", items: disk.largest,
                        nameWidth: DashboardDiskItems.resourceNameWidth(
                            for: disk.largest, paneWidth: max(0, (contentWidth - 28) / 2)))
                }
                .padding(.top, disk.showSummary ? 10 : 0)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var summary: some View {
        HStack(alignment: .bottom, spacing: 36) {
            VStack(alignment: .leading, spacing: 4) {
                DashboardBudgetLabel(text: "Used by ContainerStack")
                DashboardBudgetNumber(readout: disk.headline)
                if disk.total != nil { DashboardBudgetLabel(text: disk.coverage) }
            }
            if let free = disk.free, let capacity = disk.capacity, capacity > 0, let freeText = disk.freeText {
                VStack(alignment: .leading, spacing: 7) {
                    hostBar(total: capacity, free: free)
                    HStack(spacing: 16) {
                        if disk.total != nil && disk.hasCompleteTotal {
                            DashboardKey(text: "ContainerStack", color: theme.chartFill)
                        }
                        DashboardKey(
                            text: disk.total == nil || !disk.hasCompleteTotal ? "Used" : "Other files",
                            color: theme.textTertiary)
                        DashboardKey(text: freeText, color: freeColor)
                    }
                }
            }
        }
    }

    private var freeColor: Color { theme.chartFill.opacity(scheme == .dark ? 0.22 : 0.18) }

    private func hostBar(total: Int64, free: Int64) -> some View {
        GeometryReader { geometry in
            let freeFraction = min(1, max(0, Double(free) / Double(total)))
            let usedFraction = min(
                1 - freeFraction, max(0, Double(disk.hasCompleteTotal ? disk.total ?? 0 : 0) / Double(total)))
            let otherFraction = 1 - freeFraction - usedFraction
            let fills = DashboardMeter.fillWidths(
                fractions: [usedFraction, otherFraction, freeFraction], width: geometry.size.width, height: 10)
            HStack(spacing: 0) {
                Rectangle().fill(theme.chartFill).frame(width: fills[0])
                Rectangle().fill(theme.textTertiary).frame(width: fills[1])
                Rectangle().fill(freeColor).frame(width: fills[2])
            }
            .clipShape(Capsule())
        }
        .frame(height: 10)
        .accessibilityHidden(true)
    }

    private func breakdown(
        _ title: String, items: [ResourceDashboardDisk.Item], nameWidth: CGFloat
    ) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            DashboardBudgetLabel(text: title)
            DashboardDiskItems(items: items, nameWidth: nameWidth, activate: activate)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct DashboardDiskItems: View {
    let items: [ResourceDashboardDisk.Item]
    let nameWidth: CGFloat
    let activate: (ResourceDashboardTarget) -> Void
    var showsNotes = true
    @Environment(\.appTheme) private var theme

    var body: some View {
        let largest = Self.largestSize(in: items)
        let showsNotes = showsNotes && items.contains { $0.note != nil }
        VStack(spacing: 7) {
            ForEach(items) { item in
                let help = [item.name, item.sizeText, item.note]
                    .compactMap { $0 }.joined(separator: ". ")
                if let target = item.target {
                    Button {
                        activate(target)
                    } label: {
                        row(item, largest: largest, showsNotes: showsNotes)
                    }
                    .buttonStyle(ResourceDashboardButtonStyle())
                    .help(help)
                } else {
                    row(item, largest: largest, showsNotes: showsNotes).help(help)
                }
            }
        }
    }

    static func resourceNameWidth(for items: [ResourceDashboardDisk.Item], paneWidth: CGFloat) -> CGFloat {
        min(textWidth(items.map(\.name)), paneWidth / 2)
    }

    static func noteWidth(for items: [ResourceDashboardDisk.Item]) -> CGFloat {
        textWidth(items.compactMap(\.note))
    }

    private static func textWidth(_ values: [String]) -> CGFloat {
        let attributes: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 12)]
        return ceil(values.map { ($0 as NSString).size(withAttributes: attributes).width }.max() ?? 0)
    }

    static func largestSize(in items: [ResourceDashboardDisk.Item]) -> Int64 {
        items.compactMap(\.bytes).max() ?? 0
    }

    static func fraction(_ bytes: Int64?, largest: Int64) -> Double {
        guard let bytes, bytes >= 0, largest > 0 else { return 0 }
        return min(1, Double(bytes) / Double(largest))
    }

    private func row(_ item: ResourceDashboardDisk.Item, largest: Int64, showsNotes: Bool) -> some View {
        HStack(spacing: 10) {
            Text(item.name)
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(width: nameWidth, alignment: .leading)
            DashboardMeter(used: Self.fraction(item.bytes, largest: largest), track: false)
                .frame(minWidth: 24)
            Text(item.sizeText)
                .monospacedDigit()
                .frame(minWidth: 48, alignment: .trailing)
                .fixedSize()
            if showsNotes {
                Text(item.note ?? "")
                    .foregroundStyle(theme.textSecondary)
                    .lineLimit(1)
                    .fixedSize()
                    .frame(width: Self.noteWidth(for: items), alignment: .trailing)
            }
        }
        .font(.system(size: 12))
        .frame(minHeight: 16)
        .contentShape(Rectangle())
    }
}
