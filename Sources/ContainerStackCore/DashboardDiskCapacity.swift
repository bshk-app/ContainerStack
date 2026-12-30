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
            let values = try? readResourceValues(
                root,
                forKeys: [
                    .isDirectoryKey, .volumeTotalCapacityKey, .volumeAvailableCapacityForImportantUsageKey,
                    .volumeAvailableCapacityKey,
                ])
        else { return nil }
        return space(
            isDirectory: values.isDirectory, total: values.volumeTotalCapacity,
            important: values.volumeAvailableCapacityForImportantUsage, plain: values.volumeAvailableCapacity)
    }

    static func readResourceValues(_ root: URL, forKeys keys: Set<URLResourceKey>) throws -> URLResourceValues {
        guard root.isFileURL else { throw CocoaError(.fileReadUnsupportedScheme) }
        // A retained URL can cache filesystem values from an earlier scan.
        let fresh = URL(fileURLWithPath: root.path, isDirectory: root.hasDirectoryPath)
        return try fresh.resourceValues(forKeys: keys)
    }

    static func space(isDirectory: Bool?, total: Int?, important: Int64?, plain: Int?) -> Space? {
        guard isDirectory == true, let total, total > 0,
            let available = [important, plain.map(Int64.init)].compactMap({ $0 }).filter({ $0 >= 0 }).max()
        else { return nil }
        return Space(total: Int64(total), available: available)
    }
}
