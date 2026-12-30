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
        let precision = bytes < 1 << 30 ? 1.0 : 10.0
        func rounded(_ value: Double) -> Double {
            (value * precision).rounded() / precision
        }

        let (value, unitIndex) = scaled(bytes, base: base, unitCount: memoryUnits.count) { rounded($0) == base }
        let displayValue = rounded(value)
        let format = displayValue == displayValue.rounded() ? "%.0f %@" : "%.1f %@"
        return String(format: format, displayValue, memoryUnits[unitIndex])
    }

    private static func formatted(_ bytes: Int64?, base: Double, units: [String]) -> String {
        guard let bytes, bytes >= 0 else {
            return "—"
        }
        if Double(bytes) < base {
            return "\(bytes) B"
        }

        let (value, unitIndex) = scaled(bytes, base: base, unitCount: units.count) { $0 >= base - 0.05 }
        return String(format: "%.1f %@", value, units[unitIndex])
    }

    private static func scaled(
        _ bytes: Int64, base: Double, unitCount: Int, roundsToNextUnit: (Double) -> Bool
    ) -> (Double, Int) {
        var value = Double(bytes)
        var unitIndex = 0
        while value >= base, unitIndex < unitCount - 1 {
            value /= base
            unitIndex += 1
        }
        if unitIndex + 1 < unitCount, roundsToNextUnit(value) {
            return (1, unitIndex + 1)
        }
        return (value, unitIndex)
    }
}
