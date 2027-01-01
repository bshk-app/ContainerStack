import SwiftUI

struct WelcomeDashboardReadout {
    private(set) var status: String?
    private(set) var statusDetail: String?
    private(set) var cpuNumber: ResourceDashboardNumber?
    private(set) var memoryNumber: ResourceDashboardNumber?
    private(set) var diskNumber: ResourceDashboardNumber?
    private(set) var memoryTitle: String?
    private(set) var diskMeasurement: String?
    private(set) var cpuBudget: ResourceDashboardBudgets.CPU?
    private(set) var memoryDetail: String?
    private(set) var memoryFraction: Double?
    private(set) var diskFraction: Double?
    private(set) var isOffline = false
    private(set) var isConfirmedIdle = false

    var cpu: String? { cpuNumber?.text }
    var memory: String? { memoryNumber?.text }
    var disk: String? { diskNumber?.text }

    @MainActor init(model: RuntimeViewModel) {
        self.init(
            state: model.dashboardMetrics.presentation(
                runtime: model.runtimeState, inventoryError: model.dashboardInventoryWarning),
            visible: model.isResourceDashboardVisible)
    }

    init(state: ResourceDashboardState, visible: Bool) {
        if case .offline = state.layout {
            isOffline = true
            statusDetail = state.strip?.detail
        }
        switch (state.layout, visible) {
        case (.offline, _), (.helpers, true):
            status = state.strip?.title
        case (.idle(let budgets), true):
            isConfirmedIdle = true
            status = state.strip?.title
            cpuBudget = budgets.cpu
            cpuNumber = .init(value: "0", suffix: budgets.cpu.headline.suffix)
            memoryNumber = .init(value: "0", suffix: budgets.memory.headline.suffix)
            memoryTitle = budgets.memory.headlineTitle
            memoryFraction = 0
        case (.busy(let budgets), true):
            cpuBudget = budgets.cpu
            cpuNumber = budgets.cpu.headline
            memoryTitle = budgets.memory.headlineTitle
            memoryNumber = budgets.memory.headline
            let bytes = budgets.memory.rootKnown ? budgets.memory.coveredHeld?.bytes : budgets.memory.configured?.bytes
            memoryFraction = Self.fraction(bytes, capacity: budgets.memory.host)
            if budgets.memory.rootKnown, budgets.memory.configured != nil {
                memoryDetail = "VM sizes " + budgets.memory.configuredLabel
            }
        case (_, false):
            status = "Open the Dashboard to see the values."
        }

        if visible, state.disk.total != nil || state.budgets != nil {
            diskNumber = state.disk.headline
            diskMeasurement = state.disk.measured
            diskFraction = Self.fraction(state.disk.total, capacity: state.disk.capacity)
        }
    }

    private static func fraction(_ bytes: Int64?, capacity: Int64?) -> Double? {
        guard let bytes, bytes >= 0, let capacity, capacity > 0 else { return nil }
        return min(1, Double(bytes) / Double(capacity))
    }
}

struct WelcomeDashboardCard: View {
    let readout: WelcomeDashboardReadout
    private let idleMeterAreaHeight: CGFloat = 40
    @Environment(\.appTheme) private var theme

    var body: some View {
        HStack(spacing: 0) {
            metric("CPU used by VMs", label: ResourceDashboardBudgets.CPU.headlineTitle, number: readout.cpuNumber) {
                if let cpu = readout.cpuBudget { cpuChart(cpu).accessibilityHidden(true) }
            }
            Hairline(axis: .vertical)
            let configured = readout.memoryTitle == "Memory configured for running VMs"
            metric(
                configured ? "Memory configured" : "Memory held by VMs",
                label: readout.memoryTitle ?? "Memory held on this Mac by VMs", number: readout.memoryNumber,
                shortenSuffix: true, detail: readout.memoryDetail
            ) {
                if let fraction = readout.memoryFraction { DashboardMeter(used: fraction).accessibilityHidden(true) }
            }
            Hairline(axis: .vertical)
            metric(
                "Disk used", label: ResourceDashboardDisk.headlineTitle, number: readout.diskNumber,
                detail: readout.diskMeasurement
            ) {
                if let fraction = readout.diskFraction { DashboardMeter(used: fraction).accessibilityHidden(true) }
            }
        }
        .frame(height: 140)
        .background(theme.windowBackground)
    }

