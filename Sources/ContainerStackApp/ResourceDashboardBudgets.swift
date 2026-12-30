import Charts
import ContainerStackCore
import SwiftUI

struct ResourceDashboardBudgetBand: View {
    enum Pane: String, CaseIterable {
        case cpu = "CPU"
        case memory = "Memory"
        case disk = "Disk"
    }

    let width: CGFloat
    let budgets: ResourceDashboardBudgets
    let disk: ResourceDashboardDisk
    let activate: (ResourceDashboardTarget) -> Void
    @Environment(\.appTheme) private var theme

    var body: some View {
        Grid(horizontalSpacing: 0, verticalSpacing: 0) {
            GridRow(alignment: .top) {
                ForEach(Pane.allCases, id: \.self) { item in
                    pane {
                        switch item {
                        case .cpu: cpu
                        case .memory: memory
                        case .disk: diskBudget
                        }
                    }
                    .frame(width: width * (item == .memory ? 1.12 : 1) / 3.12)
                    .overlay(alignment: .leading) {
                        if item != .cpu { Hairline(axis: .vertical) }
                    }
                }
            }
        }
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(theme.hairline))
    }

    private func pane(@ViewBuilder _ content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 0, content: content)
            .padding(.horizontal, 16)
            .padding(.vertical, 14)
            .frame(maxWidth: .infinity, minHeight: 270, maxHeight: .infinity, alignment: .topLeading)
    }

    private var cpu: some View {
        let cpu = budgets.cpu
        return VStack(alignment: .leading, spacing: 4) {
            DashboardBudgetLabel(text: "CPU used by VMs")
            DashboardBudgetNumber(
                prefix: cpu.missing.isEmpty || cpu.used == nil ? nil : "at least",
                value: cpu.used.map { String(format: "%.1f", $0) } ?? cpu.statusText,
                suffix: cpu.used == nil ? nil : "of \(cpu.hostCores) cores")
            if !cpu.missing.isEmpty { DashboardBudgetLabel(text: "\(cpu.missing.joined(separator: ", ")) not counted") }
            Spacer(minLength: 8)
            ResourceDashboardCPUChart(cpu: cpu)
        }
    }

    private var memory: some View {
        let memory = budgets.memory
        return VStack(alignment: .leading, spacing: 5) {
            DashboardBudgetLabel(
                text: memory.rootKnown
                    ? "Memory held on this Mac by VMs" : "Memory configured for running VMs")
            let value = memory.rootKnown ? memory.coveredHeld : memory.configured
            let host = ResourceDashboardFormat.memory(memory.host)
            let formatted = ResourceDashboardFormat.memory(value?.bytes)
            let amount = formatted.split(separator: " ")
            let sameUnit = amount.count == 2 && amount.last == host.split(separator: " ").last
            DashboardBudgetNumber(
                prefix: value?.bytes ?? -1 >= 0 && value?.partial == true ? "at least" : nil,
                value: sameUnit ? String(amount[0]) : formatted,
                suffix: value?.bytes ?? -1 >= 0 && memory.host > 0 ? "of \(host) host memory" : nil)
            if let unavailable = memory.heldUnavailable { DashboardBudgetLabel(text: unavailable) }
            if !memory.missing.isEmpty {
                DashboardBudgetLabel(text: "\(memory.missing.joined(separator: ", ")) not counted")
            }
            if let helperCoverage = memory.helperCoverage { DashboardBudgetLabel(text: helperCoverage) }
            if memory.rootKnown {
                meter(memory.coveredHeld, host: memory.host)
                guest(memory)
                sizes(memory)
            } else {
                sizes(memory)
                guest(memory)
            }
            Spacer(minLength: 0)
            if let warning = memory.warning { DashboardWarning(text: warning).padding(.top, 4) }
            if let note = memory.sizeNote { DashboardBudgetLabel(text: note) }
        }
    }

    private func guest(_ memory: ResourceDashboardBudgets.Memory) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            valueLabel(
                memory.cache == nil && !memory.measuring
                    ? DashboardMemory.CacheBasis.withFileCache.header
                    : "Used inside the VMs",
                memory.measuring ? "Measuring" : memory.used?.memory ?? "—")
            meter(memory.used, host: memory.host, cache: memory.cache)
            if let cache = memory.cache {
                HStack(spacing: 10) {
                    DashboardKey(text: "Used", color: theme.chartFill)
                    DashboardKey(text: "File cache \(cache.memory)", color: cacheColor)
                }
                .accessibilityLabel(DashboardMemory.CacheBasis.excludingFileCache.header)
                .accessibilityValue(cache.memory + " file cache")
            }
        }
        .padding(.top, 6)
    }

    @Environment(\.colorScheme) private var scheme
    private var cacheColor: Color { theme.chartFill.opacity(dashboardCacheOpacity(scheme)) }

    private func sizes(_ memory: ResourceDashboardBudgets.Memory) -> some View {
        let percent = memory.configured.flatMap { configured in
            memory.host > 0
                ? ResourceDashboardFormat.percent(Double(configured.bytes) / Double(memory.host))
                : nil
        }
        let value = [memory.configured?.memory, percent].compactMap { $0 }.joined(separator: ", ")
        let label = memory.rootKnown ? value : percent.map { "\($0) of host" } ?? ""
        let sizeHelp =
            memory.helperCoverage == nil
            ? "VM sizes"
            : "VM sizes exclude the 256 MB configured for each DNS helper. cstack doctor also excludes those sizes."
        return VStack(alignment: .leading, spacing: 4) {
            valueLabel("VM sizes", label.isEmpty ? "—" : label)
                .help(sizeHelp)
                .accessibilityHint(sizeHelp)
            meter(memory.configured, host: memory.host, thresholds: true)
            GeometryReader { geometry in
                ForEach([0.5, 0.8], id: \.self) { mark in
                    Text("\(Int(mark * 100))%")
                        .font(.system(size: 10.5))
                        .foregroundStyle(theme.textSecondary)
                        .position(x: geometry.size.width * mark, y: 7)
                }
            }
            .frame(height: 15)
            .accessibilityHidden(true)
        }
        .padding(.top, 6)
    }

    private func valueLabel(_ name: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(name)
            Spacer(minLength: 0)
            Text(value).monospacedDigit()
        }
        .font(.system(size: 12))
    }

    private func fraction(_ value: ResourceDashboardValue?, host: Int64) -> Double {
        DashboardMemory.barFraction(bytes: value?.bytes, capacity: host) ?? 0
    }

    private func meter(
        _ value: ResourceDashboardValue?, host: Int64, cache: ResourceDashboardValue? = nil, thresholds: Bool = false
    ) -> some View {
        DashboardMeter(used: fraction(value, host: host), cache: fraction(cache, host: host), thresholds: thresholds)
    }

    private var diskBudget: some View {
        VStack(alignment: .leading, spacing: 4) {
            DashboardBudgetLabel(text: "Disk used by ContainerStack")
            DashboardDiskNumber(bytes: disk.total, complete: disk.hasCompleteTotal)
            DashboardBudgetLabel(text: disk.coverage)
            DashboardDiskItems(items: disk.kinds, nameWidth: 62, activate: activate)
                .padding(.top, 10)
            Spacer(minLength: 8)
            if let free = disk.freeText { DashboardBudgetLabel(text: free) }
        }
    }
}

