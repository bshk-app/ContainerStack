import Foundation

@MainActor
public final class ClusterRecovery {
    private let commands: ClusterCommands
    private let candidates: [String: KubernetesCluster]
    private var stopped: [KubernetesCluster] = []

    init(commands: ClusterCommands, candidates: [KubernetesCluster]) {
        self.commands = commands
        self.candidates = Dictionary(candidates.map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })
    }

    func candidate(for cluster: KubernetesCluster) -> KubernetesCluster? {
        candidates[cluster.name]
    }

    func didStop(_ cluster: KubernetesCluster) {
        guard let original = candidate(for: cluster), original.creationDate == cluster.creationDate,
            !cluster.remove, cluster.state == .running
        else { return }
        stopped.append(cluster)
    }

    public struct Report: Sendable {
        public fileprivate(set) var lines: [String] = []
        public fileprivate(set) var diagnostics: [String] = []
        public var succeeded: Bool { diagnostics.isEmpty }
    }

    var checkAPI: @Sendable (KubernetesCluster, URL) async throws -> ClusterAPIReady.Result = { cluster, config in
        guard cluster.apiEndpoint != nil else { return .missingEndpoint }
        return try await ClusterAPIReady.wait(
            for: cluster, timing: .standard, clock: .init(ContinuousClock())
        ) { cluster, limit in
            await ClusterAPIReady.check(
                endpoint: cluster.apiEndpoint, context: cluster.name, kubeconfig: config, timeout: limit)
        }
    }

    public var names: [String] { stopped.map(\.name) }

    public func restore(
        selected: Set<String>, isCurrent: @escaping @MainActor @Sendable () -> Bool = { true },
        progress: (String) -> Void = { _ in }
    ) async -> Report {
        let pending = stopped.filter { selected.contains($0.name) }
        stopped.removeAll()
        let budget = ClusterCommandBudget(end: .now + .seconds(600), now: { .now })
        var report = Report()
        var started: [KubernetesCluster] = []
        for cluster in pending {
            guard isCurrent(), !Task.isCancelled else {
                report.diagnostics.append("Cluster recovery cancelled.")
                return report
            }
            progress(cluster.name)
            do {
                let outcome = try await commands.restore(cluster, budget: budget, isCurrent: isCurrent)
                if outcome.started { started.append(cluster) }
                report.lines.append("\(cluster.name): \(outcome.message)")
            } catch {
                report.diagnostics.append("\(cluster.name): restore failed. \(error)")
            }
        }
        guard isCurrent(), !Task.isCancelled else {
            report.diagnostics.append("Cluster recovery cancelled.")
            return report
        }
        if !started.isEmpty { report.diagnostics += await verify(started) }
        return report
    }

    private func verify(_ started: [KubernetesCluster]) async -> [String] {
        let current: [KubernetesCluster]
        do {
            current = try await KubernetesCluster.decodeList(Data(commands.list().utf8))
        } catch {
            return ["Could not verify restored clusters. \(error)"]
        }
        let check = checkAPI
        let config = commands.managedKubeconfig
        return await withTaskGroup(of: String?.self) { group in
            var issues: [String] = []
            for previous in started {
                let name = previous.name
                guard let cluster = current.first(where: { $0.name == name }),
                    cluster.creationDate == previous.creationDate, cluster.nodes == previous.nodes,
                    cluster.state == .running
                else {
                    issues.append("\(name): the restored cluster is missing, replaced or not running.")
                    continue
                }
                group.addTask {
                    do {
                        let result = try await check(cluster, config)
                        guard result != .ready else { return nil }
                        var message = "\(name): API not ready. \(result.detail ?? "Check Doctor.")"
                        if result == .connectionFailed, cluster.allNodesRunning {
                            message += " " + ClusterAPIReady.localNetworkHint
                        }
                        return message
                    } catch { return "\(name): API check failed. \(error)" }
                }
            }
            for await issue in group {
                if let issue { issues.append(issue) }
            }
            return issues.sorted()
        }
    }
}

extension ClusterCommands {
    fileprivate func restore(
        _ previous: KubernetesCluster, budget: ClusterCommandBudget,
        isCurrent: @escaping @MainActor @Sendable () -> Bool
    ) async throws -> (message: String, started: Bool) {
        try await withMutationLock(budget: budget, duringRestart: true) {
            let listing = try await list(budget: budget)
            let clusters = try KubernetesCluster.decodeList(Data(listing.utf8))
            guard let current = clusters.first(where: { $0.name == previous.name }),
                current.creationDate == previous.creationDate, !current.remove, current.nodes == previous.nodes
            else { return ("skipped because the cluster was removed or replaced.", false) }
            guard current.state == .stopped else { return ("skipped because the cluster is no longer stopped.", false) }
            guard userStops.read()[current.name] != current.creationDate else {
                return ("kept stopped by user request.", false)
            }
            try Task.checkCancellation()
            guard await isCurrent() else { throw CancellationError() }
            let result = try await launch(
                ["cluster", "start", "--name", current.name], timeout: .seconds(600),
                output: .captureSeparately, budget: budget)
            _ = try checkedOutput(result, subcommand: "start")
            recordClusterAction("start", name: current.name)
            return ("started.", true)
        }
    }
}
