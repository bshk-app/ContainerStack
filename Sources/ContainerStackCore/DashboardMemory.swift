import Foundation

public enum DashboardMemory {
    public enum Size: Equatable, Sendable {
        case known(Int64)
        case withoutLimit
        case unknown

        init(limit: Int64?) {
            if let limit, limit > 0 { self = .known(limit) } else { self = .withoutLimit }
        }

        var bytes: Int64? {
            guard case .known(let value) = self, value > 0 else { return nil }
            return value
        }
    }

    public enum CacheBasis: Equatable, Sendable {
        case excludingFileCache
        case withFileCache

        public var header: String {
            switch self {
            case .excludingFileCache: "Used inside the VMs, excluding file cache"
            case .withFileCache: "Used inside the VMs, with file cache"
            }
        }

        public var accessibleColumn: String {
            switch self {
            case .excludingFileCache: "Memory used, excluding file cache / VM size"
            case .withFileCache: "Memory used, with file cache / VM size"
            }
        }
    }

    public struct Member: Sendable {
        public let usage: Int64?
        public let fileCache: Int64?
        public let size: Size

        public init(usage: Int64?, fileCache: Int64?, size: Size) {
            self.usage = usage.flatMap { $0 >= 0 ? $0 : nil }
            self.size = size
            if let usage = self.usage, let fileCache, (0...usage).contains(fileCache) {
                self.fileCache = fileCache
            } else {
                self.fileCache = nil
            }
        }

        public var measurement: Measurement { DashboardMemory.measure([self]) }

        public var isNearLimit: Bool {
            guard let usage, let fileCache, let size = size.bytes else { return false }
            return usage - fileCache >= size - size / 10
        }
    }

    public struct Measurement: Sendable {
        public let usedBytes: Int64?
        public let fileCacheBytes: Int64?
        public let labels: CacheBasis
        public let usageComplete: Bool
        public let bar: GuestBar?
    }

    public struct GuestBar: Equatable, Sendable {
        public let usedFraction: Double
        public let fileCacheFraction: Double
    }

    public struct HostBars: Sendable {
        public let held: Double?
        public let guest: GuestBar?
        public let configured: Double?
    }

    public enum Band: Equatable, Sendable {
        case within, approaching, high, notMeasured
    }

    public struct Commitment: Sendable {
        public let measured: MemoryCommitment
        public let unknownCount: Int
        public let band: Band
    }

    public static func measure(_ members: [Member]) -> Measurement {
        let known = members.filter { $0.usage != nil }
        let usage = sum(known.compactMap(\.usage))
        let file = known.compactMap(\.fileCache)
        let hasSplit = !known.isEmpty && file.count == known.count
        let used =
            hasSplit
            ? sum(
                known.compactMap { member in
                    guard let usage = member.usage, let cache = member.fileCache else { return nil }
                    return usage - cache
                }) : usage
        let matchingCoverage = members.allSatisfy { ($0.usage != nil) == ($0.size.bytes != nil) }
        let cache = hasSplit ? sum(file) : nil
        let capacity = matchingCoverage ? sum(known.compactMap(\.size.bytes)) : nil
        return Measurement(
            usedBytes: used, fileCacheBytes: cache,
            labels: hasSplit ? .excludingFileCache : .withFileCache,
            usageComplete: !members.isEmpty && known.count == members.count,
            bar: guestBar(used: used, fileCache: cache, capacity: capacity)
        )
    }

    public static func commitment(
        sizes: [Size], builderSizes: [Size] = [], hostBytes: Int64? = HostMemory.totalBytes()
    ) -> Commitment {
        let known = sizes.filter { $0 != .unknown }
        let knownBuilders = builderSizes.filter { $0 != .unknown }
        let unknownCount = sizes.count + builderSizes.count - known.count - knownBuilders.count
        let measured = MemoryCommitment.measure(
            limits: known.map(\.bytes), builderLimits: knownBuilders.map(\.bytes), hostBytes: hostBytes ?? 0
        )
        let band: Band
        switch (measured.fraction, measured.verdict, unknownCount) {
        case (.some, .exceeding, _): band = .high
        case (.some, .approaching, 0): band = .approaching
        case (.some, .within, 0): band = .within
        default: band = .notMeasured
        }
        return Commitment(measured: measured, unknownCount: unknownCount, band: band)
    }

    public static func hostBars(heldBytes: Int64?, guest: Measurement, commitment: Commitment) -> HostBars {
        let host = commitment.measured.hostBytes
        return HostBars(
            held: barFraction(bytes: heldBytes, capacity: host),
            guest: guestBar(used: guest.usedBytes, fileCache: guest.fileCacheBytes, capacity: host),
            configured: barFraction(bytes: commitment.measured.configuredBytes, capacity: host)
        )
    }

    private static func guestBar(used: Int64?, fileCache: Int64?, capacity: Int64?) -> GuestBar? {
        guard let used = barFraction(bytes: used, capacity: capacity) else { return nil }
        let cache = barFraction(bytes: fileCache, capacity: capacity) ?? 0
        return GuestBar(usedFraction: used, fileCacheFraction: min(cache, 1 - used))
    }

    public static func barFraction(bytes: Int64?, capacity: Int64?) -> Double? {
        guard let bytes, bytes >= 0, let capacity, capacity > 0 else { return nil }
        return min(1, Double(bytes) / Double(capacity))
    }

    private static func sum(_ values: [Int64]) -> Int64? {
        values.isEmpty ? nil : MemoryCommitment.sum(values)
    }
}
