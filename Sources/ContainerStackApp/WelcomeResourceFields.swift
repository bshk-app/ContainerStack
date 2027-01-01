import SwiftUI

struct WelcomeResourceFields: View {
    let settings: ContainerResourceSettings
    @Environment(\.appTheme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            Stepper(
                value: Binding(get: { settings.cpus }, set: { settings.setCPUs($0) }),
                in: 1...settings.maximumCPUs
            ) {
                row("CPUs", value: settings.cpus.formatted(), capacity: settings.maximumCPUs) {
                    cpuMeter
                }
            }
            Hairline()
            Stepper(
                value: Binding(get: { settings.memoryGiB }, set: { settings.setMemoryGiB($0) }),
                in: 1...settings.maximumMemoryGiB
            ) {
                row("Memory", value: settings.memoryDescription, capacity: settings.maximumMemoryGiB) {
                    DashboardMeter(used: Double(settings.memoryBytes) / Double(settings.hostMemoryBytes))
                }
            }
        }
        .disabled(settings.problem != nil)
        if let problem = settings.problem { Text(problem).font(.caption).foregroundStyle(.red) }
    }

    private var cpuMeter: some View {
        let cells = min(10, settings.maximumCPUs)
        let fraction = Double(settings.cpus) / Double(settings.maximumCPUs)
        return HStack(spacing: 3) {
            ForEach(0..<cells, id: \.self) { cell in
                RoundedRectangle(cornerRadius: 2)
                    .fill(theme.subtleFill)
                    .overlay(alignment: .leading) {
                        GeometryReader { geometry in
                            let fill = min(1, max(0, fraction * Double(cells) - Double(cell)))
                            Rectangle().fill(theme.chartFill).frame(width: geometry.size.width * fill)
                        }
                    }
                    .clipShape(.rect(cornerRadius: 2))
            }
        }
        .frame(height: 8)
    }

    private func row<Meter: View>(
        _ title: String, value: String, capacity: Int, @ViewBuilder meter: () -> Meter
    ) -> some View {
        HStack(spacing: 10) {
            Text(title)
            Spacer(minLength: 0)
            meter().frame(width: 116).accessibilityHidden(true)
            Text("\(value)\(Text(" of \(capacity)").foregroundStyle(theme.textSecondary))")
        }
        .monospacedDigit()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityValue("\(value) of \(capacity)")
    }
}
