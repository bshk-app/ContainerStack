import ContainerStackCore
import Foundation

enum ResourceDashboardTarget: Equatable, Hashable, Sendable {
    enum DiskKind: Hashable, Sendable {
        case builders, images, containers, volumes
    }

    case container(String)
    case stack(String)
    case cluster(String)
    case node(cluster: String, name: String)
    case appleBuilder
    case volume(String)
    case network(String)
    case diskKind(DiskKind)
    case unused(DiskKind)
}

struct ResourceDashboardState: Sendable {
    enum Section: Hashable, Sendable {
        case status, budgets, running, helpers, disk, stopped
    }

    enum Layout: Sendable {
        case busy(ResourceDashboardBudgets)
        case idle(ResourceDashboardBudgets)
        case helpers, offline
    }

    var layout: Layout
    var strip: ResourceDashboardStrip?
    var running: [ResourceDashboardRow] = []
    var runningSummary = ""
    var stopped: [ResourceDashboardRow] = []
    var stoppedSummary = ""
    var disk: ResourceDashboardDisk
    var showsHeld = true
    var showsCache = true
    var helperNote: String?
    var inventoryError: String?

    var runningCPUScale: Double {
        max(0.1, running.compactMap(\.displayedCPU).max() ?? 0)
    }

    var runningMemoryLegend: String? {
        showsCache ? nil : DashboardCopy.memoryWithCacheLegend
    }

    var helperColumns: [ResourceDashboardColumns] {
        showsHeld ? ResourceDashboardColumns.helpers : [.name, .stop]
    }

    var budgets: ResourceDashboardBudgets? {
        guard case .busy(let budgets) = layout else { return nil }
        return budgets
    }

    var dashboardBudgets: ResourceDashboardBudgets? {
        if case .idle(let budgets) = layout { return budgets }
        return budgets
    }

    var sections: [Section] {
        let content: [Section]
        switch layout {
        case .busy: content = [.budgets, .running, .disk]
        case .idle:
            return stopped.isEmpty ? [.budgets, .running, .disk] : [.budgets, .running, .disk, .stopped]
        case .helpers: content = stopped.isEmpty ? [.helpers, .disk] : [.helpers, .disk, .stopped]
        case .offline: content = [.disk]
        }
        return (strip == nil && inventoryError == nil ? [] : [.status]) + content
    }

    func stoppedRowsForTable(search: String) -> [ResourceDashboardRow]? {
        guard !stopped.isEmpty else { return nil }
        return filtered(stopped, search: search)
    }

    func filtered(_ rows: [ResourceDashboardRow], search: String) -> [ResourceDashboardRow] {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return rows }
        return rows.compactMap { row in
            if row.searchText.localizedStandardContains(query) { return row }
            let children = filtered(row.children, search: query)
            guard !children.isEmpty else { return nil }
            var parent = row
            parent.children = children
            parent.expanded = true
            return parent
        }
    }
}

struct ResourceDashboardStrip: Sendable {
    var title: String
    var detail: String?
    var icon: Lucide
    var warning = false

    init(title: String, detail: String? = nil, icon: Lucide, warning: Bool = false) {
        self.title = title
        self.detail = detail
        self.icon = icon
        self.warning = warning
    }

    init(runtime: RuntimeState, survivingVMs: String? = nil) {
        title = runtime.title
        detail = [runtime.detail, survivingVMs].compactMap { $0 }.joined(separator: " ").nilIfEmpty
        icon = runtime.lucide
        warning = runtime.isDegraded
        if case .offline = runtime { warning = true }
    }
}

struct ResourceDashboardValue: Sendable {
    var bytes: Int64
    var partial = false

    var memory: String { prefix + ResourceDashboardFormat.memory(bytes) }
    var prefix: String { partial && bytes >= 0 ? "at least " : "" }
    var shortPrefix: String { partial && bytes >= 0 ? "≥ " : "" }
}

struct ResourceDashboardNumber: Sendable {
    var prefix: String?
    let value: String
    var suffix: String?

    var text: String { [prefix, value, suffix].compactMap { $0 }.joined(separator: " ") }

    static func hostMemory(_ value: ResourceDashboardValue?, hostBytes: Int64) -> ResourceDashboardNumber {
        guard let value, value.bytes >= 0 else { return .init(value: "—") }
        let host = ResourceDashboardFormat.memory(hostBytes)
        let formatted = ResourceDashboardFormat.memory(value.bytes)
        let amount = formatted.split(separator: " ", maxSplits: 1)
        let unit = amount.dropFirst().first
        let digits = String(amount.first ?? "—")
        let headline = unit == "GB" && !digits.contains(".") ? digits + ".0" : digits
        let sameUnit = unit != nil && unit == host.split(separator: " ").last
        return ResourceDashboardNumber(
            prefix: value.partial ? "at least" : nil,
            value: hostBytes > 0 && sameUnit
                ? headline
                : [headline, unit.map(String.init)].compactMap { $0 }
                    .joined(separator: " "),
            suffix: hostBytes > 0 ? "of \(host) host memory" : nil)
    }
}

