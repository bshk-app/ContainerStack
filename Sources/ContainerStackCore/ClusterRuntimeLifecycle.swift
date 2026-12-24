import Foundation

public struct ClusterRuntimeLifecycle: Sendable {
    public struct Preflight: Sendable {
        public let question: String?
        public let recovery: ClusterRecovery?
        fileprivate let snapshot: Inventory?

        public static let empty = Self(question: nil, recovery: nil, snapshot: .empty)
        public static func inspect(question: String?, recovery: ClusterRecovery? = nil) -> Self {
            Self(question: question, recovery: recovery, snapshot: nil)
        }
    }

    public static let inventoryChanged = "Cluster inventory changed. Review the clusters and retry the restart."

    private let commands: ClusterCommands
    private let listNodes: @Sendable (Duration) async throws -> Set<String>
    private let now: @Sendable () -> ContinuousClock.Instant

    public init(
        commands: ClusterCommands,
        listNodes: @escaping @Sendable (Duration) async throws -> Set<String> = { _ in
            throw URLError(.resourceUnavailable)
        },
        now: @escaping @Sendable () -> ContinuousClock.Instant = { .now }
    ) {
        self.commands = commands
        self.listNodes = listNodes
        self.now = now
    }

    public init(containerPath: String, client: DockerAPIClient, home: URL, environment: [String: String]) {
        self.init(
            commands: ClusterCommands(containerPath: containerPath, home: home, environment: environment),
            listNodes: { timeout in
                Set(try await client.listClusterNodes(timeout: timeout).map(\.name))
            })
    }

    @MainActor
    public func preflight(isCurrent: () -> Bool = { true }) async -> Preflight {
        let budget = ClusterCommandBudget(end: now() + .seconds(30), now: now)
        guard let inventory = await inventory(budget, isCurrent: isCurrent) else { return .empty }
        switch inventory {
        case .empty:
            return .empty
        case .statusUnavailable:
            return Preflight(question: nil, recovery: nil, snapshot: inventory)
        case .unknown:
            return Preflight(
                question: "Cluster inventory unknown: running clusters may stop.", recovery: nil, snapshot: inventory)
        case .listed(let entries):
            guard !entries.isEmpty else { return Preflight(question: nil, recovery: nil, snapshot: inventory) }
            let warnings = entries.compactMap(\.warning)
            let ordinary = entries.filter { $0.risk == nil }.map(\.cluster)
            let candidates = ordinary.filter { $0.state == .running }
            let degraded = ordinary.filter { $0.state != .running }.map {
                "Cluster \($0.name) stops and stays stopped."
            }
            let question = warnings + degraded + ordinaryRestartWarnings(candidates.map(\.name))
            return Preflight(
                question: question.joined(separator: " "),
                recovery: candidates.isEmpty ? nil : ClusterRecovery(commands: commands, candidates: candidates),
                snapshot: inventory)
        }
    }

    private func ordinaryRestartWarnings(_ clusterNames: [String]) -> [String] {
        switch clusterNames.count {
        case 0: []
        case 1: ["Cluster \(clusterNames[0]) stops. You can choose whether to start it again after restart."]
        default:
            [
                "Clusters \(clusterNames.joined(separator: ", ")) stop. You can choose which to start again after restart."
            ]
        }
    }

    @MainActor
    public func stopClusters(
        preflight: Preflight = .inspect(question: nil),
        isCurrent: () -> Bool = { true },
        progress: (String) -> Void = { _ in }
    ) async -> [String]? {
        guard isCurrent() else { return nil }
        let budget = ClusterCommandBudget(end: now() + .seconds(120), now: now)
        let inventory: Inventory? =
            switch preflight.snapshot {
            case .empty: Inventory.empty
            case .statusUnavailable: Inventory.statusUnavailable
            default: await self.inventory(budget, isCurrent: isCurrent)
            }
        guard let inventory else { return nil }
        if let snapshot = preflight.snapshot, snapshot != inventory { return nil }
        switch inventory {
        case .empty: return []
        case .statusUnavailable, .unknown: return unknownInventoryResult(inventory)
        case .listed(let entries):
            return await stop(
                entries, budget: budget, recovery: preflight.recovery, isCurrent: isCurrent, progress: progress)
        }
    }

