import Foundation

public struct DashboardDiskUsage: Decodable, Equatable, Sendable {
    public let layersSize: Int64?
    public let images: [DockerImageSummary]?
    public let containers: [DockerContainerSummary]?
    public let volumes: [DockerVolumeSummary]?

    enum CodingKeys: String, CodingKey {
        case layersSize = "LayersSize"
        case images = "Images"
        case containers = "Containers"
        case volumes = "Volumes"
    }
}

public struct DashboardDiskSubtotal: Equatable, Sendable {
    public let bytes: Int64?
    public let measured: Int
    public let expected: Int?

    public var complete: Bool { expected == measured && bytes != nil }

    init(_ sizes: [Int64?]?, scopeKnown: Bool = true) {
        let known = sizes?.compactMap { $0.flatMap { $0 >= 0 ? $0 : nil } } ?? []
        measured = known.count
        expected = scopeKnown ? sizes?.count : nil
        bytes = known.isEmpty && sizes?.isEmpty != true ? nil : Self.sum(known)
    }

    static func sum(_ values: [Int64]) -> Int64? {
        var total: Int64 = 0
        for value in values {
            let (next, overflow) = total.addingReportingOverflow(value)
            guard !overflow else { return nil }
            total = next
        }
        return total
    }
}

public struct DashboardDiskAccounting: Sendable {
    public enum ItemKind: String, Sendable { case container, volume, builder, builderState }

    public struct Item: Equatable, Sendable, Identifiable {

        public var id: String { "\(kind.rawValue):\(key)" }
        public let kind: ItemKind
        public let key: String
        public let name: String
        public let bytes: Int64?
    }

    public enum Exclusion: Hashable, Sendable { case cluster, appleBuilder, dnsHelper }

    public let images: DashboardDiskSubtotal
    public let containers: DashboardDiskSubtotal
    public let volumes: DashboardDiskSubtotal
    public let builders: DashboardDiskSubtotal
    public let stoppedContainers: DashboardDiskSubtotal
    public let unusedVolumes: DashboardDiskSubtotal
    public let buildersStopped: Bool?
    public let largest: [Item]
    public let containerBytes: [String: Int64]
    public let exclusions: Set<Exclusion>
    public let exclusionCoverageKnown: Bool

    public var reportedBytes: Int64? {
        let categories = [images, containers, volumes, builders]
        guard !categories.contains(where: { $0.bytes == nil && $0.measured > 0 }) else { return nil }
        let known = categories.compactMap(\.bytes)
        return known.isEmpty ? nil : DashboardDiskSubtotal.sum(known)
    }

    public var total: Int64? {
        let categories = [images, containers, volumes, builders]
        guard categories.allSatisfy(\.complete) else { return nil }
        return reportedBytes
    }

    public init(
        snapshot: DashboardDiskUsage, containers publishedContainers: [DockerContainerSummary]?,
        references: DashboardReferenceInventory? = nil, publishedVolumes: [DockerVolumeSummary]? = nil
    ) {
        let excludedNames = references?.helperNames ?? []
        let pluginIDs = Set(((references?.clusterNodes ?? []) + (references?.appleBuilders ?? [])).map(\.id))
        let containerItems = snapshot.containers.map {
            Self.containerItems($0, excludedNames: excludedNames, pluginIDs: pluginIDs)
        }
        let volumeItems = snapshot.volumes.map(Self.volumeItems)
        let regular = containerItems?.filter { $0.kind == .container }
        let builderContainers = containerItems?.filter { $0.kind == .builder }
        let regularVolumes = volumeItems?.filter { $0.kind == .volume }
        let builderVolumes = volumeItems?.filter { $0.kind == .builderState }
        let categories = Self.exclusions(references, snapshot: snapshot.containers ?? [])
        exclusions = categories.present
        exclusionCoverageKnown = categories.complete

        images = DashboardDiskSubtotal([snapshot.layersSize])
        containers = DashboardDiskSubtotal(regular?.map(\.bytes))
        volumes = DashboardDiskSubtotal(regularVolumes?.map(\.bytes))
        let builderSizes = (builderContainers ?? []) + (builderVolumes ?? [])
        builders = Self.builderSubtotal(builderSizes, complete: containerItems != nil && volumeItems != nil)

        let bytes = Dictionary(
            uniqueKeysWithValues: (containerItems ?? []).compactMap { item in
                item.bytes.map { (item.key, $0) }
            })
        containerBytes = bytes
        let live = publishedContainers?.filter { !$0.isSession && Self.isRegular($0) }
        let stopped = live?.filter { !$0.isRunning && $0.state != nil && !Self.isBuildx($0.name) }
        stoppedContainers = DashboardDiskSubtotal(stopped.map { Set($0.map(\.id)).map { bytes[$0] } })

        let listedBuilders = live?.filter { Self.isBuildx($0.name) } ?? []
        if listedBuilders.contains(where: \.isRunning) {
            buildersStopped = false
        } else {
            buildersStopped = !listedBuilders.isEmpty && listedBuilders.allSatisfy { $0.state != nil } ? true : nil
        }

        let volumeSizes = Dictionary(
            uniqueKeysWithValues: (regularVolumes ?? []).compactMap { item in
                item.bytes.map { (item.key, $0) }
            })
        unusedVolumes = DashboardDiskSubtotal(
            references?.unusedVolumes(publishedVolumes).map { names in
                names.filter { !Self.isBuildxState($0) }.map { volumeSizes[$0] }
            })
        largest = Array(
            ((containerItems ?? []) + (volumeItems ?? [])).filter { $0.bytes != nil }.sorted {
                if $0.bytes != $1.bytes { return ($0.bytes ?? 0) > ($1.bytes ?? 0) }
                return ($0.name, $0.id) < ($1.name, $1.id)
            }.prefix(6))
    }