struct ResourceDashboardBudgets: Sendable {
    struct ChartPoint: Identifiable, Sendable {
        var secondsAgo: Double
        var cores: Double?
        var id: Double { secondsAgo }
    }

    struct CPU: Sendable {
        var hostCores: Int
        var used: Double?
        var missing: [String] = []
        var points: [ChartPoint] = []
        var hasSample = false
        var expectsStats = true

        var statusText: String {
            guard expectsStats else { return "Not measured" }
            return hasSample ? "No data" : DashboardCopy.measuring
        }
        static let headlineTitle = "CPU used by VMs"

        var headline: ResourceDashboardNumber {
            .init(
                prefix: missing.isEmpty || used == nil ? nil : "at least",
                value: used.map { String(format: "%.1f", $0) } ?? statusText,
                suffix: used == nil ? nil : "of \(hostCores) cores")
        }

        var uncountedVMs: [String] { used == nil ? [] : missing }
    }

    struct Memory: Sendable {
        var host: Int64
        var held: ResourceDashboardValue?
        var rootKnown = true
        var missing: [String] = []
        var used: ResourceDashboardValue?
        var cache: ResourceDashboardValue?
        var configured: ResourceDashboardValue?
        var measuring = false
        var helperCoverage: String?
        var warning: String?
        var sizeNote: String?
        var withoutLimitNote: String?
        var commitmentBand: DashboardMemory.Band?

        var configuredLabel: String {
            let percent: String? =
                if commitmentBand == .notMeasured {
                    DashboardCopy.sizeNotMeasured
                } else if let configured, configured.bytes >= 0, host > 0 {
                    ResourceDashboardFormat.percent(Double(configured.bytes) / Double(host))
                } else { nil }
            let value = configured.flatMap { $0.bytes >= 0 ? $0.memory : nil }
            if rootKnown {
                let parts = [value, percent].compactMap { $0 }
                return parts.isEmpty ? "—" : parts.joined(separator: ", ")
            }
            if commitmentBand == .notMeasured { return DashboardCopy.sizeNotMeasured }
            return percent.map { "\($0) of host" } ?? "—"
        }

        var headlineTitle: String {
            rootKnown ? "Memory held on this Mac by VMs" : "Memory configured for running VMs"
        }

        var headline: ResourceDashboardNumber {
            .hostMemory(rootKnown ? coveredHeld : configured, hostBytes: host)
        }

        var coveredHeld: ResourceDashboardValue? {
            guard rootKnown, let held else { return nil }
            return .init(bytes: held.bytes, partial: held.partial || !missing.isEmpty)
        }

        var heldUnavailable: String? {
            rootKnown ? nil : DashboardCopy.heldUnavailable
        }
    }

    static func idle(hostCores: Int, hostMemory: Int64, points: [ChartPoint] = []) -> Self {
        let zero = ResourceDashboardValue(bytes: 0)
        return .init(
            cpu: .init(hostCores: hostCores, used: 0, points: points, expectsStats: false),
            memory: .init(host: hostMemory, held: zero, used: zero, configured: zero))
    }

    var cpu: CPU
    var memory: Memory
}

struct ResourceDashboardDisk: Sendable {
    enum ItemID: Hashable {
        case explicit(String)
        case link(ResourceDashboardTarget)
        case name(String)
    }

    struct Item: Identifiable, Sendable {
        var name: String
        var bytes: Int64?
        var note: String?
        var target: ResourceDashboardTarget?
        var stableID: String?
        var sizeText: String { ResourceDashboardFormat.disk(bytes) }
        var id: ItemID {
            if let stableID { return .explicit(stableID) }
            if let target { return .link(target) }
            return .name(name)
        }
    }

    var measured: String?
    var total: Int64?
    var capacity: Int64?
    var free: Int64?
    var kinds: [Item] = []
    var breakdown: [Item] = []
    var largest: [Item] = []
    var showSummary = true
    var hasCompleteTotal = true
    var canReclaim = false
    var coverage = "Cluster disks are not counted"

    static let headlineTitle = "Disk used by ContainerStack"

    var headline: ResourceDashboardNumber {
        let parts = ResourceDashboardFormat.disk(total).split(separator: " ", maxSplits: 1)
        return .init(
            prefix: total.map { $0 >= 0 } == true ? (hasCompleteTotal ? "up to" : "reported") : nil,
            value: parts.first.map(String.init) ?? "—",
            suffix: parts.dropFirst().first.map(String.init))
    }

    var breakdownTitle: String { showSummary ? "By kind" : "Not in use" }

    var freeText: String? {
        guard let free, let capacity else { return nil }
        return "\(ResourceDashboardFormat.compactDisk(free)) free of \(ResourceDashboardFormat.compactDisk(capacity))"
    }
}

enum ResourceDashboardFormat {
    static func memory(_ bytes: Int64?) -> String {
        ByteSize.formattedMemory(bytes)
    }

