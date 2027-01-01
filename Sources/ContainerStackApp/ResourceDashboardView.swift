import SwiftUI

struct ResourceDashboardView: View {
    let state: ResourceDashboardState
    let search: String
    let activate: (ResourceDashboardTarget) -> Void
    var reclaimSpace: (() -> Void)?
    var startRuntime: (() -> Void)?
    var revealLog: (() -> Void)?
    var actionStrip: AnyView?

    @Environment(\.appTheme) private var theme
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        GeometryReader { geometry in
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    if let actionStrip { actionStrip }
                    ForEach(state.sections, id: \.self) { section in
                        switch section {
                        case .status:
                            DashboardStatusArea(state: state, startRuntime: startRuntime, revealLog: revealLog)
                        case .budgets:
                            if let budgets = state.dashboardBudgets {
                                ResourceDashboardBudgetBand(
                                    width: max(0, geometry.size.width - 48), budgets: budgets,
                                    disk: state.disk, activate: activate, idle: state.budgets == nil)
                            }
                        case .running:
                            if case .idle = state.layout {
                                VStack(alignment: .leading, spacing: 8) {
                                    DashboardSectionHeading(title: "Running")
                                    DashboardStatusArea(state: state)
                                }
                            } else {
                                running(width: max(0, geometry.size.width - 48))
                            }
                        case .helpers:
                            table(
                                "Running", summary: state.runningSummary,
                                rows: state.filtered(state.running, search: search),
                                columns: state.helperColumns)
                        case .disk:
                            ResourceDashboardDiskDetail(
                                disk: state.disk, activate: activate, reclaimSpace: reclaimSpace,
                                contentWidth: max(0, geometry.size.width - 48))
                        case .stopped:
                            table(
                                "Stopped", summary: state.stoppedSummary,
                                rows: state.stoppedRowsForTable(search: search),
                                columns: ResourceDashboardColumns.stopped)
                        }
                    }
                }
                .padding(.horizontal, 24)
                .padding(.top, 18)
                .padding(.bottom, 28)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .font(.system(size: 13))
        .foregroundStyle(theme.textPrimary)
        .background(theme.windowBackground)
    }

    private func running(width: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                DashboardSectionHeading(title: "Running", detail: state.runningSummary)
                Spacer(minLength: 0)
                if state.showsCache {
                    DashboardKey(text: "Memory used", color: theme.chartFill)
                    DashboardKey(text: "File cache", color: theme.chartFill.opacity(dashboardCacheOpacity(scheme)))
                } else if let legend = state.runningMemoryLegend {
                    DashboardBudgetLabel(text: legend)
                }
                Text("Updates every 5 s").font(.system(size: 12)).foregroundStyle(theme.textSecondary)
            }
            ResourceDashboardTable(
                rows: state.filtered(state.running, search: search),
                columns: ResourceDashboardColumns.running(held: state.budgets?.memory.rootKnown == true, width: width),
                searchActive: !search.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, searchText: search,
                showsCache: state.showsCache, cpuMax: state.runningCPUScale,
                activate: activate)
            if let note = state.helperNote {
                Text(note).font(.system(size: 11.5)).foregroundStyle(theme.textSecondary)
                    .padding(.horizontal, 10)
            }
        }
    }

    private func table(
        _ title: String, summary: String, rows: [ResourceDashboardRow]?, columns: [ResourceDashboardColumns]
    ) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            DashboardSectionHeading(title: title, detail: summary)
            if let rows {
                ResourceDashboardTable(
                    rows: rows, columns: columns,
                    searchActive: !search.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, searchText: search,
                    activate: activate)
            }
        }
    }
}

struct DashboardStatusArea: View {
    let state: ResourceDashboardState
    var startRuntime: (() -> Void)?
    var revealLog: (() -> Void)?
    @Environment(\.appTheme) private var theme

