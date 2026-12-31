import ContainerStackCore
import Foundation

struct DashboardMetricsInventory: Equatable {
    var containers: [DockerContainerSummary]?
    var networks: [DockerNetworkSummary]?
    var images: [DockerImageSummary]?
    var volumes: [DockerVolumeSummary]?
    var clusters: [KubernetesCluster]?
    var nodes: [DockerContainerSummary]?
    var failedLists: Set<RuntimeViewModel.DashboardList> = []

    var hasContainerListOutcome: Bool { containers != nil || failedLists.contains(.containers) }

    var forDiskCoverage: Self {
        var filtered = self
        if failedLists.contains(.containers) { filtered.containers = nil }
        if failedLists.contains(.volumes) { filtered.volumes = nil }
        if failedLists.contains(.images) { filtered.images = nil }
        return filtered
    }

    var nativeNames: Set<String> { Set(((containers ?? []) + (nodes ?? [])).map(\.name)) }

    func references(builders: [DockerContainerSummary]?, host: DashboardHostMetrics?) -> DashboardReferenceInventory {
        DashboardReferenceInventory(
            containers: containers, clusterNodes: nodes, appleBuilders: builders, bundles: host?.helpers)
    }

    func consumers(
        builders: [DockerContainerSummary]?, host: DashboardHostMetrics?, diskBytes: [String: Int64],
        guest: [DashboardVM: DashboardConsumerMeasurement]
    ) -> DashboardConsumers {
        DashboardConsumers(
            containers: containers, networks: networks, helpers: host?.helpers,
            diskBytes: diskBytes, clusters: clusters, clusterNodes: nodes, appleBuilders: builders,
            measured: .init(held: host?.held ?? [:], guest: guest))
    }
}

struct DashboardHostMetrics: Sendable {
    let root: URL
    let held: [String: DashboardHeldVM]
    let helpers: [DashboardHelperBundle]?
    let complete: Bool
    let missing: [String]

    static func scan(
        root: URL, regularNames: Set<String>, bundleReader: DashboardHelperBundleReader
    ) async -> Self? {
        let scan = await ProcessRunner.offCooperativePool { VMFootprintReader().scan(root: root.path) }
        guard let path = scan.root else { return nil }
        let canonical = URL(fileURLWithPath: path, isDirectory: true)
        let mapped = Self.heldMetrics(scan)
        let helpers = try? await bundleReader.inventory(root: canonical, regularNames: regularNames, live: mapped.held)
        return Self.project(scan, root: canonical, helpers: helpers)
    }

    static func project(_ scan: VMFootprintReader.Scan, root: URL, helpers: [DashboardHelperBundle]?) -> Self {
        let mapped = heldMetrics(scan)
        return .init(
            root: root, held: mapped.held, helpers: helpers,
            complete: scan.issues.isEmpty && !mapped.hasUnverified, missing: mapped.missing)
    }

    private static func heldMetrics(
        _ scan: VMFootprintReader.Scan
    ) -> (held: [String: DashboardHeldVM], missing: [String], hasUnverified: Bool) {
        let verified = scan.processes.compactMap { process -> String? in
            guard case .verified(let name) = process.owner else { return nil }
            return name
        }
        let owners = Dictionary(grouping: verified, by: { $0 })
        var held: [String: DashboardHeldVM] = [:]
        var missing: [String] = []
        var hasUnverified = false
        for process in scan.processes {
            let identity = process.identity
            let name: String
            switch process.owner {
            case .verified(let id) where owners[id]?.count == 1: name = id
            case .verified, .unmatched, .ambiguous: name = "PID \(identity.pid)"
            case .unverified:
                hasUnverified = true
                continue
            }
            let bytes = process.footprint.flatMap { try? $0.get() }
            if bytes == nil { missing.append(name) }
            held[name] = DashboardHeldVM(
                bytes: bytes, startIdentity: "\(identity.pid):\(identity.startSeconds).\(identity.startMicroseconds)")
        }
        return (held, missing.sorted(), hasUnverified)
    }
}