    static func disk(_ bytes: Int64?) -> String {
        guard let bytes, bytes >= 0 else { return "—" }
        return ByteSize.formatted(bytes)
            .replacingOccurrences(of: #"\.0 (?=B|kB|MB)"#, with: " ", options: .regularExpression)
    }

    static func compactDisk(_ bytes: Int64) -> String {
        disk(bytes).replacingOccurrences(of: ".0 ", with: " ")
    }

    static func percent(_ fraction: Double) -> String {
        guard fraction.isFinite, fraction >= 0 else { return "—" }
        return String(format: "%.0f%%", fraction * 100)
    }

    static func rate(_ bytes: Int64) -> String {
        guard bytes >= 0 else { return "—" }
        return bytes == 0 ? "0" : "\(disk(bytes))/s"
    }
}

extension String {
    fileprivate var nilIfEmpty: String? { isEmpty ? nil : self }
}

struct ResourceDashboardRow: Identifiable, Sendable {
    enum Stats: Sendable {
        case measuring, failed, helper, unmatched, measured, notRunning
    }

    enum StopInstruction: Equatable, Sendable {
        case compose, removeNetwork
        case unavailable(networkID: String)

        var text: String {
            switch self {
            case .compose: "docker compose down also removes its containers"
            case .removeNetwork: "Remove the network"
            case .unavailable(let id): "Network unavailable · \(id)"
            }
        }
    }

    var id: String
    var name: String
    var subtitle: String?
    var subtitleIsImage = false
    var searchImage: String?
    var memberSearchImages: [String] = []
    var icon: Lucide?
    var target: ResourceDashboardTarget?
    var children: [Self] = []
    var expanded = false
    var canReadStats = true
    var stats: Stats = .measured
    var cpu: Double?
    var held: ResourceDashboardValue?
    var heldUnreadable = false
    var used: ResourceDashboardValue?
    var guestBar: DashboardMemory.GuestBar?
    var size: DashboardMemory.Size = .unknown
    var partialSize = false
    var network: ResourceDashboardValue?
    var networkUnmeasured = false
    var io: ResourceDashboardValue?
    var partialCPU = false
    var nearLimit = false
    var stop: StopInstruction?
    var contents: String?
    var disk: Int64?
    var otherVMs: [OtherVM] = []

    struct OtherVM: Identifiable, Sendable {
        var id: String
        var held: Int64?
    }

    static func namePrecedes(_ left: Self, _ right: Self) -> Bool {
        let order = left.name.localizedStandardCompare(right.name)
        return order == .orderedSame ? left.id < right.id : order == .orderedAscending
    }

    var displayedCPU: Double? { canReadStats && stats == .measured ? cpu : nil }
    var displayedGuestBar: DashboardMemory.GuestBar? { canReadStats && stats == .measured ? guestBar : nil }
    var displayedUsed: ResourceDashboardValue? { canReadStats && stats == .measured ? used : nil }
    var instruction: String? { stop?.text }
    var searchText: String {
        let labels = [name, subtitle, searchImage == subtitle ? nil : searchImage, contents, instruction]
            .compactMap { $0 }
        return (labels + memberSearchImages).joined(separator: " ")
    }

    var cpuText: String {
        guard canReadStats else { return "—" }
        return switch stats {
        case .measuring: DashboardCopy.measuring
        case .failed: "No data"
        case .helper, .notRunning: "—"
        case .unmatched: "Not measured"
        case .measured: cpu.map { (partialCPU ? "≥ " : "") + String(format: "%.2f", $0) } ?? DashboardCopy.measuring
        }
    }

    var heldText: String {
        guard let held else { return "—" }
        return held.shortPrefix + ResourceDashboardFormat.memory(held.bytes)
    }

    var memoryText: String {
        switch stats {
        case .helper: "— not reported"
        case .unmatched: "Size not known"
        default:
            "\(displayedUsed.map { $0.shortPrefix + ResourceDashboardFormat.memory($0.bytes) } ?? "—") / \(sizeText)"
        }
    }

    private var sizeText: String {
        switch size {
        case .known(let bytes): (partialSize ? "≥ " : "") + ResourceDashboardFormat.memory(bytes)
        case .withoutLimit: "No limit"
        case .unknown: "—"
        }
    }

    func transferText(_ column: ResourceDashboardColumns) -> String {
        guard canReadStats else { return "—" }
        let value = column == .io ? io : network
        if stats == .measured, let value { return value.shortPrefix + ResourceDashboardFormat.rate(value.bytes) }
        if column == .network, networkUnmeasured, cpu != nil { return "Not measured" }
        return "—"
    }

    func help(columns: [ResourceDashboardColumns]) -> String {
        var details = [name, subtitle, contents].compactMap { $0 }
        if columns.contains(.held), heldUnreadable { details.append("The process of this VM could not be read") }
        if nearLimit { details.append("Near memory limit") }
        if let instruction { details.append(instruction) }
        if canReadStats, !columns.contains(.io), columns.contains(.network), stats == .measured, let io {
            details.append("Disk I/O \(io.shortPrefix)\(ResourceDashboardFormat.rate(io.bytes))")
        }
        return details.joined(separator: ". ")
    }
}
