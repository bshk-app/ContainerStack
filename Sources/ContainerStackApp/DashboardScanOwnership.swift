import ContainerStackCore

struct DashboardScanOwnership {
    private enum Source { case containers, nodes, builders }

    private var knownTargets: [Source: Set<DashboardTarget>] = [:]
    private var knownNetworks: Set<String>?
    private var departedNames: [String: Int] = [:]
    private var departedNetworks: [String: Int] = [:]
    private(set) var revision = 0

    mutating func updateInventory(_ inventory: DashboardMetricsInventory, previous: DashboardMetricsInventory) {
        if let containers = inventory.containers, !inventory.failedLists.contains(.containers),
            knownTargets[.containers] == nil || containers != previous.containers
        {
            record(DashboardMetricsInventory(containers: containers), source: .containers)
        }
        if let clusters = inventory.clusters, let nodes = inventory.nodes,
            knownTargets[.nodes] == nil || clusters != previous.clusters || nodes != previous.nodes
        {
            record(DashboardMetricsInventory(clusters: clusters, nodes: nodes), source: .nodes)
        }
        if let networks = inventory.networks, !inventory.failedLists.contains(.networks),
            knownNetworks == nil || networks != previous.networks
        {
            let ids = Set(networks.map(\.id))
            for id in (knownNetworks ?? []).subtracting(ids) {
                revision += 1
                departedNetworks[id] = revision
            }
            knownNetworks = ids
        }
    }

    mutating func updateBuilders(_ builders: [DockerContainerSummary]?) {
        guard let builders else { return }
        record(DashboardMetricsInventory(), builders: builders, source: .builders)
    }

    private mutating func record(
        _ inventory: DashboardMetricsInventory, builders: [DockerContainerSummary]? = nil, source: Source
    ) {
        let targets = inventory.consumers(builders: builders, host: nil, diskBytes: [:], guest: [:]).targets
        let current = Set(targets.map(\.target))
        let previous = knownTargets.updateValue(current, forKey: source) ?? []
        for target in previous.subtracting(current) {
            revision += 1
            departedNames[target.requestName] = revision
        }
    }

    mutating func acceptScan(startedAt revision: Int) {
        departedNames = departedNames.filter { $0.value > revision }
        departedNetworks = departedNetworks.filter { $0.value > revision }
    }

    func filtering(_ host: DashboardHostMetrics) -> DashboardHostMetrics {
        guard !departedNames.isEmpty || !departedNetworks.isEmpty else { return host }
        let removedHelpers = Set(
            (host.helpers ?? []).compactMap { helper -> String? in
                guard let network = helper.metadata?.networkID, departedNetworks[network] != nil else { return nil }
                return helper.name
            })
        let hidden = Set(departedNames.keys).union(removedHelpers)
        return .init(
            root: host.root, held: host.held.filter { !hidden.contains($0.key) },
            helpers: host.helpers?.filter { !removedHelpers.contains($0.name) },
            complete: host.complete, missing: host.missing.filter { !hidden.contains($0) })
    }
}
