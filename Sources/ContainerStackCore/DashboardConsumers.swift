import Foundation

public struct DashboardHeldVM: Equatable, Sendable {
    public let bytes: UInt64?
    public let startIdentity: String?

    public init(bytes: UInt64?, startIdentity: String? = nil) {
        self.bytes = bytes
        self.startIdentity = startIdentity
    }
}

public struct DashboardConsumerMeasurement: Sendable {
    public let rates: DashboardRates
    public let memory: DashboardMemory.Member

    public init(rates: DashboardRates, memory: DashboardMemory.Member) {
        self.rates = rates
        self.memory = memory
    }
}

public struct DashboardConsumerMetrics: Sendable {
    public let cpuCores: Double?
    public let cpuComplete: Bool
    public let network: DashboardTransferTotal
    public let block: DashboardTransferTotal
    public let guest: DashboardMemory.Measurement
    public let configured: DashboardDiskSubtotal
    public let heldBytes: UInt64?
    public let heldComplete: Bool

    fileprivate init(_ members: [DashboardConsumerMember]) {
        let running = members.filter(\.running)
        let guestMembers = running.filter { $0.kind != .dnsHelper }
        let cpu = guestMembers.compactMap { $0.measurement?.rates.cpuCores }
        cpuCores = cpu.isEmpty ? nil : cpu.reduce(0, +)
        cpuComplete = !cpu.isEmpty && cpu.count == guestMembers.count
        network = DashboardTransferTotal(guestMembers.map { $0.measurement?.rates.networkBytesPerSecond })
        block = DashboardTransferTotal(guestMembers.map { $0.measurement?.rates.blockBytesPerSecond })
        guest = DashboardMemory.measure(
            guestMembers.map {
                $0.measurement?.memory ?? DashboardMemory.Member(usage: nil, fileCache: nil, size: .unknown)
            })
        configured = DashboardDiskSubtotal(guestMembers.map { $0.measurement?.memory.size.bytes })
        let held = running.compactMap(\.heldBytes)
        heldBytes = held.reduce(held.isEmpty ? nil : UInt64(0)) { sum, bytes in
            guard let sum else { return nil }
            let (total, overflow) = sum.addingReportingOverflow(bytes)
            return overflow ? nil : total
        }
        heldComplete = heldBytes != nil && held.count == running.count
    }
}

public enum DashboardConsumerKind: Equatable, Sendable {
    case standalone, compose, cluster, shared, buildx, appleBuilder, dnsHelper, identifying, other
}

private struct DashboardConsumerMember: Sendable {
    let kind: DashboardConsumerKind
    let running: Bool
    var heldBytes: UInt64?
    var measurement: DashboardConsumerMeasurement?
    var target: DashboardVM?
}

public struct DashboardConsumerRow: Identifiable, Sendable {
    public let id: String
    public let name: String
    public let image: String?
    public let kind: DashboardConsumerKind
    public let networkID: String?
    public let networkLabel: String?
    public let sessionCount: Int?
    public let containerCount: Int
    public let runningContainerCount: Int
    public let hasRunningHelper: Bool
    public let disk: DashboardDiskSubtotal
    public let metrics: DashboardConsumerMetrics
    public let children: [DashboardConsumerRow]
    fileprivate let members: [DashboardConsumerMember]

    public var diskBytes: Int64? { disk.bytes }
    public var runningVMCount: Int { members.count(where: \.running) }
    public var runningHelperCount: Int { members.count { $0.kind == .dnsHelper && $0.running } }

    fileprivate init(_ entry: DashboardConsumerEntry, children: [Self] = []) {
        id = entry.id
        name = entry.name
        image = entry.image
        kind = entry.kind
        networkID = entry.networkID
        networkLabel = entry.networkLabel
        sessionCount = entry.sessionCount
        containerCount = entry.containerCount + children.reduce(0) { $0 + $1.containerCount }
        runningContainerCount = entry.runningContainerCount + children.reduce(0) { $0 + $1.runningContainerCount }
        members = entry.members + children.flatMap(\.members)
        hasRunningHelper = members.contains { $0.kind == .dnsHelper && $0.running }
        disk = DashboardDiskSubtotal(entry.diskSizes)
        metrics = DashboardConsumerMetrics(members)
        self.children = children
    }

