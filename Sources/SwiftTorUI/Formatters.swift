import Foundation

public enum TorFormat {
    private static let decimalUnits = ["B", "KB", "MB", "GB", "TB", "PB"]
    private static let binaryUnits = ["B", "KB", "MB", "GB", "TB", "PB"]

    public static func bytes(_ count: Int64) -> String {
        if count <= 0 { return "0 B" }
        if count < 1000 { return "\(count) B" }
        var value = Double(count)
        var unitIndex = 0
        while value >= 1000.0 && unitIndex < decimalUnits.count - 1 {
            value /= 1000.0
            unitIndex += 1
        }
        if value >= 100.0 || unitIndex == 1 && value >= 10.0 {
            return String(format: "%.0f %@", value, decimalUnits[unitIndex])
        } else if value >= 10.0 {
            return String(format: "%.1f %@", value, decimalUnits[unitIndex])
        }
        return String(format: "%.2f %@", value, decimalUnits[unitIndex])
    }

    public static func speed(_ bytesPerSec: Int64) -> String {
        if bytesPerSec <= 0 { return "0 KB/s" }
        if bytesPerSec < 1024 { return "\(bytesPerSec) B/s" }
        var value = Double(bytesPerSec)
        var unitIndex = 0
        while value >= 1024.0 && unitIndex < binaryUnits.count - 1 {
            value /= 1024.0
            unitIndex += 1
        }
        if value >= 100.0 || unitIndex == 1 && value >= 10.0 {
            return String(format: "%.0f %@/s", value, binaryUnits[unitIndex])
        } else if value >= 10.0 {
            return String(format: "%.1f %@/s", value, binaryUnits[unitIndex])
        }
        return String(format: "%.2f %@/s", value, binaryUnits[unitIndex])
    }

    public static func compactSpeed(_ bytesPerSec: Int64) -> String {
        if bytesPerSec < 1024 { return "\(max(0, bytesPerSec)) B/s" }
        let kb = Double(bytesPerSec) / 1024.0
        if kb < 1024 { return String(format: "%.0f K/s", kb) }
        let mb = kb / 1024.0
        if mb < 1024 { return String(format: "%.1f M/s", mb) }
        return String(format: "%.2f G/s", mb / 1024.0)
    }

    public static func eta(_ seconds: TimeInterval?) -> String {
        guard let seconds, seconds.isFinite, seconds >= 0 else { return "∞" }
        let total = Int(seconds)
        if total < 60 { return "\(total)s" }
        let mins = total / 60
        let secs = total % 60
        if mins < 60 { return "\(mins)m \(secs)s" }
        let hours = mins / 60
        let remMins = mins % 60
        if hours < 48 { return "\(hours)h \(remMins)m" }
        let days = hours / 24
        return "\(days)d \(hours % 24)h"
    }

    public static func ratio(_ value: Double) -> String {
        String(format: "%.2f", max(0, value))
    }

    public static func percent(_ value: Double) -> String {
        String(format: "%.1f%%", min(100, max(0, value * 100)))
    }
}
