import Foundation

public struct DashboardDiskCapacity: Sendable {
    public struct Space: Equatable, Sendable {
        public let total: Int64
        public let available: Int64

        public init(total: Int64, available: Int64) {
            self.total = max(0, total)
            self.available = min(self.total, max(0, available))
        }

        public func bar(reported: Int64?) -> Bar {
            let used = total - available
            let segment = reported.map { min(used, max(0, $0)) }
            return Bar(reported: segment, other: used - (segment ?? 0), available: available)
        }

    }

    public struct Bar: Equatable, Sendable {
        public let reported: Int64?
        public let other: Int64
        public let available: Int64
    }

    private var hasSnapshot = false
    private var fallback: URL?

    public init() {}

    public mutating func recordSnapshot(root: URL?) {
        hasSnapshot = true
        if let root { fallback = root }
    }

    public mutating func space(liveRoot: URL?, read: (URL) -> Space? = Self.read) -> Space? {
        if let liveRoot, let capacity = read(liveRoot) {
            if hasSnapshot { fallback = liveRoot }
            return capacity
        }
        guard let fallback, fallback != liveRoot else { return nil }
        return read(fallback)
    }

    public static func read(_ root: URL) -> Space? {
        guard
            let values = try? root.resourceValues(forKeys: [
                .isDirectoryKey, .volumeTotalCapacityKey, .volumeAvailableCapacityForImportantUsageKey,
                .volumeAvailableCapacityKey,
            ])
        else { return nil }
        return space(from: values.allValues)
    }

    static func space(from values: [URLResourceKey: Any]) -> Space? {
        let important = values[.volumeAvailableCapacityForImportantUsageKey] as? Int64
        let plain = (values[.volumeAvailableCapacityKey] as? Int).map(Int64.init)
        guard values[.isDirectoryKey] as? Bool == true,
            let total = values[.volumeTotalCapacityKey] as? Int, total > 0,
            let available = [important, plain].compactMap({ $0 }).filter({ $0 >= 0 }).max()
        else { return nil }
        return Space(total: Int64(total), available: available)
    }
}