    private init(copy row: Self, children: [Self]) {
        id = row.id
        name = row.name
        image = row.image
        kind = row.kind
        networkID = row.networkID
        networkLabel = row.networkLabel
        sessionCount = row.sessionCount
        containerCount = row.containerCount
        runningContainerCount = row.runningContainerCount
        hasRunningHelper = row.hasRunningHelper
        disk = row.disk
        metrics = row.metrics
        members = row.members
        self.children = children
    }

    fileprivate func sortedChildren(by sort: DashboardConsumers.Sort) -> Self {
        Self(
            copy: self,
            children: children.sorted { left, right in
                if (left.kind == .dnsHelper) != (right.kind == .dnsHelper) { return right.kind == .dnsHelper }
                return sort.precedes(left, right)
            })
    }
}

private struct DashboardConsumerEntry {
    let id: String
    let name: String
    let kind: DashboardConsumerKind
    var image: String?
    var networkID: String?
    var networkLabel: String?
    var sessionCount: Int?
    var containerCount = 0
    var runningContainerCount = 0
    var diskSizes: [Int64?]?
    var members: [DashboardConsumerMember] = []
}

public struct DashboardConsumers: Sendable {
    public enum Sort: CaseIterable, Sendable {
        case cpu, held, memory

        fileprivate func precedes(_ left: DashboardConsumerRow, _ right: DashboardConsumerRow) -> Bool {
            if (left.kind == .other) != (right.kind == .other) { return right.kind == .other }
            return switch self {
            case .cpu: Self.compare(left.metrics.cpuCores, right.metrics.cpuCores, left, right)
            case .held: Self.compare(left.metrics.heldBytes, right.metrics.heldBytes, left, right)
            case .memory: Self.compare(left.metrics.guest.usedBytes, right.metrics.guest.usedBytes, left, right)
            }
        }

        fileprivate static func compare<Value: Comparable>(
            _ left: Value?, _ right: Value?, _ leftRow: DashboardConsumerRow, _ rightRow: DashboardConsumerRow
        ) -> Bool {
            switch (left, right) {
            case (.some(let lhs), .some(let rhs)) where lhs != rhs: lhs > rhs
            case (.some, .none): true
            case (.none, .some): false
            default: (leftRow.name, leftRow.id) < (rightRow.name, rightRow.id)
            }
        }
    }

    private let active: [DashboardConsumerRow]
    public let stopped: [DashboardConsumerRow]
    public let inventoryComplete: Bool
    public let metrics: DashboardConsumerMetrics
    public var heldBytes: UInt64? { metrics.heldBytes }
    public var cpuScale: Double? { active.compactMap(\.metrics.cpuCores).max() }
    public var runningVMCount: Int { active.reduce(0) { $0 + $1.runningVMCount } }
    public var runningHelperCount: Int { active.reduce(0) { $0 + $1.runningHelperCount } }
    public var targets: Set<DashboardVM> { Set(active.flatMap(\.members).compactMap(\.target)) }

    public init(
        containers: [DockerContainerSummary]?, networks: [DockerNetworkSummary]?,
        helpers: [DashboardHelperBundle]?, diskBytes: [String: Int64] = [:],
        clusters: [KubernetesCluster]? = [], clusterNodes: [DockerContainerSummary]? = [],
        appleBuilders: [DockerContainerSummary]? = [], measured: DashboardConsumerInputs = .init()
    ) {
        var builder = ConsumerBuilder(
            containers: containers ?? [], nodes: clusterNodes ?? [], appleBuilders: appleBuilders ?? [],
            disk: diskBytes, measured: measured)
        builder.addRegular()
        builder.addClusters(clusters ?? [])
        builder.addAppleBuilders()
        builder.addHelpers(helpers ?? [], networks: networks ?? [])
        builder.addOther()
        active = builder.active
        stopped = builder.stopped.sorted { Sort.compare($0.diskBytes, $1.diskBytes, $0, $1) }
        inventoryComplete =
            containers != nil && networks != nil && helpers != nil && clusters != nil
            && clusterNodes != nil && appleBuilders != nil && !builder.ambiguous
        metrics = DashboardConsumerMetrics(active.flatMap(\.members))
    }

    public func running(sortedBy sort: Sort) -> [DashboardConsumerRow] {
        active.sorted(by: sort.precedes).map { $0.sortedChildren(by: sort) }
    }
}

