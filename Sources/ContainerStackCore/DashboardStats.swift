import Foundation

public struct DashboardTarget: Hashable, Sendable {
    public let requestName: String
    public let expectedDockerID: String

    public init(requestName: String, expectedDockerID: String) {
        self.requestName = requestName.hasPrefix("/") ? String(requestName.dropFirst()) : requestName
        self.expectedDockerID = expectedDockerID
    }
}

public struct DashboardVM: Hashable, Sendable {
    public let target: DashboardTarget
    public let startIdentity: String?

    public init(target: DashboardTarget, startIdentity: String? = nil) {
        self.target = target
        self.startIdentity = startIdentity
    }

    public static func resolvingStartIdentities(in observed: Set<Self>, previous: Set<Self>) -> Set<Self> {
        let known = Dictionary(grouping: previous.filter { $0.startIdentity != nil }, by: \.target)
        return Set(
            observed.map { vm in
                guard vm.startIdentity == nil, let matches = known[vm.target], matches.count == 1 else { return vm }
                return matches[0]
            })
    }

    public static func retainedValues<Value>(_ values: [Self: Value], for inventory: Set<Self>) -> [Self: Value] {
        let byTarget = Dictionary(grouping: inventory, by: \.target)
        return Dictionary(
            uniqueKeysWithValues: inventory.compactMap { vm in
                if let value = values[vm] { return (vm, value) }
                guard byTarget[vm.target]?.count == 1, let value = values[Self(target: vm.target)] else { return nil }
                return (vm, value)
            })
    }

}

struct DockerCumulativeCPU: Decodable, Sendable {
    let cpuUsage: DockerCumulativeCPUUsage?

    enum CodingKeys: String, CodingKey { case cpuUsage = "cpu_usage" }

    var total: UInt64? { cpuUsage?.totalUsage }
}

struct DockerCumulativeCPUUsage: Decodable, Sendable {
    let totalUsage: UInt64?

    enum CodingKeys: String, CodingKey { case totalUsage = "total_usage" }
}

public struct DashboardStats: Decodable, Sendable {
    public let id: String
    public let read: Date
    public let memoryUsage: Int64?
    public let fileCache: Int64?
    var counters: DashboardCounters

    init(id: String, read: Date, counters: DashboardCounters, memoryUsage: Int64?, fileCache: Int64? = nil) {
        self.id = id
        self.read = read
        self.counters = counters
        self.memoryUsage = memoryUsage
        self.fileCache = fileCache
    }

    public init(from decoder: any Decoder) throws {
        let root = try decoder.container(keyedBy: Key.self)
        id = try root.decode(String.self, forKey: .id)
        let timestamp = try root.decode(String.self, forKey: .read)
        guard let read = try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(timestamp) else {
            throw DecodingError.dataCorruptedError(forKey: .read, in: root, debugDescription: "Invalid stats timestamp")
        }
        self.read = read

        let cpu = try root.decodeIfPresent(DockerCumulativeCPU.self, forKey: .cpuStats)?.total
        let networks = try root.decodeIfPresent([String: DashboardNetworkCounters].self, forKey: .networks)?.values
        let block = try root.decodeIfPresent(BlockEntries.self, forKey: .blockIO)?.entries
        counters = DashboardCounters(
            cpu: cpu,
            rx: networks.flatMap { Self.sum($0.map(\.rxBytes)) },
            tx: networks.flatMap { Self.sum($0.map(\.txBytes)) },
            blockRead: block.flatMap { Self.sum($0.filter { $0.op.lowercased() == "read" }.map(\.value)) },
            blockWrite: block.flatMap { Self.sum($0.filter { $0.op.lowercased() == "write" }.map(\.value)) }
        )

        let memory = try root.decodeIfPresent(DashboardMemoryPayload.self, forKey: .memory)
        memoryUsage = memory?.usage.flatMap { $0 >= 0 ? $0 : nil }
        fileCache = memory?.file
    }

    private static func sum(_ values: [UInt64?]) -> UInt64? {
        guard !values.isEmpty else { return nil }
        var total: UInt64 = 0
        for value in values {
            guard let value else { return nil }
            let (sum, overflow) = total.addingReportingOverflow(value)
            guard !overflow else { return nil }
            total = sum
        }
        return total
    }

    private enum Key: String, CodingKey {
        case id, read, networks
        case cpuStats = "cpu_stats"
        case blockIO = "blkio_stats"
        case memory = "memory_stats"
    }
}

private struct BlockEntries: Decodable {
    let entries: [BlockEntry]?

    enum CodingKeys: String, CodingKey { case entries = "io_service_bytes_recursive" }
}

private struct BlockEntry: Decodable {
    let op: String
    let value: UInt64?
}

private struct DashboardNetworkCounters: Decodable {
    let rxBytes: UInt64?
    let txBytes: UInt64?

    enum CodingKeys: String, CodingKey {
        case rxBytes = "rx_bytes"
        case txBytes = "tx_bytes"
    }
}

private struct DashboardMemoryPayload: Decodable {
    let usage: Int64?
    let file: Int64?

    private enum Key: String, CodingKey { case usage, stats, file }

    init(from decoder: any Decoder) throws {
        let memory = try decoder.container(keyedBy: Key.self)
        usage = try memory.decodeIfPresent(Int64.self, forKey: .usage)
        let stats = try? memory.nestedContainer(keyedBy: Key.self, forKey: .stats)
        file = try? stats?.decodeIfPresent(Int64.self, forKey: .file)
    }
}

struct DashboardCounters: Sendable {
    var cpu: UInt64?
    var rx: UInt64?
    var tx: UInt64?
    var blockRead: UInt64?
    var blockWrite: UInt64?

    init(cpu: UInt64?, rx: UInt64?, tx: UInt64?, blockRead: UInt64?, blockWrite: UInt64?) {
        self.cpu = cpu == 0 ? nil : cpu
        self.rx = rx
        self.tx = tx
        self.blockRead = blockRead
        self.blockWrite = blockWrite
    }
}