    @MainActor
    private func stop(
        _ entries: [Entry], budget: ClusterCommandBudget, recovery: ClusterRecovery?,
        isCurrent: () -> Bool, progress: (String) -> Void
    ) async -> [String]? {
        var lines: [String] = []
        var unconfirmedStops = Set(entries.map(\.cluster.name))
        defer {
            for name in unconfirmedStops { commands.clearStartEvidence(for: name) }
        }
        for entry in entries {
            let outcome: StopOutcome
            if budget.canLaunch {
                progress(entry.cluster.name)
                let expected = recovery?.candidate(for: entry.cluster)
                outcome = await stop(entry, budget: budget, expected: expected, isCurrent: isCurrent)
            } else {
                outcome = .leftToSystemStop
            }
            if outcome != .leftToSystemStop { unconfirmedStops.remove(entry.cluster.name) }
            guard isCurrent() else { return nil }
            if outcome == .stoppedInOrder, entry.risk == nil, entry.cluster.state == .running {
                recovery?.didStop(entry.cluster)
            }
            lines.append(entry.result(outcome))
        }
        return lines
    }

    fileprivate enum Inventory: Sendable, Equatable {
        case empty
        case statusUnavailable
        case unknown
        case listed([Entry])
    }

    @MainActor
    private func inventory(_ budget: ClusterCommandBudget, isCurrent: () -> Bool) async -> Inventory? {
        let status = try? await commands.launch(
            ["system", "status"], timeout: ProcessRunner.diagnosticTimeout,
            output: .captureSeparately, budget: budget, preparesKubeconfig: false)
        guard isCurrent() else { return nil }
        guard let status else { return .statusUnavailable }
        if RuntimeStatusParser.isStopped(status.output + "\n" + status.errorOutput) { return .empty }
        guard status.status == 0 else { return .statusUnavailable }

        let capability = try? await commands.clusterCommandCapability(budget: budget)
        guard isCurrent() else { return nil }
        if capability == .noClusterStart { return .empty }
        guard capability == .capable else { return .unknown }

        let clusters: [KubernetesCluster]
        do {
            let listing = try await commands.list(budget: budget)
            guard isCurrent() else { return nil }
            clusters = try KubernetesCluster.decodeList(Data(listing.utf8))
        } catch {
            return isCurrent() ? .unknown : nil
        }
        for cluster in clusters where cluster.state == .stopped {
            commands.clearStartEvidence(for: cluster.name)
        }
        let active = clusters.filter { $0.state != .stopped }.sorted {
            ($0.creationDate, $0.name) < ($1.creationDate, $1.name)
        }
        var entries: [Entry] = []
        for cluster in active {
            let risk = await risk(for: cluster, budget: budget)
            guard isCurrent() else { return nil }
            entries.append(Entry(cluster: cluster, risk: risk))
        }
        return .listed(entries)
    }

    private func unknownInventoryResult(_ inventory: Inventory) -> [String] {
        ClusterCommands.clearRuntimeStartEvidence(containerPath: commands.containerPath)
        if case .statusUnavailable = inventory {
            guard let kubeconfig = try? String(contentsOf: commands.managedKubeconfig, encoding: .utf8),
                KubeconfigCA.entries(of: "contexts", in: kubeconfig).contains(where: { $0["name"] != nil })
            else { return [] }
            return ["cluster inventory unknown: running clusters may have been stopped"]
        }
        return ["cluster inventory unknown"]
    }

    private func risk(for cluster: KubernetesCluster, budget: ClusterCommandBudget) async -> Risk? {
        if cluster.remove { return .removedOnStop }
        guard cluster.nodes.count > 1 else { return nil }
        guard budget.canLaunch,
            let probe = try? await commands.launch(
                ["exec", cluster.name, "cat", "/etc/kubernetes/kubeadm-config.yaml"],
                timeout: ProcessRunner.diagnosticTimeout,
                output: .captureSeparately,
                budget: budget),
            probe.status == 0, Self.hasStableEndpoint(in: probe.output)
        else { return .endpointUnproven }
        return nil
    }

