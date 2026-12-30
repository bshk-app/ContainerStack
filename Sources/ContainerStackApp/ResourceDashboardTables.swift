import ContainerStackCore
import SwiftUI

enum ResourceDashboardColumns: String, Hashable {
    case name = "Name"
    case cpu = "CPU, cores"
    case held = "Held on Mac"
    case memory = "Memory used / VM size"
    case network = "Network"
    case io = "Disk I/O"
    case stop = "To stop it"
    case contents = "Contents"
    case disk = "Container disk"

    static func running(held: Bool, width: CGFloat) -> [Self] {
        [.name, .cpu] + (held ? [.held] : []) + [.memory, .network] + (width >= 800 ? [.io] : [])
    }

    static let helpers: [Self] = [.name, .stop, .held]
    static let stopped: [Self] = [.name, .contents, .disk]
    static let cellInset: CGFloat = 10

    var width: CGFloat? {
        switch self {
        case .name: nil
        case .cpu: 104
        case .held: 104
        case .memory: 174
        case .network: 108
        case .io: 86
        case .stop: 330
        case .contents: 250
        case .disk: 150
        }
    }

    var alignment: Alignment {
        switch self {
        case .held, .network, .io, .disk: .trailing
        default: .leading
        }
    }
}

@Observable final class DashboardDisclosure {
    private var ordinary: [String: Bool] = [:]
    private var search: [String: Bool] = [:]

    func expanded(_ id: String, default initial: Bool, searching: Bool) -> Bool {
        (searching ? search[id] : ordinary[id]) ?? initial
    }

    func expanded(_ row: ResourceDashboardRow, searching: Bool) -> Bool {
        let initial = row.expanded || (searching && expanded(row.id, default: false, searching: false))
        return expanded(row.id, default: initial, searching: searching)
    }

    func set(_ expanded: Bool, for id: String, searching: Bool) {
        if searching { search[id] = expanded } else { ordinary[id] = expanded }
    }

    func resetSearch() { search.removeAll() }
}

struct ResourceDashboardTable: View {
    let rows: [ResourceDashboardRow]
    let columns: [ResourceDashboardColumns]
    let searchActive: Bool
    var searchText = ""
    var showsCache = true
    var cpuMax: Double = 0
    let activate: (ResourceDashboardTarget) -> Void

    @Environment(\.appTheme) private var theme
    @State var disclosure = DashboardDisclosure()
    @State private var sort: ResourceDashboardColumns = .cpu

    static func cpuFraction(_ cores: Double, largest: Double) -> Double {
        min(1, max(0, cores) / max(0.1, largest))
    }

    static func memoryColumnTitle(showsCache: Bool) -> String {
        ResourceDashboardColumns.memory.rawValue
    }

    var showsColumnHeaders: Bool { !rows.isEmpty }

    var emptySearchMessage: String? {
        rows.isEmpty && searchActive ? "Nothing matches “\(searchText)”." : nil
    }

    var body: some View {
        Group {
            if showsColumnHeaders {
                table
            } else if let emptySearchMessage {
                DashboardBudgetLabel(text: emptySearchMessage)
            }
        }
        .onChange(of: searchActive) { disclosure.resetSearch() }
    }

    private var table: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                ForEach(columns, id: \.self) { column in
                    header(column)
                        .padding(.horizontal, ResourceDashboardColumns.cellInset)
                        .frame(maxWidth: .infinity, alignment: column.alignment)
                        .frame(width: column.width)
                }
            }
            .font(.system(size: 11.5, weight: .medium))
            .foregroundStyle(theme.textSecondary)
            .frame(height: 27)
            .background(theme.groupHeaderBackground)
            entries(Self.ordered(rows, by: columns.contains(.cpu) ? sort : nil), depth: 0)
        }
        .clipShape(.rect(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(theme.hairline))
        .onChange(of: columns) { _, visible in
            if !visible.contains(sort) { sort = .cpu }
        }
    }

    @ViewBuilder private func header(_ column: ResourceDashboardColumns) -> some View {
        let title = column == .memory ? Self.memoryColumnTitle(showsCache: showsCache) : column.rawValue
        let label = Text(title + (sort == column ? " ↓" : ""))
            .lineLimit(1)
            .help(title)
        if columns.contains(.cpu), [.cpu, .held, .memory].contains(column) {
            Button {
                sort = column
            } label: {
                label
            }
            .buttonStyle(ResourceDashboardButtonStyle())
            .foregroundStyle(sort == column ? theme.textPrimary : theme.textSecondary)
            .accessibilityLabel(
                column == .memory
                    ? (showsCache ? DashboardMemory.CacheBasis.excludingFileCache : .withFileCache).accessibleColumn
                    : title
            )
            .accessibilityValue(sort == column ? "Sorted descending" : "")
        } else {
            label
        }
    }

    private func entries(_ entries: [ResourceDashboardRow], depth: Int) -> AnyView {
        AnyView(
            ForEach(entries) { row in
                let canExpand = columns.contains(.cpu) && !row.children.isEmpty
                let open = disclosure.expanded(row, searching: searchActive)
                Hairline()
                ResourceDashboardTableRow(
                    row: row, columns: columns, cpuMax: cpuMax, depth: depth, open: open,
                    toggle: canExpand ? { setExpanded(!open, for: row.id) } : nil, activate: activate)
                if !row.children.isEmpty, !canExpand || open {
                    self.entries(
                        Self.ordered(row.children, by: columns.contains(.cpu) ? sort : nil, keepHelpersLast: true),
                        depth: depth + 1)
                }
            })
    }

    private func setExpanded(_ expanded: Bool, for id: String) {
        disclosure.set(expanded, for: id, searching: searchActive)
    }

    static func ordered(
        _ rows: [ResourceDashboardRow], by column: ResourceDashboardColumns?, keepHelpersLast: Bool = false
    ) -> [ResourceDashboardRow] {
        guard let sort = column else { return rows }
        func value(_ row: ResourceDashboardRow) -> Double {
            switch sort {
            case .held: row.held.map { Double($0.bytes) } ?? -1
            case .memory: row.displayedUsed.map { Double($0.bytes) } ?? -1
            default: row.displayedCPU ?? -1
            }
        }
        return rows.sorted { lhs, rhs in
            if (lhs.stats == .unmatched) != (rhs.stats == .unmatched) { return rhs.stats == .unmatched }
            if keepHelpersLast || sort != .held, (lhs.stats == .helper) != (rhs.stats == .helper) {
                return rhs.stats == .helper
            }
            if value(lhs) != value(rhs) { return value(lhs) > value(rhs) }
            let order = lhs.name.localizedStandardCompare(rhs.name)
            return order == .orderedSame ? lhs.id < rhs.id : order == .orderedAscending
        }
    }
}

