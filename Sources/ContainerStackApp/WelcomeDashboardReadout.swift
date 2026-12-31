import SwiftUI

struct WelcomeDashboardReadout {
    private(set) var status: String?
    private(set) var cpu: String?
    private(set) var memory: String?
    private(set) var disk: String?
    private(set) var diskMeasurement: String?

    init(state: ResourceDashboardState, visible: Bool) {
        if case .offline = state.layout {
            status = state.strip?.title
            return
        }

        let budgets = visible ? state.budgets : nil
        if let budgets {
            cpu = budgets.cpu.headline.text
            memory = budgets.memory.heldUnavailable ?? budgets.memory.headline.text
        } else {
            status = "Open the Dashboard to see the values."
        }

        if state.disk.total != nil || budgets != nil {
            disk = state.disk.headline.text
        }
        if state.disk.total != nil {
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
            if let memory = readout.memory {
                LabeledContent(ResourceDashboardBudgets.Memory.heldTitle, value: memory)
            }
            if let disk = readout.disk {
                LabeledContent(ResourceDashboardDisk.headlineTitle) {
                    VStack(alignment: .trailing, spacing: 3) {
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
