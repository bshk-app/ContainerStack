import Foundation

public struct DashboardRates: Equatable, Sendable {
    public static var unavailable: Self { Self() }

    public var cpuCores: Double?
    public var rxBytesPerSecond: Double?
    public var txBytesPerSecond: Double?
    public var blockReadBytesPerSecond: Double?
    public var blockWriteBytesPerSecond: Double?

    public var networkBytesPerSecond: Double? {
        guard let rxBytesPerSecond, let txBytesPerSecond else { return nil }
        return rxBytesPerSecond + txBytesPerSecond
    }

    public var blockBytesPerSecond: Double? {
        guard let blockReadBytesPerSecond, let blockWriteBytesPerSecond else { return nil }
        return blockReadBytesPerSecond + blockWriteBytesPerSecond
    }
}

struct DashboardBaseline: Sendable {
    let read: Date
    let completed: ContinuousClock.Instant
    private var counters: DashboardCounters
    private(set) var isUsable = true

    init(stats: DashboardStats, completed: ContinuousClock.Instant) {
        read = stats.read
        self.completed = completed
        counters = stats.counters
    }

    mutating func rates(since previous: Self?, hostCPUCount: Int) -> DashboardRates {
        guard let previous else { return DashboardRates() }
        let elapsed = read.timeIntervalSince(previous.read)
        let local = (completed - previous.completed).secondsAsDouble
        guard elapsed > 0, local > 0 else {
            isUsable = false
            return DashboardRates()
        }
        guard abs(elapsed - local) <= 1 else { return DashboardRates() }

        let cpu = Self.delta(&counters.cpu, previous.counters.cpu).map { $0 / (elapsed * 1e9) }
        let cpuValid = cpu.map { $0 <= Double(hostCPUCount) } ?? true
        if !cpuValid { counters.cpu = nil }
        return DashboardRates(
            cpuCores: cpuValid ? cpu : nil,
            rxBytesPerSecond: Self.delta(&counters.rx, previous.counters.rx).map { $0 / elapsed },
            txBytesPerSecond: Self.delta(&counters.tx, previous.counters.tx).map { $0 / elapsed },
            blockReadBytesPerSecond: Self.delta(&counters.blockRead, previous.counters.blockRead).map { $0 / elapsed },
            blockWriteBytesPerSecond: Self.delta(&counters.blockWrite, previous.counters.blockWrite).map {
                $0 / elapsed
            }
        )
    }

    private static func delta(_ current: inout UInt64?, _ previous: UInt64?) -> Double? {
        guard let value = current, let previous else { return nil }
        guard value >= previous else {
            current = nil
            return nil
        }
        return Double(value - previous)
    }
}