private struct ResourceDashboardTableRow: View {
    let row: ResourceDashboardRow
    let columns: [ResourceDashboardColumns]
    let cpuMax: Double
    let depth: Int
    let open: Bool
    let toggle: (() -> Void)?
    let activate: (ResourceDashboardTarget) -> Void

    @Environment(\.appTheme) private var theme
    @State private var hovered = false
    @FocusState private var focused: Bool
    @State private var showsOtherVMs = false

    var body: some View {
        Group {
            if let target = row.target {
                Button {
                    activate(target)
                } label: {
                    cells
                }
                .buttonStyle(ResourceDashboardButtonStyle())
                .focused($focused)
            } else if !row.otherVMs.isEmpty {
                Button {
                    showsOtherVMs.toggle()
                } label: {
                    cells
                }
                .buttonStyle(ResourceDashboardButtonStyle())
                .focused($focused)
                .popover(isPresented: $showsOtherVMs) { otherVMs }
            } else {
                cells
            }
        }
        .background(hovered ? theme.subtleFill : .clear)
        .onHover { hovered = $0 }
        .help(row.help(columns: columns))
        .accessibilityHint(row.help(columns: columns))
        .overlay(alignment: .leading) {
            if let toggle {
                Button(action: toggle) {
                    Image(systemName: open ? "chevron.down" : "chevron.right")
                        .font(.system(size: 10, weight: .medium))
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(ResourceDashboardButtonStyle())
                .accessibilityLabel("\(open ? "Collapse" : "Expand") \(row.name)")
                .padding(.leading, 4 + CGFloat(depth) * 20)
            }
        }
    }

    private var cells: some View {
        HStack(spacing: 0) {
            ForEach(columns, id: \.self) { column in
                cell(column)
                    .padding(.horizontal, ResourceDashboardColumns.cellInset)
                    .frame(maxWidth: .infinity, alignment: column.alignment)
                    .frame(width: column.width)
            }
        }
        .padding(.vertical, 4)
        .frame(minHeight: 28)
        .font(.system(size: 13))
        .contentShape(Rectangle())
        .overlay {
            if focused {
                RoundedRectangle(cornerRadius: 3).strokeBorder(theme.chartFill, lineWidth: 2)
                    .padding(1).allowsHitTesting(false)
            }
        }
    }

    @ViewBuilder private func cell(_ column: ResourceDashboardColumns) -> some View {
        switch column {
        case .name:
            nameCell
        case .cpu:
            HStack(spacing: 8) {
                Text(row.cpuText)
                    .foregroundStyle(row.cpu == nil ? theme.textSecondary : theme.textPrimary)
                    .fixedSize()
                    .frame(minWidth: 42, alignment: .trailing)
                if let cpu = row.displayedCPU, cpuMax > 0 {
                    DashboardMeter(
                        used: ResourceDashboardTable.cpuFraction(cpu, largest: cpuMax), height: 6, track: false)
                }
            }
            .monospacedDigit()
        case .held:
            number(row.heldText, muted: row.held == nil)
        case .memory:
            HStack(spacing: 8) {
                if let bar = row.displayedGuestBar {
                    DashboardMeter(
                        used: bar.usedFraction, cache: bar.fileCacheFraction, warning: row.nearLimit, height: 6)
                } else {
                    Spacer(minLength: 0)
                }
                number(row.memoryText, muted: row.displayedUsed == nil)
            }
        case .network where row.networkUnmeasured:
            number(row.transferText(column), muted: true)
        case .network, .io:
            number(row.transferText(column), muted: row.stats != .measured)
        case .stop:
            stopCell
        case .contents:
            Text(row.contents ?? "").foregroundStyle(theme.textSecondary)
                .lineLimit(1).truncationMode(.middle)
        case .disk:
            number(row.disk.map(ResourceDashboardFormat.disk) ?? "Not reported", muted: row.disk == nil)
        }
    }

    private var nameCell: some View {
        HStack(spacing: 5) {
            if let icon = row.icon {
                LucideIcon(icon).frame(width: 14, height: 14)
                    .foregroundStyle(theme.textSecondary)
                    .accessibilityHidden(true)
            }
            DashboardRowNameLayout {
                Text(row.name)
                    .fontWeight(depth == 0 ? .semibold : .regular)
                    .lineLimit(1).truncationMode(.middle)
                    .accessibilityLabel(row.name)
                if let subtitle = row.subtitle {
                    Text(subtitle)
                        .font(.system(size: 12)).foregroundStyle(theme.textSecondary)
                        .lineLimit(1).truncationMode(row.subtitleIsImage ? .middle : .tail)
                        .accessibilityLabel(subtitle)
                }
            }
            .clipped()
            .layoutPriority(1)
            if row.nearLimit {
                DashboardWarning(text: "Near memory limit").fixedSize()
            }
        }
        .padding(.leading, depth > 0 ? 42 + CGFloat(depth - 1) * 20 : (columns.contains(.cpu) ? 14 : 0))
    }

    @ViewBuilder private var stopCell: some View {
        switch row.stop {
        case .compose:
            let command = Text("docker compose down").font(.system(size: 11.5, design: .monospaced))
            let effect = Text("also removes its containers").foregroundStyle(theme.textSecondary)
            Text("\(command) \(effect)").fixedSize(horizontal: false, vertical: true)
        case .unavailable(let id):
            VStack(alignment: .leading, spacing: 2) {
                Text("Network unavailable").foregroundStyle(theme.textSecondary)
                Text(id).font(.system(size: 11.5, design: .monospaced))
                    .fixedSize(horizontal: false, vertical: true)
            }
        case .removeNetwork:
            Text("Remove the network")
        case nil:
            EmptyView()
        }
    }

    private func number(_ value: String, muted: Bool) -> some View {
        Text(value)
            .monospacedDigit()
            .foregroundStyle(muted ? theme.textSecondary : theme.textPrimary)
            .fixedSize()
    }

    private var otherVMs: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Other VMs").font(.headline)
            ForEach(row.otherVMs) { vm in
                HStack {
                    Text(vm.id).textSelection(.enabled)
                    Spacer()
                    Text(ResourceDashboardFormat.memory(vm.held)).monospacedDigit()
                }
            }
        }
        .padding(14)
        .frame(minWidth: 240)
    }
}