    var body: some View {
        VStack(spacing: 8) {
            if let strip = state.strip {
                HStack(spacing: 12) {
                    LucideIcon(strip.icon).frame(width: 15, height: 15)
                        .foregroundStyle(strip.warning ? theme.warning : theme.textPrimary)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(strip.title).fontWeight(.semibold)
                        if let detail = strip.detail {
                            Text(detail).foregroundStyle(theme.textSecondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    if case .offline = state.layout {
                        if let revealLog { Button("Reveal Log", action: revealLog) }
                        if let startRuntime {
                            Button("Start Runtime", action: startRuntime)
                                .buttonStyle(.borderedProminent)
                        }
                    }
                }
                .padding(.vertical, 11)
                .padding(.horizontal, 14)
                .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(theme.hairline))
            }
            if let inventoryError = state.inventoryError {
                DashboardWarning(text: inventoryError)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }
}

struct DashboardSectionHeading: View {
    let title: String
    var detail: String?
    @Environment(\.appTheme) private var theme

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(title).font(.system(size: 14, weight: .semibold)).accessibilityAddTraits(.isHeader)
            if let detail, !detail.isEmpty {
                Text(detail).font(.system(size: 12)).foregroundStyle(theme.textSecondary)
            }
        }
    }
}

struct DashboardWarning: View {
    let text: String
    @Environment(\.appTheme) private var theme

    var body: some View {
        LucideLabel(title: text, icon: .triangleAlert)
            .font(.system(size: 11.5))
            .foregroundStyle(theme.warning)
            .fixedSize(horizontal: false, vertical: true)
    }
}

struct DashboardKey: View {
    let text: String
    let color: Color
    @Environment(\.appTheme) private var theme

    var body: some View {
        HStack(spacing: 6) {
            RoundedRectangle(cornerRadius: 2).fill(color).frame(width: 8, height: 8)
                .accessibilityHidden(true)
            Text(text)
                .font(.system(size: 12))
                .foregroundStyle(theme.textSecondary)
        }
    }
}

func dashboardCacheOpacity(_ scheme: ColorScheme) -> Double {
    scheme == .dark ? 0.46 : 0.42
}

struct DashboardMeter: View {
    let used: Double
    var cache: Double = 0
    var warning = false
    var height: CGFloat = 8
    var track = true
    var thresholds = false

    @Environment(\.appTheme) private var theme
    @Environment(\.colorScheme) private var scheme

    static func fillWidths(fractions: [Double], width: CGFloat, height: CGFloat) -> [CGFloat] {
        let positiveCount = fractions.count { $0 > 0 }
        guard positiveCount > 0, width > 0 else { return fractions.map { _ in 0 } }
        let minimum = min(height, width / CGFloat(positiveCount))
        let extra = fractions.map { max(0, width * $0 - minimum) }
        let desired = extra.reduce(0, +)
        let remaining = max(0, width - minimum * CGFloat(positiveCount))
        let scale = desired > remaining ? remaining / desired : 1
        return zip(fractions, extra).map { fraction, extra in
            fraction > 0 ? minimum + extra * scale : 0
        }
    }

    var body: some View {
        GeometryReader { geometry in
            let usedFraction = min(max(used, 0), 1)
            let fills = Self.fillWidths(
                fractions: [usedFraction, min(max(cache, 0), 1 - usedFraction)],
                width: geometry.size.width, height: height)
            ZStack(alignment: .leading) {
                ZStack(alignment: .leading) {
                    if track { Capsule().fill(theme.subtleFill) }
                    HStack(spacing: 0) {
                        Rectangle().fill(warning ? theme.warningFill : theme.chartFill).frame(width: fills[0])
                        Rectangle().fill(cacheColor).frame(width: fills[1])
                    }
                }
                .clipShape(Capsule())
                if thresholds {
                    ForEach([0.5, 0.8], id: \.self) { threshold in
                        Path { path in
                            let position = geometry.size.width * threshold
                            path.move(to: CGPoint(x: position, y: -3))
                            path.addLine(to: CGPoint(x: position, y: height + 3))
                        }
                        .stroke(theme.textSecondary, style: StrokeStyle(lineWidth: 1.5, dash: [2, 1]))
                    }
                }
            }
        }
        .frame(height: height)
        .accessibilityHidden(true)
    }

    private var cacheColor: Color {
        warning ? theme.warningFill.opacity(0.45) : theme.chartFill.opacity(dashboardCacheOpacity(scheme))
    }
}