    static func isBuildx(_ name: String) -> Bool {
        name.hasPrefix(String(BuilderIdleMonitor.buildxNamePrefix.dropFirst()))
    }

    static func isRegular(_ container: DockerContainerSummary) -> Bool {
        guard let plugin = container.labels?["com.apple.container.plugin"] else { return true }
        return plugin != "cluster" && plugin != "builder"
    }

    private static func isBuildxState(_ name: String) -> Bool {
        isBuildx(name) && name.hasSuffix("_state")
    }

    private static func containerItems(
        _ rows: [DockerContainerSummary], excludedNames: Set<String>, pluginIDs: Set<String>
    ) -> [Item] {
        let regular = rows.filter {
            isRegular($0) && !$0.isSession && !excludedNames.contains($0.name) && !pluginIDs.contains($0.id)
        }
        return Dictionary(grouping: regular, by: \.id).map { key, group in
            let name = group.map(\.name).min() ?? key
            return Item(
                kind: isBuildx(name) ? .builder : .container, key: key, name: name,
                bytes: uniqueSize(group.map(\.sizeRw)))
        }
    }

    private static func volumeItems(_ rows: [DockerVolumeSummary]) -> [Item] {
        Dictionary(grouping: rows, by: \.name).map { name, group in
            Item(
                kind: isBuildxState(name) ? .builderState : .volume, key: name, name: name,
                bytes: uniqueSize(group.map { $0.usageData?.size }))
        }
    }

    private static func uniqueSize(_ sizes: [Int64?]) -> Int64? {
        let known = Set(sizes.compactMap { $0 }.filter { $0 >= 0 })
        return known.count == 1 ? known.first : nil
    }

    private static func builderSubtotal(_ items: [Item], complete: Bool) -> DashboardDiskSubtotal {
        guard complete else {
            return DashboardDiskSubtotal(items.isEmpty ? nil : items.map(\.bytes), scopeKnown: false)
        }
        return DashboardDiskSubtotal(items.map(\.bytes))
    }

    private static func exclusions(
        _ inventory: DashboardReferenceInventory?, snapshot: [DockerContainerSummary]
    ) -> (present: Set<Exclusion>, complete: Bool) {
        let plugins = Set(snapshot.compactMap { $0.labels?["com.apple.container.plugin"] })
        var result: Set<Exclusion> = []
        if plugins.contains("cluster") || inventory?.clusterNodes?.isEmpty == false { result.insert(.cluster) }
        if plugins.contains("builder") || inventory?.appleBuilders?.isEmpty == false { result.insert(.appleBuilder) }
        if inventory?.helpers?.isEmpty == false { result.insert(.dnsHelper) }
        let complete =
            inventory?.clusterNodes != nil && inventory?.appleBuilders != nil && inventory?.helpersComplete == true
        return (result, complete)
    }
}
