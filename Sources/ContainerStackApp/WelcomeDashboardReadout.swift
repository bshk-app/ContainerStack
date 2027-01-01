import SwiftUI

struct WelcomeDashboardReadout {
    private(set) var status: String?
    private(set) var cpu: String?
    private(set) var memory: String?
    private(set) var memoryTitle: String?
    private(set) var disk: String?
    private(set) var diskMeasurement: String?

    @MainActor init(model: RuntimeViewModel) {
        self.init(
            state: model.dashboardMetrics.presentation(
                runtime: model.runtimeState, inventoryError: model.dashboardInventoryWarning),
            visible: model.isResourceDashboardVisible)
    }

    init(state: ResourceDashboardState, visible: Bool) {
        switch (state.layout, visible) {
        case (.offline, _), (.idle, true), (.helpers, true):
            status = state.strip?.title
        case (.busy(let budgets), true):
            cpu = budgets.cpu.headline.text
            memoryTitle = budgets.memory.headlineTitle
            memory = budgets.memory.headline.text
        case (_, false):
            status = "Open the Dashboard to see the values."
        }

        if visible, state.disk.total != nil || state.budgets != nil {
            disk = state.disk.headline.text
            diskMeasurement = state.disk.measured
        }
    }
}

struct WelcomeDashboardCard: View {
    let readout: WelcomeDashboardReadout
    @Environment(\.appTheme) private var theme

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            metric(ResourceDashboardBudgets.CPU.headlineTitle, value: readout.cpu, icon: .activity)
            Hairline(axis: .vertical)
            metric(readout.memoryTitle ?? "Memory held by VMs", value: readout.memory, icon: .container)
            Hairline(axis: .vertical)
            metric(
                ResourceDashboardDisk.headlineTitle, value: readout.disk, detail: readout.diskMeasurement,
                icon: .hardDrive)
        }
        .frame(height: 116)
        .padding(14)
        .background(theme.windowBackground)
    }

    private func metric(_ label: String, value: String?, detail: String? = nil, icon: Lucide) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(label).foregroundStyle(theme.textSecondary)
            Text(value ?? "—")
                .font(.system(size: 15, weight: .semibold)).fixedSize(horizontal: false, vertical: true)
            if let detail { Text(detail).font(.caption).foregroundStyle(theme.textSecondary) }
            Spacer(minLength: 0)
            LucideIcon(icon).frame(width: 21, height: 21).foregroundStyle(theme.chartFill)
                .accessibilityHidden(true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 8)
        .accessibilityElement(children: .combine)
        .accessibilityHidden(value == nil)
    }
}

struct WelcomeDashboardBlock: View {
    let readout: WelcomeDashboardReadout

    var body: some View {
        VStack(spacing: 0) {
            WelcomeDashboardCard(readout: readout)
            Hairline()
            VStack(alignment: .leading, spacing: 10) {
                if let status = readout.status {
                    LucideLabel(title: status, icon: .info).foregroundStyle(.secondary)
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
