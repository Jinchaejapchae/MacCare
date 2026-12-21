import Foundation

public struct InstalledAppRecord: Equatable, Hashable, Sendable {
    public let bundleID: String
    public let name: String

    public init(bundleID: String, name: String) {
        self.bundleID = bundleID.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        self.name = name.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

public enum LeftoverLocation: String, CaseIterable, Sendable {
    case applicationSupport = "Application Support"
    case caches = "Caches"
    case preferences = "Preferences"
    case logs = "Logs"
    case savedState = "Saved Application State"
    case webKit = "WebKit"
    case httpStorages = "HTTPStorages"
    case containers = "Containers"
    case groupContainers = "Group Containers"
    case launchAgents = "LaunchAgents"
    case applicationScripts = "Application Scripts"

    public var relativePath: String {
        "Library/\(rawValue)"
    }

    public var displayLabel: String {
        switch self {
        case .launchAgents: return "자동실행 에이전트(LaunchAgents)"
        case .savedState: return "저장된 창 상태"
        case .groupContainers: return "그룹 컨테이너"
        default: return rawValue
        }
    }

    public var minimumSizeBytes: UInt64 {
        switch self {
        case .launchAgents, .preferences:
            return 0
        case .savedState, .applicationScripts:
            return 10_000
        default:
            return 100_000
        }
    }
}

public enum AppLeftoversMatcher {
    private static let allowedTLDs: Set<String> = [
        "com", "org", "net", "io", "app", "me", "co", "dev", "ai", "gg", "so",
        "kr", "jp", "de", "fr", "uk", "nl", "ch", "se", "no", "fi", "it", "es",
        "tv", "cc", "xyz", "info", "edu", "gov", "cloud", "software", "studio",
        "tech", "tools", "work", "design", "im", "sh", "fm", "ly", "to", "us"
    ]

    /// 시스템/공용/개발 도구 등 삭제 여부를 단정하면 위험한 식별자 및 접두어.
    private static let protectedPrefixes: [String] = [
        "com.apple.",
        "group.com.apple.",
        "apple.",
        "com.jinchaejapchae.",
        "com.google.keystone",
        "com.google.softwareupdate",
        "com.microsoft.autoupdate",
        "com.microsoft.update",
        "org.swift.swiftpm",
        "org.sparkle-project.",
        "com.crashlytics.",
        "io.sentry.",
        "com.electron."
    ]

    /// 알려진 범용/시스템 정확한 이름 (대소문자 무시).
    private static let protectedExactIDs: Set<String> = [
        "com.apple",
        "group.apple",
        "com.google.chrome.framework",
        "com.google.updater",
        "com.github.github-desktop",
        "org.homebrew",
        "com.docker.docker",
        "com.openai",
        "com.anthropic",
        "maccare"
    ]

    /// 리버스 도메인 형식(예: `com.spotify.client`, `org.videolan.vlc`)에서
    /// `.plist`, `.savedState`, `.binarycookies`, `group.`, 10자리 Team ID 접두어 등을 정규화한다.
    public static func normalizeIdentifier(from entryName: String) -> String {
        var value = entryName.trimmingCharacters(in: .whitespacesAndNewlines)

        let suffixes = [".savedState", ".binarycookies", ".plist", ".plist.lockfile", ".ShipIt"]
        for suffix in suffixes {
            if value.lowercased().hasSuffix(suffix.lowercased()) {
                value = String(value.dropLast(suffix.count))
            }
        }

        // Apple Team ID 접두어 제거 (예: 2HCKV38DAK.group.com.vendor.app 또는 UB8T346G9K.com.vendor.app)
        if let range = value.range(of: #"^[A-Z0-9]{10}\."#, options: .regularExpression) {
            value = String(value[range.upperBound...])
        }

        value = value.lowercased()
        if value.hasPrefix("group.") {
            value = String(value.dropFirst("group.".count))
        }
        return value
    }

    /// 오탐 방지를 위해 최소 3세그먼트(`tld.vendor.product`)의 리버스 도메인 식별자만 잔여물 후보로 인정한다.
    public static func isLikelyReverseDNS(_ identifier: String) -> Bool {
        let lower = identifier.lowercased()
        let parts = lower.split(separator: ".").map(String.init)
        guard parts.count >= 3 else { return false }
        guard allowedTLDs.contains(parts[0]) else { return false }
        // 각 세그먼트는 공백 없이 영문/숫자/하이픈/언더스코어로만 구성
        let validPattern = #"^[a-z0-9][a-z0-9_-]*$"#
        for part in parts.prefix(3) {
            guard part.range(of: validPattern, options: .regularExpression) != nil else {
                return false
            }
        }
        return true
    }

    /// 설치된 앱이 없는 확실한 잔여물 후보인지 판별한다.
    public static func isOrphaned(
        entryName: String,
        installedApps: [InstalledAppRecord],
        runningBundleIDs: Set<String> = []
    ) -> Bool {
        let normalized = normalizeIdentifier(from: entryName)
        guard isLikelyReverseDNS(normalized) else { return false }

        if protectedExactIDs.contains(normalized) {
            return false
        }
        for prefix in protectedPrefixes where normalized.hasPrefix(prefix) {
            return false
        }

        // 실행 중인 앱 보호
        let lowerRunning = Set(runningBundleIDs.map { $0.lowercased() })
        for runningID in lowerRunning where !runningID.isEmpty {
            if matchesInstalled(candidateID: normalized, installedID: runningID) {
                return false
            }
        }

        // 설치된 앱 번들 ID 및 이름 매칭
        let candidateLast = normalized.split(separator: ".").last.map(String.init) ?? ""
        let candidateCompact = compactSlug(candidateLast)
        let candidateParts = normalized.split(separator: ".").map(String.init)
        let candidateVendor = candidateParts.count >= 2 ? compactSlug(candidateParts[1]) : ""

        for app in installedApps {
            if !app.bundleID.isEmpty && matchesInstalled(candidateID: normalized, installedID: app.bundleID) {
                return false
            }
            let appSlug = compactSlug(app.name)
            if appSlug.count >= 4 {
                if candidateCompact == appSlug {
                    return false
                }
                // 벤더와 앱 이름이 동일한 경우 (예: Notion.app -> notion.id 또는 com.notion.desktop)
                if candidateParts.count >= 3 && compactSlug(candidateParts[2]).hasPrefix(appSlug) {
                    return false
                }
                // 예: `Slack.app` vs `com.tinyspeck.slackmacgap`처럼 이름 슬러그가 product 세그먼트에 포함되는 경우 보수적 보호
                if candidateParts.count >= 3 && candidateCompact.contains(appSlug) {
                    return false
                }
                // 예: `Raycast.app` vs `com.raycast.macos.helper`
                if candidateVendor == appSlug {
                    return false
                }
            }
        }

        return true
    }

    private static func matchesInstalled(candidateID: String, installedID: String) -> Bool {
        if candidateID == installedID {
            return true
        }
        // 예: candidate `com.spotify.client.helper`, installed `com.spotify.client`
        if candidateID.hasPrefix(installedID + ".") || candidateID.hasPrefix(installedID + "-") {
            return true
        }
        // 예: candidate `com.spotify.client`, installed `com.spotify.client.app`
        if installedID.hasPrefix(candidateID + ".") {
            return true
        }
        // 헬퍼 접미어 제거 후 비교 (예: com.vendor.app.helper vs com.vendor.app)
        let baseCandidate = stripHelperSuffix(candidateID)
        let baseInstalled = stripHelperSuffix(installedID)
        if baseCandidate == baseInstalled {
            return true
        }
        // 같은 벤더의 3세그먼트 앱 접두어 일치 (예: com.vendor.app.launcher vs com.vendor.app.mac)
        let cParts = baseCandidate.split(separator: ".").map(String.init)
        let iParts = baseInstalled.split(separator: ".").map(String.init)
        if cParts.count >= 3 && iParts.count >= 3 &&
            cParts[0] == iParts[0] && cParts[1] == iParts[1] && cParts[2] == iParts[2] {
            return true
        }
        return false
    }

    private static func stripHelperSuffix(_ id: String) -> String {
        let helperSuffixes = [".helper", ".renderer", ".gpu", ".plugin", ".agent", ".daemon", ".loginitem", ".launchatlogin", ".xpc"]
        var value = id
        for suffix in helperSuffixes where value.hasSuffix(suffix) {
            value = String(value.dropLast(suffix.count))
        }
        return value
    }

    private static func compactSlug(_ raw: String) -> String {
        raw.lowercased().filter { $0.isLetter || $0.isNumber }
    }

    /// 표시용 앱 이름 추정 (예: `com.spotify.client` -> `spotify.client`).
    public static func displayLabel(for entryName: String, location: LeftoverLocation) -> String {
        let normalized = normalizeIdentifier(from: entryName)
        let parts = normalized.split(separator: ".").map(String.init)
        if parts.count >= 3 {
            let short = parts.dropFirst(1).joined(separator: ".")
            return "\(short) · \(location.displayLabel)"
        }
        return "\(entryName) · \(location.displayLabel)"
    }
}
