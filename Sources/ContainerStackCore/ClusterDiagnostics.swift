import Foundation

public struct ClusterDiagnostics: Sendable {
    typealias Probe = @Sendable (KubernetesCluster, URL, Duration) async -> ClusterAPIReady.Result
    static let unsupportedSummary = "Kubernetes: not supported by this runtime"

    private let commands: ClusterCommands
    private let client: DockerAPIClient
    private let probe: Probe
    private let history: ClusterAPIHistory
    private let now: @Sendable () -> ContinuousClock.Instant

    public init(commands: ClusterCommands, client: DockerAPIClient) {
        self.init(commands: commands, client: client, history: .shared) { cluster, kubeconfig, timeout in
            await ClusterAPIReady.observe(
                endpoint: cluster.apiEndpoint, context: cluster.name, kubeconfig: kubeconfig, timeout: timeout)
        }
    }

    init(
        commands: ClusterCommands, client: DockerAPIClient, history: ClusterAPIHistory = .init(),
        now: @escaping @Sendable () -> ContinuousClock.Instant = { .now }, probe: @escaping Probe
    ) {
        self.commands = commands
        self.client = client
        self.probe = probe
        self.history = history
        self.now = now
    }

    func run(until deadline: ContinuousClock.Instant? = nil) async -> DiagnosticCheck {
        let started = now()
        let deadline = deadline ?? started + DiagnosticRunner.defaultBudget
        guard started < deadline else { return timedOut(started) }
        do {
            let capability = try await commands.capability()
            guard now() < deadline else { return timedOut(started) }
            switch capability {
            case .noClusterStart:
                return check(
                    .skipped, summary: Self.unsupportedSummary,
                    detail: capability.message(containerPath: commands.containerPath), started: started)
            case .probeUnavailable:
                return check(
                    .indeterminate, summary: "Kubernetes: could not check", detail: capability.description,
                    started: started)
            case .runtimeNotRunning:
                return check(.skipped, summary: "Kubernetes: runtime is not running", detail: nil, started: started)
            case .capable:
                break
            }
            let list = try await commands.list()
            let clusters = try KubernetesCluster.decodeList(Data(list.utf8))
            guard now() < deadline else { return timedOut(started) }
            return await measure(clusters, started: started, deadline: deadline)
        } catch {
            guard now() < deadline else { return timedOut(started) }
            return check(
                .failure, summary: "Kubernetes: could not read inventory",
                detail: String(describing: error), started: started)
        }
    }

    private func measure(
        _ clusters: [KubernetesCluster], started: ContinuousClock.Instant, deadline: ContinuousClock.Instant
    ) async -> DiagnosticCheck {
        guard !clusters.isEmpty else {
            return check(.ok, summary: "Kubernetes: no clusters", detail: nil, started: started)
        }
        let running = clusters.count { $0.state == .running }
        let summary = "Kubernetes: \(KubernetesCluster.countLabel(clusters.count)), \(running) running"

        let remaining = now().duration(to: deadline)
        guard remaining > .zero else { return timedOut(started) }
        let presentNodes = try? await Set(client.listClusterNodes(timeout: min(.seconds(5), remaining)).map(\.name))
        let kubeconfig = commands.managedKubeconfig
        let text = (try? String(contentsOf: kubeconfig, encoding: .utf8)) ?? ""
        let contexts = Set(KubeconfigCA.entries(of: "contexts", in: text).compactMap { $0["name"] })
        let userStops = commands.userStops.read()
        let results = await withTaskGroup(of: Observation?.self) { group in
            for cluster in clusters {
                group.addTask {
                    await observe(
                        cluster, nodes: presentNodes, hasContext: contexts.contains(cluster.name),
                        stoppedByUser: userStops[cluster.name] == cluster.creationDate, deadline: deadline)
                }
            }
            var observations: [Observation] = []
            for await observation in group {
                if let observation { observations.append(observation) }
            }
            return observations.sorted { $0.name < $1.name }
        }
        guard now() < deadline else { return timedOut(started) }
        var issues = results.flatMap(\.issues)
        let hasWarning = results.contains(where: \.hasWarning)
        let verdict: Verdict
        if presentNodes == nil {
            verdict = hasWarning ? .warning : .indeterminate
            issues.append("Cluster nodes could not be listed through the Docker bridge.")
        } else {
            verdict = hasWarning ? .warning : .ok
        }
        let detail = (results.map(\.detail) + issues).joined(separator: "\n")
        return check(verdict, summary: summary, detail: detail, started: started)
    }