    @MainActor
    private func stop(
        _ entry: Entry, budget: ClusterCommandBudget, expected: KubernetesCluster?, isCurrent: () -> Bool
    ) async -> StopOutcome {
        do {
            try await commands.stop(name: entry.cluster.name, budget: budget, expected: expected)
        } catch {
            return .leftToSystemStop
        }
        guard isCurrent() else { return .stoppedInOrder }
        if entry.risk == .removedOnStop, budget.remaining > .zero,
            let names = try? await listNodes(min(.seconds(5), budget.remaining)),
            !entry.cluster.nodes.isEmpty, entry.cluster.nodes.allSatisfy({ !names.contains($0.name) })
        {
            return .nodesRemoved
        }
        return .stoppedInOrder
    }

    fileprivate enum StopOutcome: String {
        case stoppedInOrder = "stopped in order"
        case leftToSystemStop = "left to system stop"
        case nodesRemoved = "nodes removed"
    }

    fileprivate enum Risk: Sendable {
        case removedOnStop, endpointUnproven
    }

    fileprivate struct Entry: Equatable, Sendable {
        let cluster: KubernetesCluster
        let risk: Risk?

        static func == (lhs: Self, rhs: Self) -> Bool {
            let previous = lhs.cluster
            let current = rhs.cluster
            return previous.name == current.name && previous.creationDate == current.creationDate
                && previous.nodes == current.nodes && previous.state == current.state
                && previous.remove == current.remove && lhs.risk == rhs.risk
        }

        var warning: String? {
            switch risk {
            case .removedOnStop: "Cluster \(cluster.name) was created with --rm: its nodes will be removed."
            case .endpointUnproven: "Cluster \(cluster.name) has more than one node and may not start again."
            case nil: nil
            }
        }

        func result(_ outcome: StopOutcome) -> String {
            let detail: String
            switch risk {
            case .removedOnStop where outcome != .nodesRemoved: detail = ". Created with --rm."
            case .endpointUnproven: detail = ". It has more than one node and may not start again."
            default: detail = ""
            }
            return "\(cluster.name): \(outcome.rawValue)\(detail)"
        }
    }

    private static func hasStableEndpoint(in yaml: String) -> Bool {
        var document: [Substring] = []
        for line in yaml.split(whereSeparator: \.isNewline) {
            let tokens = line.split(whereSeparator: \.isWhitespace)
            if !line.hasPrefix(" "), tokens.first == "---" || tokens.first == "..." {
                if documentProvesEndpoint(document) { return true }
                document.removeAll()
            } else if line.first?.isWhitespace == false, !line.hasPrefix("#") {
                document.append(line)
            }
        }
        return documentProvesEndpoint(document)
    }

    private static func documentProvesEndpoint(_ document: [Substring]) -> Bool {
        func value(_ key: String) -> String? {
            let matches = document.compactMap { line -> Substring? in
                guard let colon = line.firstIndex(of: ":"), line[..<colon] == key else { return nil }
                return line[line.index(after: colon)...]
            }
            guard matches.count == 1, let raw = matches.first else { return nil }
            let value = raw.trimmingCharacters(in: .whitespaces)
            if let quote = value.first, quote == "\"" || quote == "'",
                let end = value.dropFirst().firstIndex(of: quote)
            {
                return String(value[value.index(after: value.startIndex)..<end])
            }
            let unquoted = value.prefix { !$0.isWhitespace }
            guard let first = unquoted.first, !"#'\">|[{&*!".contains(first),
                unquoted != "~", unquoted.lowercased() != "null"
            else { return nil }
            return String(unquoted)
        }
        return value("kind") == "ClusterConfiguration" && value("controlPlaneEndpoint")?.isEmpty == false
    }
}