private struct DashboardRowNameLayout: Layout {
    private let gap: CGFloat = 5
    private let minimumSubtitleWidth: CGFloat = 40

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let widths = widths(in: proposal.width, subviews: subviews)
        let name = subviews[0].sizeThatFits(.init(width: widths.name, height: proposal.height))
        guard widths.subtitle > 0 else { return name }
        let subtitle = subviews[1].sizeThatFits(.init(width: widths.subtitle, height: proposal.height))
        return .init(
            width: widths.name + gap + max(widths.subtitle, minimumSubtitleWidth),
            height: max(name.height, subtitle.height))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let widths = widths(in: bounds.width, subviews: subviews)
        subviews[0].place(
            at: .init(x: bounds.minX, y: bounds.midY), anchor: .leading,
            proposal: .init(width: widths.name, height: bounds.height))
        if subviews.count == 2 {
            let origin = widths.subtitle > 0 ? bounds.minX + widths.name + gap : bounds.maxX + gap
            subviews[1].place(
                at: .init(x: origin, y: bounds.midY), anchor: .leading,
                proposal: .init(width: widths.subtitle, height: bounds.height))
        }
    }

    private func widths(in available: CGFloat?, subviews: Subviews) -> (name: CGFloat, subtitle: CGFloat) {
        let idealName = subviews[0].sizeThatFits(.unspecified).width
        let name = min(idealName, available ?? idealName)
        guard subviews.count == 2 else { return (name, 0) }
        let idealSubtitle = subviews[1].sizeThatFits(.unspecified).width
        let remaining = available.map { $0 - name - gap } ?? max(idealSubtitle, minimumSubtitleWidth)
        return (name, remaining >= minimumSubtitleWidth ? min(remaining, idealSubtitle) : 0)
    }
}

struct ResourceDashboardButtonStyle: ButtonStyle {
    @Environment(\.appTheme) private var theme

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(configuration.isPressed ? theme.subtleFill : .clear)
    }
}
