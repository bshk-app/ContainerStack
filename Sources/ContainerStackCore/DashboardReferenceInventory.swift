import Foundation

public struct DashboardReferenceInventory: Sendable {
    public struct ImageCount: Equatable, Sendable {
        public let unused: Int
        public let total: Int
    }

    public let containers: [DockerContainerSummary]?
    public let clusterNodes: [DockerContainerSummary]?
    public let appleBuilders: [DockerContainerSummary]?
    public let helpers: [DashboardHelperMetadata]?
    public let helperNames: Set<String>
    public let helpersComplete: Bool

    public init(
        containers: [DockerContainerSummary]?, clusterNodes: [DockerContainerSummary]?,
        appleBuilders: [DockerContainerSummary]?, helpers: [DashboardHelperMetadata]?,
        helperNames: Set<String> = [], helpersComplete: Bool = true
    ) {
        self.containers = containers
        self.clusterNodes = clusterNodes
        self.appleBuilders = appleBuilders
        self.helpers = helpers
        self.helperNames = helperNames
        self.helpersComplete = helpersComplete && helpers != nil
    }

    public init(
        containers: [DockerContainerSummary]?, clusterNodes: [DockerContainerSummary]?,
        appleBuilders: [DockerContainerSummary]?, bundles: [DashboardHelperBundle]?
    ) {
        self.init(
            containers: containers, clusterNodes: clusterNodes, appleBuilders: appleBuilders,
            helpers: bundles?.compactMap(\.metadata),
            helperNames: Set(bundles?.filter { $0.metadata != nil }.map(\.name) ?? []),
            helpersComplete: bundles?.allSatisfy { $0.metadata != nil } == true)
    }

    private var completeContainers: [DockerContainerSummary]? {
        guard let containers, let clusterNodes, let appleBuilders else { return nil }
        return containers + clusterNodes + appleBuilders
    }

    public func unusedImages(_ images: [DockerImageSummary]?) -> ImageCount? {
        guard let images, let containers = completeContainers, let helpers, helpersComplete else { return nil }
        let index = ImageIndex(images)
        var used: Set<String> = []
        let references =
            containers.map { ($0.imageID, $0.image) }
            + helpers.map { ($0.imageDigest, $0.imageReference) }
        for (digest, reference) in references {
            guard let matches = index.resolve(digest: digest, reference: reference) else { return nil }
            used.formUnion(matches)
        }
        return ImageCount(unused: index.ids.count - used.count, total: index.ids.count)
    }

    public func unusedVolumes(_ volumes: [DockerVolumeSummary]?) -> Set<String>? {
        guard let volumes, let containers = completeContainers, helpersComplete else { return nil }
        var names = Set(volumes.map(\.name))
        for container in containers {
            guard let mounts = container.mounts else { return nil }
            for mount in mounts {
                guard let type = mount.type, !type.isEmpty else { return nil }
                guard type == "volume" else { continue }
                guard let name = mount.name, !name.isEmpty else { return nil }
                names.remove(name)
            }
        }
        return names
    }
}

private struct ImageIndex {
    let ids: Set<String>
    private var digests: [String: Set<String>] = [:]
    private var names: [String: Set<String>] = [:]

    init(_ images: [DockerImageSummary]) {
        ids = Set(images.map { $0.id.lowercased() })
        for image in images {
            let id = image.id.lowercased()
            for reference in image.repositoryDigests ?? [] {
                guard let digest = Self.digest(in: reference) else { continue }
                digests[digest, default: []].insert(id)
            }
            for reference in image.repositoryTags ?? [] where !reference.hasPrefix("<") {
                names[Self.canonical(reference), default: []].insert(id)
            }
        }
    }

    func resolve(digest: String?, reference: String?) -> Set<String>? {
        if let digest, !digest.isEmpty { return matches(digest.lowercased()) }
        guard let reference, !reference.isEmpty else { return nil }
        if let digest = Self.digest(in: reference) { return matches(digest) }
        guard let matches = names[Self.canonical(reference)], matches.count == 1 else { return nil }
        return matches
    }

    private func matches(_ digest: String) -> Set<String>? {
        if ids.contains(digest) { return [digest] }
        let aliases = digests[digest] ?? []
        return aliases.count <= 1 ? aliases : nil
    }

    private static func digest(in reference: String) -> String? {
        if reference.hasPrefix("sha256:") { return reference.lowercased() }
        return reference.split(separator: "@", maxSplits: 1).dropFirst().first.map { $0.lowercased() }
    }

    private static func canonical(_ reference: String) -> String {
        let parsed = DockerImageReference(reference)
        var path = parsed.name.lowercased()
        let parts = path.split(separator: "/", maxSplits: 1)
        if let registry = parts.first, parts.count == 2,
            registry.contains(".") || registry.contains(":") || registry == "localhost"
        {
            if registry == "index.docker.io" { path = "docker.io/\(parts[1])" }
        } else {
            path = "docker.io/\(path)"
        }
        if path.hasPrefix("docker.io/"), path.split(separator: "/").count == 2 {
            path = "docker.io/library/\(path.dropFirst("docker.io/".count))"
        }
        return "\(path):\(parsed.tag)"
    }
}