struct DashboardBudgetLabel: View {
    let text: String
    @Environment(\.appTheme) private var theme

    var body: some View {
        Text(text).font(.system(size: 12)).foregroundStyle(theme.textSecondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}

struct DashboardBudgetNumber: View {
    var prefix: String?
    let value: String
    var suffix: String?
    @Environment(\.appTheme) private var theme

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 5) {
            if let prefix { Text(prefix).foregroundStyle(theme.textSecondary) }
            Text(value).font(.system(size: 25, weight: .semibold)).monospacedDigit().fixedSize()
            if let suffix { Text(suffix).foregroundStyle(theme.textSecondary) }
        }
        .accessibilityElement(children: .combine)
    }
}

struct DashboardDiskNumber: View {
    let bytes: Int64?
    var complete = true

    var body: some View {
        let parts = ResourceDashboardFormat.disk(bytes).split(separator: " ", maxSplits: 1)
        DashboardBudgetNumber(
            prefix: bytes.map { $0 >= 0 } == true ? (complete ? "up to" : "reported") : nil,
            value: parts.first.map(String.init) ?? "—",
            suffix: parts.dropFirst().first.map(String.init))
    }
}

struct DashboardChartHover {
    private var time: Double?

    mutating func move(to time: Double?) { self.time = time }

