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
}
