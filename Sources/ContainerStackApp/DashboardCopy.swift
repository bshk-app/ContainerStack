import ContainerStackCore

enum DashboardCopy {
    static let helperExplanation = "DNS helpers resolve container names and run until their network is removed."
    static let helperNote =
        helperExplanation + " For a stack, use docker compose down. It also removes its containers."

    static var idle: ResourceDashboardStrip {
        .init(
            title: "No VMs are running", detail: "No CPU is used, and no memory is held on this Mac.",
            icon: .circleCheck)
    }

    static func helpers(_ count: Int, held: ResourceDashboardValue?) -> ResourceDashboardStrip {
        let subject = count == 1 ? "1 DNS helper VM still" : "\(count) DNS helper VMs still"
        let verb = count == 1 ? "holds" : "hold"
        let predicate = held.map { "\(verb) \($0.memory) on this Mac." } ?? "have unavailable held memory."
        return .init(title: "No containers are running. \(subject) \(predicate)", icon: .info)
    }

    static func survivors(_ count: Int, held: ResourceDashboardValue) -> String {
        let subject = count == 1 ? "1 VM still runs and holds" : "\(count) VMs still run and hold"
        return "\(subject) \(held.memory) on this Mac. Their CPU use is not known."
    }

    static func vmCount(_ count: Int, helpers: Int) -> String {
        if count == 0 { return "" }
        if helpers == 0 { return count == 1 ? "1 VM" : "\(count) VMs" }
        if helpers == count { return count == 1 ? "1 VM, a DNS helper" : "\(count) VMs, all DNS helpers" }
        return "\(count) VMs, \(helpers) of them DNS helpers"
    }
    static func commitmentWarning(_ band: DashboardMemory.Band) -> String? {
        switch band {
        case .approaching: "VM sizes are above 50% of host memory. VMs that fill up can slow other apps."
        case .high: "VM sizes are above 80% of host memory. VMs that fill up can put this Mac under memory pressure."
        case .within, .notMeasured: nil
        }
    }

    static let sizeNotMeasured = "Not measured"
    static let helperCoverage = "DNS helpers: held memory only"
    static let helperSizeNote = "VM sizes and cstack doctor exclude each DNS helper’s 256 MB."
    static let heldUnavailable = "Memory held on this Mac is not available"
    static let diskUnavailable = "Disk sizes unavailable"
    static let stale = "Stale"
    static let updating = "Updating"
    static let memoryWithCacheLegend = "Memory used includes file cache"

    static func diskMeasurement(time: String?, status: String?) -> String {
        [time.map { "Measured at \($0)" } ?? diskUnavailable, status]
            .compactMap { $0 }.joined(separator: " · ")
    }

    static func stoppedSummary(hasRows: Bool) -> String {
        hasRows ? "" : "No stopped containers or clusters"
    }

    static func runningStack(containers total: Int, running: Int) -> String {
        if running == total { return "Stack · \(total) \(total == 1 ? "container" : "containers")" }
        return "Stack · \(running) of \(total) \(total == 1 ? "container" : "containers") running"
    }

    static func stoppedStack(count: Int, helperRuns: Bool) -> String {
        let containers = "\(count) \(count == 1 ? "container" : "containers")"
        return containers + (helperRuns ? ", DNS helper runs" : "")
    }
}