public struct DashboardConsumerInputs: Sendable {
    public let held: [String: DashboardHeldVM]
    public let guest: [DashboardVM: DashboardConsumerMeasurement]

    public init(held: [String: DashboardHeldVM] = [:], guest: [DashboardVM: DashboardConsumerMeasurement] = [:]) {
        self.held = held
        self.guest = guest
    }
}

private struct ConsumerBuilder {
    let regular: [DockerContainerSummary]
    let nodes: [DockerContainerSummary]
    let appleBuilders: [DockerContainerSummary]
    let disk: [String: Int64]
    let measured: DashboardConsumerInputs
    private var held: [String: DashboardHeldVM]
    private let names: [String: Set<String>]
    private let conflictingIDs: Set<String>
    private var stacks: [String: [DashboardConsumerRow]] = [:]
    private var helperStacks: [String: [DashboardConsumerRow]] = [:]
    private(set) var active: [DashboardConsumerRow] = []
    private(set) var stopped: [DashboardConsumerRow] = []
    private(set) var ambiguous = false

    init(
        containers: [DockerContainerSummary], nodes: [DockerContainerSummary], appleBuilders: [DockerContainerSummary],
        disk: [String: Int64], measured: DashboardConsumerInputs
    ) {
        let plugins = Set((nodes + appleBuilders).map(\.id))
        regular = Self.distinct(containers.filter { !plugins.contains($0.id) && DashboardDiskAccounting.isRegular($0) })
        self.nodes = Self.distinct(nodes)
        self.appleBuilders = Self.distinct(appleBuilders)
        self.disk = disk
        self.measured = measured
        held = measured.held
        let real = (containers + nodes + appleBuilders).filter { !$0.isSession }
        names = Dictionary(grouping: real, by: \.name).mapValues { Set($0.map(\.id)) }
        conflictingIDs = Set(
            Dictionary(grouping: real, by: \.id).compactMap { id, rows in
                Set(rows.map(\.name)).count > 1 ? id : nil
            })
    }

    mutating func addRegular() {
        for container in regular
        where DashboardDiskAccounting.isBuildx(container.name) && !container.isSharedContainer
            && !container.isSession
        {
            add(makeRow(container, kind: .buildx))
        }
        let grouped = ContainerGroup.grouped(
            regular.filter { $0.isSharedContainer || $0.isSession || !DashboardDiskAccounting.isBuildx($0.name) })
        for group in grouped {
            switch group.kind {
            case .shared(let parent):
                let count = group.containers.count(where: \.isRunning)
                add(makeRow(parent, kind: .shared, sessionCount: count))
            case .compose(let project):
                stacks[project] = group.containers.compactMap { makeRow($0, kind: .standalone) }
            case .standalone:
                for container in group.containers where !container.isSession {
                    add(makeRow(container, kind: .standalone))
                }
            }
        }
    }

