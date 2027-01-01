import ContainerStackCore

enum DashboardCopy {
    static let helperExplanation = "DNS helpers resolve container names and run until their network is removed."
    static let helperNote =
        helperExplanation + " For a stack, use docker compose down. It also removes its containers."

    static var idle: ResourceDashboardStrip {
        .init(
            title: "No VMs are running",
            detail:
                "Start a container, a stack or a cluster, and its row shows here with CPU, memory, network and disk use.",
            icon: .circleCheck)
    }

    static func helpers(_ count: Int, held: ResourceDashboardValue?) -> ResourceDashboardStrip {
        let subject = count == 1 ? "1 DNS helper VM still" : "\(count) DNS helper VMs still"
        let verb = count == 1 ? "holds" : "hold"
        let missing = count == 1 ? "has unavailable held memory." : "have unavailable held memory."
        let predicate = held.map { "\(verb) \($0.memory) on this Mac." } ?? missing
        return .init(
            title: "No containers are running. \(subject) \(predicate)",
            detail: helperExplanation + " Their CPU use is not reported.", icon: .info)
    }

    static func survivors(_ count: Int, held: ResourceDashboardValue) -> String {
        let subject = count == 1 ? "1 VM still runs and holds" : "\(count) VMs still run and hold"
        let pronoun = count == 1 ? "Its" : "Their"
        return "\(subject) \(held.memory) on this Mac. \(pronoun) CPU use is not known."
    }

    static func vmCount(_ count: Int, helpers: Int) -> String {
        if count == 0 { return "" }
        if helpers == 0 { return count == 1 ? "1 VM" : "\(count) VMs" }
        if helpers == count { return count == 1 ? "1 VM, a DNS helper" : "\(count) VMs, all DNS helpers" }
        if helpers == 1 { return "\(count) VMs, 1 of them a DNS helper" }
        return "\(count) VMs, \(helpers) of them DNS helpers"
    }
    static func commitmentWarning(_ band: DashboardMemory.Band) -> String? {
        switch band {
        case .approaching:
            let threshold = ResourceDashboardFormat.percent(MemoryCommitment.approachingFraction)
            return "VM sizes reach \(threshold) of host memory. VMs that fill up can slow other apps."
        case .high:
            let threshold = ResourceDashboardFormat.percent(MemoryCommitment.exceedingFraction)
            return
                "VM sizes reach \(threshold) of host memory. VMs that fill up can put this Mac under memory pressure."
        case .within, .notMeasured:
            return nil
        }
    }

    static let measuring = "Measuring"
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

    static func count(_ count: Int, of noun: String) -> String {
        "\(count) \(noun)\(count == 1 ? "" : "s")"
    }

    static func stoppedSummary(containers: Int, builders: Int, clusters: Int) -> String {
        [(containers, "container"), (builders, "builder"), (clusters, "cluster")]
            .filter { $0.0 > 0 }.map { count($0.0, of: $0.1) }.joined(separator: ", ")
    }

    static func stoppedKind(_ kind: DashboardConsumerKind) -> String? {
        switch kind {
        case .compose: "Stack"
        case .standalone, .shared: "Container"
        case .buildx, .appleBuilder: "Builder"
        case .cluster: "Cluster"
        case .dnsHelper, .identifying, .other: nil
        }
    }

    static func runningStack(containers total: Int, running: Int) -> String {
        let containers = count(total, of: "container")
        if running == total { return "Stack · \(containers)" }
        return "Stack · \(running) of \(containers) running"
    }

    static func stoppedStack(count total: Int, helperRuns: Bool) -> String {
        count(total, of: "container") + (helperRuns ? ", DNS helper runs" : "")
    }

    static func clusterContents(nodes: Int, version: String?) -> String {
        let nodes = count(nodes, of: "node")
        guard let version, !version.isEmpty else { return nodes }
        return "\(nodes) · \(version)"
    }

    static func runningCluster(nodes: Int) -> String {
        "Cluster · \(count(nodes, of: "node"))"
    }

    static func sharedVM(sessions: Int) -> String {
        "1 VM, \(count(sessions, of: "session"))"
    }

    static let runningBuilder = "held until it stops"

    static func otherVMs(_ total: Int) -> String {
        "\(count(total, of: "VM")) not in any list"
    }

    static func withoutLimit(_ total: Int) -> String? {
        guard total > 0 else { return nil }
        return "\(count(total, of: "VM")) without a limit \(total == 1 ? "is" : "are") not counted"
    }
}
