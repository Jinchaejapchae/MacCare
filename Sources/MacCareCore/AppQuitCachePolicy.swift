import Foundation

/// 앱 종료 이벤트(`didTerminateApplicationNotification`) 시
/// 해당 앱의 안전한 재생성 캐시 경로만 선별하는 순수 정책.
public enum AppQuitCachePolicy {
    /// 시스템·보안·MacCare 자신은 앱 종료 캐시 정리 대상에서 항상 제외한다.
    public static let protectedBundlePrefixes: [String] = [
        "com.apple.",
        "com.jinchaejapchae.",
        "com.1password.",
        "com.agilebits."
    ]

    /// 주요 브라우저/앱의 알려진 캐시 전용 경로 (로그인·북마크·설정은 절대 포함하지 않음).
    public static let knownVendorCacheSubpaths: [String: [String]] = [
        "com.google.chrome": ["Library/Caches/Google/Chrome"],
        "com.google.chrome.canary": ["Library/Caches/Google/Chrome Canary"],
        "company.thebrowser.browser": ["Library/Caches/Arc"],
        "com.brave.browser": ["Library/Caches/BraveSoftware/Brave-Browser"],
        "com.microsoft.edgemac": ["Library/Caches/Microsoft Edge"],
        "org.mozilla.firefox": ["Library/Caches/Firefox"],
        "com.operasoftware.opera": ["Library/Caches/com.operasoftware.Opera"]
    ]

    /// Chromium / Electron 앱의 Application Support 내 안전한 재생성 캐시 하위 폴더 이름만 허용.
    public static let safeAppSupportCacheLeafNames: [String] = [
        "Cache",
        "Code Cache",
        "GPUCache",
        "DawnGraphiteCache",
        "DawnWebGPUCache",
        "ShaderCache"
    ]

    public static func isEligibleApp(
        bundleID: String,
        appName: String,
        excluded: [String]
    ) -> Bool {
        let lowerBundle = bundleID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let lowerName = appName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !lowerBundle.isEmpty || !lowerName.isEmpty else { return false }

        for prefix in protectedBundlePrefixes where lowerBundle.hasPrefix(prefix) {
            return false
        }

        for raw in excluded {
            let needle = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard !needle.isEmpty else { continue }
            if !lowerBundle.isEmpty && (lowerBundle == needle || lowerBundle.contains(needle)) {
                return false
            }
            if !lowerName.isEmpty && (lowerName == needle || lowerName.contains(needle)) {
                return false
            }
        }
        return true
    }

    /// 종료된 앱에 대해 안전하게 휴지통으로 이동할 수 있는 캐시 전용 후보 경로 목록을 반환한다.
    public static func candidateCachePaths(
        bundleID: String,
        appName: String,
        homeDirectory: String,
        excluded: [String] = []
    ) -> [String] {
        guard isEligibleApp(bundleID: bundleID, appName: appName, excluded: excluded) else {
            return []
        }

        let trimmedBundle = bundleID.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedName = appName.trimmingCharacters(in: .whitespacesAndNewlines)
        let lowerBundle = trimmedBundle.lowercased()

        var rawPaths: [String] = []

        if isSafeSingleComponent(trimmedBundle) {
            rawPaths.append((homeDirectory as NSString).appendingPathComponent("Library/Caches/\(trimmedBundle)"))
            rawPaths.append((homeDirectory as NSString).appendingPathComponent("Library/Containers/\(trimmedBundle)/Data/Library/Caches"))
        }

        if let vendorPaths = knownVendorCacheSubpaths[lowerBundle] {
            for rel in vendorPaths {
                rawPaths.append((homeDirectory as NSString).appendingPathComponent(rel))
            }
        }

        let isExcludedSystemCacheName = CleanupCatalog.excludedSystemCacheNames.contains {
            $0.caseInsensitiveCompare(trimmedName) == .orderedSame
        }
        if isSafeSingleComponent(trimmedName) && !isExcludedSystemCacheName {
            rawPaths.append((homeDirectory as NSString).appendingPathComponent("Library/Caches/\(trimmedName)"))
            let appSupportBase = (homeDirectory as NSString).appendingPathComponent("Library/Application Support/\(trimmedName)")
            for leaf in safeAppSupportCacheLeafNames {
                rawPaths.append((appSupportBase as NSString).appendingPathComponent(leaf))
            }
        }

        var seen = Set<String>()
        var validated: [String] = []
        for path in rawPaths {
            let standardized = CleanupSafety.standardize(path)
            let key = standardized.lowercased()
            guard !seen.contains(key) else { continue }
            guard CleanupSafety.validateTrashTarget(path: standardized, homeDirectory: homeDirectory).isAllowed else {
                continue
            }
            seen.insert(key)
            validated.append(standardized)
        }
        return validated
    }

    private static func isSafeSingleComponent(_ value: String) -> Bool {
        guard !value.isEmpty, value != ".", value != ".." else { return false }
        return !value.contains("/") && !value.contains("\\") && !value.contains("\0")
    }
}