    private struct Observation {
        let name: String
        let detail: String
        let issues: [String]
        let hasWarning: Bool
    }

    private func observe(
        _ cluster: KubernetesCluster, nodes: Set<String>?, hasContext: Bool,
        stoppedByUser: Bool, deadline: ContinuousClock.Instant
    ) async -> Observation? {
        let name = cluster.name
        var issues: [String] = []
        let missing = nodes.map { present in cluster.nodes.map(\.name).filter { !present.contains($0) } } ?? []
        let remaining = now().duration(to: deadline)
        guard remaining > .zero else { return nil }
        let status =
            cluster.state == .running
            ? await probe(cluster, commands.managedKubeconfig, min(.seconds(3), remaining)) : .notReady
        let observedAt = now()
        guard observedAt < deadline else { return nil }
        let connectionFailed = status == .connectionFailed && missing.isEmpty && cluster.allNodesRunning
        let persistent = history.record(
            connectionFailed ? status : .notReady,
            for: .init(endpoint: cluster.apiEndpoint, context: name, kubeconfig: commands.managedKubeconfig),
            at: observedAt)
        let detail = Self.clusterDetail(
            cluster, status: status, hasContext: hasContext, missingNodes: missing, stoppedByUser: stoppedByUser)
        if cluster.state == .stopped {
            return Observation(
                name: name, detail: detail, issues: [],
                hasWarning: !stoppedByUser || !missing.isEmpty || !hasContext)
        }
        if !missing.isEmpty {
            issues.append("\(name): Node missing: \(missing.joined(separator: ", "))")
        } else if cluster.state == .degraded {
            issues.append("\(name): Degraded")
        } else {
            if status != .ready {
                let reason = status.detail.map { ". \($0)" } ?? ""
                issues.append("\(name): API not ready\(reason)")
            }
            if connectionFailed {
                issues.append(
                    persistent || commands.sawSuccessfulStart(of: cluster)
                        ? ClusterAPIReady.localNetworkHint : Self.localNetworkPossibleCause)
            }
        }
        if !hasContext { issues.append("\(name): no context in the app kubeconfig") }
        return Observation(name: name, detail: detail, issues: issues, hasWarning: !issues.isEmpty)
    }

    static func clusterDetail(
        _ cluster: KubernetesCluster, status: ClusterAPIReady.Result, hasContext: Bool, missingNodes: [String] = [],
        stoppedByUser: Bool = false
    ) -> String {
        let nameAndState = "\(cluster.name): \(cluster.state.rawValue.capitalized)"
        let nodes = KubernetesCluster.nodeCountLabel(cluster.nodes.count)
        let context = hasContext ? "yes" : "no"
        let fields = "\(cluster.kubernetesVersion) · \(nodes) · kubeconfig context \(context)"
        if cluster.state == .stopped {
            let detail = "\(nameAndState) · \(fields)"
            if !missingNodes.isEmpty { return "\(detail). Node missing: \(missingNodes.joined(separator: ", "))." }
            if !stoppedByUser {
                return "\(detail). Start it in Kubernetes or with `cstack cluster start \(cluster.name)`."
            }
            return detail
        }
        let readiness = status == .ready ? "API ready" : "API not ready"
        return "\(nameAndState) · \(readiness) · \(fields)"
    }

    private static let localNetworkPossibleCause =
        "The API can still be starting if the cluster started in the last minute; else the runtime probably has "
        + "no Local Network permission. Allow container-runtime-linux in System Settings > Privacy & Security > Local Network."

    private func timedOut(_ started: ContinuousClock.Instant) -> DiagnosticCheck {
        check(
            .indeterminate, summary: "Kubernetes: could not check",
            detail: DiagnosticRunner.budgetExpired, started: started)
    }

    private func check(
        _ verdict: Verdict, summary: String, detail: String?, started: ContinuousClock.Instant
    ) -> DiagnosticCheck {
        DiagnosticCheck(
            id: .clusters, verdict: verdict, summary: summary, detail: detail, remedy: nil,
            duration: started.duration(to: now()))
    }
}
