import Foundation

public enum ByteSize {
    private static let units = ["B", "kB", "MB", "GB", "TB", "PB"]

    private static let memoryUnits = ["B", "KB", "MB", "GB", "TB", "PB", "EB"]

    public static func formatted(_ bytes: Int64?) -> String {
        formatted(bytes, base: 1000, units: units)
    }

    public static func formattedMemory(_ bytes: Int64?) -> String {
        guard let bytes, bytes >= 0 else {
            return "—"
        }

        let base = 1024.0
        let (value, unitIndex) = scaled(bytes, base: base, unitCount: memoryUnits.count)
        let precision = bytes < 1 << 30 ? 1.0 : 10.0
        let rounded = (value * precision).rounded() / precision
        if rounded == base, unitIndex + 1 < memoryUnits.count {
            return "1 \(memoryUnits[unitIndex + 1])"
        }

        let format = rounded == rounded.rounded() ? "%.0f %@" : "%.1f %@"
        return String(format: format, rounded, memoryUnits[unitIndex])
    }

    private static func formatted(_ bytes: Int64?, base: Double, units: [String]) -> String {
        guard let bytes, bytes >= 0 else {
            return "—"
        }
        if Double(bytes) < base {
            return "\(bytes) B"
        }

        let (value, unitIndex) = scaled(bytes, base: base, unitCount: units.count)
        return String(format: "%.1f %@", value, units[unitIndex])
    }

    private static func scaled(_ bytes: Int64, base: Double, unitCount: Int) -> (Double, Int) {
        var value = Double(bytes)
        var unitIndex = 0
        while value >= base, unitIndex < unitCount - 1 {
            value /= base
            unitIndex += 1
        }
        return (value, unitIndex)
    }
}
