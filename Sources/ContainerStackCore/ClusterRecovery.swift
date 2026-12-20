import Foundation

@MainActor
public final class ClusterRecovery {
    private let commands: ClusterCommands
    private let candidates: [KubernetesCluster]
    private var stopped: [KubernetesCluster] = []

    init(commands: ClusterCommands, candidates: [KubernetesCluster]) {
        self.commands = commands
        self.candidates = candidates
    }

    func candidate(for cluster: KubernetesCluster) -> KubernetesCluster? {
        candidates.first { $0.name == cluster.name }
    }

    func didStop(_ cluster: KubernetesCluster) {
        guard let original = candidate(for: cluster), original.creationDate == cluster.creationDate,
            !cluster.remove, cluster.state == .running
        else { return }
        stopped.append(cluster)
    }

    public private(set) var failed = false
    public private(set) var started: [String] = []
    public var names: [String] { stopped.map(\.name) }

    public func restore(
        selected: Set<String>, isCurrent: @escaping @MainActor @Sendable () -> Bool = { true },
        progress: (String) -> Void = { _ in }
    ) async -> [String] {
        let pending = stopped.filter { selected.contains($0.name) }
        stopped.removeAll()
        let budget = ClusterCommandBudget(end: .now + .seconds(600), now: { .now })
        var lines: [String] = []
        for cluster in pending {
            guard isCurrent(), !Task.isCancelled else { break }
            progress(cluster.name)
            do {
                let outcome = try await commands.restore(cluster, budget: budget, isCurrent: isCurrent)
                if outcome.started { started.append(cluster.name) }
                lines.append("\(cluster.name): \(outcome.message)")
            } catch {
                failed = true
                lines.append("\(cluster.name): restore failed. \(error)")
            }
        }
        return lines
    }
}

extension ClusterCommands {
    fileprivate func restore(
        _ previous: KubernetesCluster, budget: ClusterCommandBudget,
        isCurrent: @escaping @MainActor @Sendable () -> Bool
    ) async throws -> (message: String, started: Bool) {
        try await withMutationLock(budget: budget) {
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
            return ("started. Check API readiness in Doctor.", true)
        }
    }
}