    private func metric<Graphic: View>(
        _ title: String, label: String, number: ResourceDashboardNumber?, shortenSuffix: Bool = false,
        detail: String? = nil,
        @ViewBuilder graphic: () -> Graphic
    ) -> some View {
        let values = number ?? .init(value: "—")
        return VStack(alignment: .leading, spacing: 5) {
            Text(title).foregroundStyle(theme.textSecondary).fixedSize()
            ViewThatFits(in: .horizontal) {
                numberLine(values, size: 23, annotationSize: 11, shortenSuffix: shortenSuffix)
                numberLine(values, size: 19, annotationSize: 10, shortenSuffix: shortenSuffix)
            }
            Spacer(minLength: 4)
            VStack(alignment: .leading, spacing: 5) {
                graphic()
                if let detail { Text(detail).font(.caption).foregroundStyle(theme.textSecondary) }
            }
            .frame(minHeight: readout.isConfirmedIdle ? idleMeterAreaHeight : nil, alignment: .topLeading)
        }
        .padding(12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityValue([values.text, detail].compactMap { $0 }.joined(separator: ", "))
    }

    private func numberLine(
        _ number: ResourceDashboardNumber, size: CGFloat, annotationSize: CGFloat, shortenSuffix: Bool
    ) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            if let prefix = number.prefix { Text(prefix).foregroundStyle(theme.textSecondary) }
            Text(number.value).font(.system(size: Double(number.value.count > 7 ? 15 : size), weight: .semibold))
            if let suffix = number.suffix {
                Text(shortenSuffix ? suffix.replacingOccurrences(of: " host memory", with: "") : suffix)
                    .foregroundStyle(theme.textSecondary)
            }
        }
        .font(.system(size: annotationSize))
        .monospacedDigit()
        .fixedSize()
    }

    private func cpuChart(_ cpu: ResourceDashboardBudgets.CPU) -> some View {
        Canvas { context, size in
            let baseline = Path { path in
                path.move(to: CGPoint(x: 0, y: size.height))
                path.addLine(to: CGPoint(x: size.width, y: size.height))
            }
            context.stroke(baseline, with: .color(theme.hairline), lineWidth: 1)
            for segment in ResourceDashboardBudgets.CPU.segments(cpu.points) {
                let points = segment.compactMap { point in
                    point.cores.map { value in
                        CGPoint(
                            x: size.width * (1 - min(300, max(0, point.secondsAgo)) / 300),
                            y: size.height * (1 - min(1, max(0, value / Double(max(1, cpu.hostCores))))))
                    }
                }
                if let point = points.first, points.count == 1 {
                    context.fill(
                        Path(ellipseIn: CGRect(x: point.x - 1.5, y: point.y - 1.5, width: 3, height: 3)),
                        with: .color(theme.chartFill))
                } else {
                    context.stroke(Path { $0.addLines(points) }, with: .color(theme.chartFill), lineWidth: 2)
                }
            }
        }
        .frame(height: 50)
    }
}

struct WelcomeDashboardBlock: View {
    let readout: WelcomeDashboardReadout
    var startRuntime: (() -> Void)?

    var body: some View {
        VStack(spacing: 0) {
            WelcomeDashboardCard(readout: readout)
            Hairline()
            VStack(alignment: .leading, spacing: 10) {
                if let status = readout.status {
                    HStack {
                        VStack(alignment: .leading, spacing: 3) {
                            LucideLabel(title: status, icon: .info).foregroundStyle(.secondary)
                            if let detail = readout.statusDetail {
                                Text(detail).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        Spacer(minLength: 0)
                        if readout.isOffline, let startRuntime {
                            Button("Start Runtime", action: startRuntime).buttonStyle(.borderedProminent)
                        }
                    }
                    Hairline()
                }
                guide("Running", detail: "One row for each container, stack, cluster, builder and shared VM.")
                Hairline()
                guide("Disk", detail: "The largest volumes and containers, and what is not in use.")
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(14)
        }
        .font(.system(size: 12))
    }

    private func guide(_ title: String, detail: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).fontWeight(.medium)
            Text(detail).font(.caption).foregroundStyle(.secondary)
        }
    }
}