    mutating func addClusters(_ clusters: [KubernetesCluster]) {
        let records = Dictionary(clusters.map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })
        let owners = Dictionary(grouping: records.values.flatMap { $0.nodes.map(\.name) }, by: { $0 })
        let byName = Dictionary(grouping: nodes, by: \.name)
        for cluster in records.values {
            let children = Set(cluster.nodes.map(\.name)).sorted().compactMap { name -> DashboardConsumerRow? in
                guard owners[name]?.count == 1, let summaries = byName[name], summaries.count == 1,
                    let node = summaries.first
                else {
                    if cluster.nodeStatuses.contains(where: { $0.name == name && $0.status == "running" }) {
                        ambiguous = true
                    }
                    return nil
                }
                return makeRow(node, kind: .cluster)
            }
            let entry = DashboardConsumerEntry(id: "cluster:\(cluster.name)", name: cluster.name, kind: .cluster)
            let row = DashboardConsumerRow(entry, children: children)
            if row.runningVMCount > 0 || cluster.nodeStatuses.contains(where: { $0.status == "running" }) {
                active.append(row)
            } else {
                stopped.append(row)
            }
        }
    }

    mutating func addAppleBuilders() {
        let nodeIDs = Set(nodes.map(\.id))
        for builder in appleBuilders where !builder.isSession && !nodeIDs.contains(builder.id) {
            add(makeRow(builder, kind: .appleBuilder))
        }
    }

    mutating func addHelpers(_ helpers: [DashboardHelperBundle], networks: [DockerNetworkSummary]) {
        let byID = Dictionary(networks.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var seen = Set<String>()
        for helper in helpers where names[helper.name] == nil && seen.insert(helper.name).inserted && helper.running {
            let bytes = held.removeValue(forKey: helper.name)?.bytes ?? helper.heldBytes
            let kind: DashboardConsumerKind = helper.metadata == nil ? .identifying : .dnsHelper
            let networkID = helper.metadata?.networkID
            let network = networkID.flatMap { byID[$0] }
            let owner = network?.labels?["com.docker.compose.project"].flatMap { $0.isEmpty ? nil : $0 }
            let member = DashboardConsumerMember(kind: kind, running: true, heldBytes: bytes)
            let name = Self.helperName(kind: kind, network: network, owner: owner)
            let entry = DashboardConsumerEntry(
                id: "helper:\(helper.name)", name: name, kind: kind, networkID: networkID,
                networkLabel: network?.name ?? networkID, members: [member])
            let row = DashboardConsumerRow(entry)
            if let owner {
                helperStacks[owner, default: []].append(row)
            } else {
                active.append(row)
            }
        }
        addStacks()
    }

    private static func helperName(
        kind: DashboardConsumerKind, network: DockerNetworkSummary?, owner: String?
    ) -> String {
        if kind == .identifying { return "Identifying VM" }
        return network != nil && owner == nil ? "Network · DNS helper" : "DNS helper"
    }

    mutating func addOther() {
        guard !held.isEmpty else { return }
        let members = held.values.map { DashboardConsumerMember(kind: .other, running: true, heldBytes: $0.bytes) }
        active.append(DashboardConsumerRow(.init(id: "other", name: "Other VMs", kind: .other, members: members)))
    }

    private mutating func addStacks() {
        for name in Set(stacks.keys).union(helperStacks.keys) {
            let containers = stacks[name] ?? []
            let helpers = helperStacks[name] ?? []
            let running = containers.filter { $0.runningVMCount > 0 }
            let sizes = containers.map(\.diskBytes)
            var entry = DashboardConsumerEntry(id: "compose:\(name)", name: name, kind: .compose, diskSizes: sizes)
            if !running.isEmpty || !helpers.isEmpty {
                entry.containerCount = containers.count - running.count
                active.append(DashboardConsumerRow(entry, children: running + helpers))
            }
            if running.isEmpty && !containers.isEmpty {
                entry.containerCount = 0
                entry.members = helpers.flatMap(\.members)
                stopped.append(DashboardConsumerRow(entry, children: containers))
            }
        }
    }

    private mutating func add(_ row: DashboardConsumerRow?) {
        guard let row else { return }
        if row.runningVMCount > 0 { active.append(row) } else { stopped.append(row) }
    }

    private mutating func makeRow(
        _ container: DockerContainerSummary, kind: DashboardConsumerKind, sessionCount: Int? = nil
    ) -> DashboardConsumerRow? {
        guard names[container.name]?.count == 1, !conflictingIDs.contains(container.id) else {
            ambiguous = true
            return nil
        }
        let running = container.isRunning
        var members: [DashboardConsumerMember] = []
        if running {
            let host = held.removeValue(forKey: container.name)
            let vm = DashboardVM(
                target: DashboardTarget(requestName: container.name, expectedDockerID: container.id),
                startIdentity: host?.startIdentity)
            members = [
                .init(kind: kind, running: true, heldBytes: host?.bytes, measurement: measured.guest[vm], target: vm)
            ]
        }
        let name = kind == .appleBuilder ? "Image builder" : container.sharedGroup ?? container.name
        let reportsDisk = kind != .cluster && kind != .appleBuilder
        let entry = DashboardConsumerEntry(
            id: "container:\(container.id)", name: name, kind: kind, image: container.image,
            sessionCount: sessionCount, containerCount: 1, runningContainerCount: running ? 1 : 0,
            diskSizes: reportsDisk ? [disk[container.id]] : nil, members: members)
        return DashboardConsumerRow(entry)
    }

    private static func distinct(_ rows: [DockerContainerSummary]) -> [DockerContainerSummary] {
        var seen = Set<String>()
        return rows.filter { seen.insert($0.id).inserted }
    }
}
