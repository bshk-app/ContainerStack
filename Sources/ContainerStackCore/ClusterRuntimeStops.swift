import Darwin
import Foundation

struct ClusterRuntimeStops: Sendable {
    let home: URL

    private var file: URL { home.appending(path: ".containerstack/cluster-runtime-stops.json") }

    func read() -> [String: Date] {
        guard let data = try? Data(contentsOf: file) else { return [:] }
        return (try? JSONDecoder().decode([String: Date].self, from: data)) ?? [:]
    }

    func record(_ clusters: [KubernetesCluster]) {
        guard !clusters.isEmpty else { return }
        update { records in
            for cluster in clusters { records[cluster.name] = cluster.creationDate }
        }
    }

    func clear(_ name: String) {
        update { $0[name] = nil }
    }

    private func update(_ change: (inout [String: Date]) -> Void) {
        // Atomic writes protect readers. A separate lock serializes app and CLI writers.
        let lock = open(file.appendingPathExtension("lock").path, O_CREAT | O_WRONLY | O_NOFOLLOW, 0o600)
        guard lock >= 0 else { return }
        defer { close(lock) }
        guard flock(lock, LOCK_EX) == 0 else { return }

        let previous = read()
        var records = previous
        change(&records)
        guard records != previous, let data = try? JSONEncoder().encode(records) else { return }
        try? data.write(to: file, options: .atomic)
    }
}
