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

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let status = readout.status { Text(status).foregroundStyle(.secondary) }
            if let cpu = readout.cpu {
                LabeledContent(ResourceDashboardBudgets.CPU.headlineTitle, value: cpu)
            }
            if let title = readout.memoryTitle, let memory = readout.memory {
                LabeledContent(title, value: memory)
            }
            if let disk = readout.disk {
                LabeledContent(ResourceDashboardDisk.headlineTitle) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(disk)
                        if let measured = readout.diskMeasurement {
                            Text(measured).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
        .font(.system(size: 12))
    }
}
