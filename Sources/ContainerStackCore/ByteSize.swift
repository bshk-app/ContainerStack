import Foundation

public enum ByteSize {
    private static let units = ["B", "kB", "MB", "GB", "TB", "PB"]

    private static let memoryUnits = ["B", "KiB", "MiB", "GiB", "TiB", "PiB", "EiB"]

    public static func formatted(_ bytes: Int64?) -> String {
        formatted(bytes, base: 1000, units: units)
    }

    public static func formattedMemory(_ bytes: Int64?) -> String {
        formatted(bytes, base: 1024, units: memoryUnits)
    }

    private static func formatted(_ bytes: Int64?, base: Double, units: [String]) -> String {
        guard let bytes, bytes >= 0 else {
            return "—"
        }
        if Double(bytes) < base {
            return "\(bytes) B"
        }

        var value = Double(bytes)
        var unitIndex = 0
        while value >= base, unitIndex < units.count - 1 {
            value /= base
            unitIndex += 1
        }
        return String(format: "%.1f %@", value, units[unitIndex])
    }
}
