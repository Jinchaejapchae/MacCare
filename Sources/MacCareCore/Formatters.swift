import Foundation

public enum Formatters {
    public static func bytes(_ value: UInt64) -> String {
        let units = ["B", "KB", "MB", "GB", "TB"]
        var size = Double(value)
        var unitIndex = 0
        while size >= 1000.0 && unitIndex < units.count - 1 {
            size /= 1000.0
            unitIndex += 1
        }
        if unitIndex == 0 {
            return "\(Int(size)) B"
        }
        if size >= 100 {
            return String(format: "%.0f %@", size, units[unitIndex])
        }
        if size >= 10 {
            return String(format: "%.1f %@", size, units[unitIndex])
        }
        return String(format: "%.2f %@", size, units[unitIndex])
    }

    public static func memoryGB(_ value: UInt64) -> String {
        let gib = Double(value) / 1_073_741_824.0
        if gib >= 10 {
            return String(format: "%.1f GB", gib)
        }
        return String(format: "%.2f GB", gib)
    }

    public static func percent(_ value: Double) -> String {
        let clamped = min(999, max(0, value))
        if clamped >= 100 {
            return String(format: "%.0f%%", clamped)
        }
        return String(format: "%.1f%%", clamped)
    }

    public static func compactPercent(_ value: Double) -> String {
        let clamped = min(100, max(0, value))
        return String(format: "%.0f%%", clamped)
    }

    public static func uptime(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds))
        let days = total / 86_400
        let hours = (total % 86_400) / 3_600
        let minutes = (total % 3_600) / 60
        if days > 0 {
            return "\(days)일 \(hours)시간"
        }
        if hours > 0 {
            return "\(hours)시간 \(minutes)분"
        }
        return "\(minutes)분"
    }

    public static func shortPath(_ path: String, homeDirectory: String) -> String {
        let normalizedHome = homeDirectory.hasSuffix("/") ? String(homeDirectory.dropLast()) : homeDirectory
        if path == normalizedHome {
            return "~"
        }
        if path.hasPrefix(normalizedHome + "/") {
            return "~" + path.dropFirst(normalizedHome.count)
        }
        return path
    }

    public static func daysAgo(_ date: Date?, relativeTo now: Date = Date()) -> String {
        guard let date else { return "알 수 없음" }
        let seconds = now.timeIntervalSince(date)
        if seconds < 3_600 {
            return "방금 전"
        }
        if seconds < 86_400 {
            let hours = Int(seconds / 3_600)
            return "\(hours)시간 전"
        }
        let days = Int(seconds / 86_400)
        if days < 365 {
            return "\(days)일 전"
        }
        let years = days / 365
        return "\(years)년 전"
    }

    public static func menuBarText(
        style: MenuBarDisplayStyle,
        cpuPercent: Double,
        memoryPercent: Double
    ) -> String {
        switch style {
        case .both:
            return "C \(compactPercent(cpuPercent)) · R \(compactPercent(memoryPercent))"
        case .cpuOnly:
            return "CPU \(compactPercent(cpuPercent))"
        case .ramOnly:
            return "RAM \(compactPercent(memoryPercent))"
        case .iconOnly:
            return ""
        }
    }
}