    func point(in points: [ResourceDashboardBudgets.ChartPoint]) -> ResourceDashboardBudgets.ChartPoint? {
        guard let time else { return nil }
        return points.min { abs(Double($0.secondsAgo) + time) < abs(Double($1.secondsAgo) + time) }
    }
}

private struct ResourceDashboardCPUChart: View {
    let cpu: ResourceDashboardBudgets.CPU
    @Environment(\.appTheme) private var theme
    @State private var hover = DashboardChartHover()

    var body: some View {
        Chart {
            ForEach(Array(ResourceDashboardBudgets.CPU.segments(cpu.points).enumerated()), id: \.offset) {
                index, segment in
                ForEach(segment) { point in
                    if let cores = point.cores {
                        AreaMark(
                            x: .value("Time", -point.secondsAgo), y: .value("Cores", cores),
                            series: .value("Segment", index)
                        )
                        .foregroundStyle(theme.chartFill.opacity(0.12))
                        LineMark(
                            x: .value("Time", -point.secondsAgo), y: .value("Cores", cores),
                            series: .value("Segment", index)
                        )
                        .foregroundStyle(theme.chartFill)
                        .lineStyle(StrokeStyle(lineWidth: 2))
                    }
                }
                if let point = segment.last, let cores = point.cores {
                    PointMark(x: .value("Time", -point.secondsAgo), y: .value("Cores", cores))
                        .foregroundStyle(theme.chartFill)
                        .symbolSize(28)
                }
            }
            if let hovered = hover.point(in: cpu.points) {
                RuleMark(x: .value("Time", -hovered.secondsAgo))
                    .foregroundStyle(theme.textTertiary)
                    .annotation(position: .top, overflowResolution: .init(x: .fit(to: .chart), y: .disabled)) {
                        Text(hoverText(hovered))
                            .font(.system(size: 11))
                            .padding(4)
                            .background(theme.groupHeaderBackground, in: .rect(cornerRadius: 4))
                    }
            }
        }
        .chartXScale(domain: -300...0)
        .chartYScale(domain: 0...max(cpu.hostCores, 1))
        .chartYAxis {
            AxisMarks(position: .leading, values: [0, Double(cpu.hostCores) / 2, Double(cpu.hostCores)]) {
                AxisGridLine().foregroundStyle(theme.hairline)
                AxisValueLabel().font(.system(size: 10.5)).foregroundStyle(theme.textSecondary)
            }
        }
        .chartXAxis {
            AxisMarks(values: [-300, 0]) { value in
                AxisValueLabel(anchor: value.as(Int.self) == 0 ? .topTrailing : .topLeading) {
                    Text(value.as(Int.self) == 0 ? "now" : "5 min ago")
                        .font(.system(size: 10.5))
                        .foregroundStyle(theme.textSecondary)
                }
            }
        }
        .chartOverlay { proxy in
            GeometryReader { geometry in
                Rectangle().fill(.clear).contentShape(Rectangle())
                    .onContinuousHover { phase in
                        guard case .active(let location) = phase, let plot = proxy.plotFrame,
                            let seconds: Double = proxy.value(atX: location.x - geometry[plot].minX)
                        else {
                            hover.move(to: nil)
                            return
                        }
                        hover.move(to: seconds)
                    }
            }
        }
        .frame(height: 110)
        .accessibilityLabel("CPU cores used by VMs, last 5 minutes")
    }

    private func hoverText(_ point: ResourceDashboardBudgets.ChartPoint) -> String {
        let value = point.cores.map { String(format: "%.1f cores", $0) } ?? "No complete sample"
        let time = point.secondsAgo == 0 ? "now" : "\(point.secondsAgo) s ago"
        return "\(value) · \(time)"
    }
}

extension ResourceDashboardBudgets.CPU {
    static func segments(_ points: [ResourceDashboardBudgets.ChartPoint]) -> [[ResourceDashboardBudgets.ChartPoint]] {
        var segments: [[ResourceDashboardBudgets.ChartPoint]] = [[]]
        for point in points.sorted(by: { $0.secondsAgo > $1.secondsAgo }) {
            if point.cores == nil {
                if segments.last?.isEmpty == false { segments.append([]) }
            } else {
                segments[segments.count - 1].append(point)
            }
        }
        return segments.filter { !$0.isEmpty }
    }

}
