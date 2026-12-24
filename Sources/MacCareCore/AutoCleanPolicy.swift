import Foundation

public enum AutoCleanPolicy {
    /// 각 안전 개발자 캐시 규칙이 현재 작업 중일 때 보호할 프로세스 키워드 목록.
    public static let activeProcessKeywordsByRuleID: [String: [String]] = [
        "dev-homebrew": ["brew", "homebrew"],
        "dev-npm": ["node", "npm", "npx", "next", "vite", "webpack", "esbuild", "tsx"],
        "dev-yarn": ["node", "yarn", "next", "vite"],
        "dev-pip": ["python", "pip", "pip3", "pytest", "uvicorn", "poetry"],
        "dev-uv": ["python", "uv", "pytest", "uvicorn"],
        "dev-xcode-derived": ["xcode", "xcodebuild", "swift", "swiftc", "swift-frontend", "sourcekit-lsp", "lldb"],
        "dev-xcode-sim-cache": ["xcode", "simulator", "simctl", "xcodebuild"],
        "dev-cocoapods": ["xcode", "pod", "cocoapods"],
        "dev-spm": ["xcode", "swift", "swiftc", "swift-package", "sourcekit-lsp"],
        "dev-cargo": ["cargo", "rustc", "rust-analyzer"],
        "dev-go": ["go", "gopls", "dlv"]
    ]

    /// 자동 감지에서 허용되는 안전한 캐시 규칙만 반환한다.
    /// (앱 삭제 잔여물, AI 모델, node_modules, 다운로드, Docker, 일반 앱 캐시는 절대 자동 제안하지 않음)
    public static var autoSafeRules: [CleanupRule] {
        autoSafeRules(from: CleanupCatalog.rules)
    }

    /// 주어진 규칙 목록(예: Windows 카탈로그)에서 자동 감지 허용 규칙만 고른다. macOS와 같은 기준을 쓴다.
    public static func autoSafeRules(from rules: [CleanupRule]) -> [CleanupRule] {
        rules.filter {
            $0.category == .developerCaches && $0.risk == .safe && $0.recommendedSelected && !$0.enumerateChildren
        }
    }

    /// 현재 실행 중인 명령 줄 목록을 기반으로 작업 중인 rule ID 집합을 구한다.
    public static func activeRuleIDs(
        fromProcessCommands commands: [String],
        keywordsByRuleID: [String: [String]] = activeProcessKeywordsByRuleID
    ) -> Set<String> {
        let loweredCommands = commands.map { $0.lowercased() }
        var active = Set<String>()

        for (ruleID, keywords) in keywordsByRuleID {
            for cmd in loweredCommands {
                let firstToken = cmd.split(separator: " ", maxSplits: 1).first.map(String.init) ?? cmd
                let exeName = (firstToken as NSString).lastPathComponent
                if keywords.contains(where: { keyword in
                    exeName == keyword ||
                    exeName.hasPrefix(keyword + "-") ||
                    exeName.hasPrefix(keyword + ".") ||
                    (keyword == "go" && exeName == "go") ||
                    (keyword == "xcode" && cmd.contains("/xcode.app/")) ||
                    (keyword == "simulator" && cmd.contains("/simulator.app/"))
                }) {
                    active.insert(ruleID)
                    break
                }
            }
        }
        return active
    }

    /// 보류(snooze) 목록에서 쓰는 경로 키. macOS는 기존과 같고, Windows는 구분자·대소문자를 맞춘다.
    public static func snoozeKey(_ path: String) -> String {
        #if os(Windows)
        var key = path.replacingOccurrences(of: "/", with: "\\").lowercased()
        while key.count > 3 && key.hasSuffix("\\") {
            key.removeLast()
        }
        return key
        #else
        return CleanupSafety.standardize(path).lowercased()
        #endif
    }

    /// 자동 감지 CPU 보호 가드: 시스템이 바쁘거나 메모리 압력이 높으면 스캔 자체를 건너뛴다.
    public static func shouldRunBackgroundScan(
        currentCPUPercent: Double,
        memoryPressure: MemoryPressureLevel,
        settings: AppSettings
    ) -> (allowed: Bool, reason: String) {
        guard settings.autoMonitorEnabled else {
            return (false, "자동 감지가 꺼져 있습니다.")
        }
        if memoryPressure == .critical {
            return (false, "메모리 압력이 높아 감지를 잠시 건너뜁니다.")
        }
        if currentCPUPercent >= settings.autoMonitorMaxCPUPercent {
            return (false, "현재 CPU \(Formatters.compactPercent(currentCPUPercent)) 사용 중 — 작업 방해 방지로 건너뜀")
        }
        return (true, "저부하 대기 중")
    }

    /// 캐시 항목이 작업 유예 시간(예: 24시간) 이상 수정이 없었는지 검사한다.
    public static func isPastGracePeriod(
        lastModified: Date?,
        now: Date,
        graceHours: Int
    ) -> Bool {
        guard let lastModified else { return false }
        let graceSeconds = Double(max(1, graceHours)) * 3_600.0
        return now.timeIntervalSince(lastModified) >= graceSeconds
    }

    /// 디스크 사용률과 항목 크기·유형을 기준으로 정리 우선순위(P1/P2/P3)를 계산한다.
    public static func classifyPriority(
        for item: CleanupItem,
        diskUsedPercent: Double
    ) -> (priority: CleanupPriority, reason: String) {
        let mb = Double(item.sizeBytes) / 1_000_000.0

        // 안전 재생성 캐시
        if item.category == .developerCaches && item.risk == .safe {
            if mb >= 500 || (diskUsedPercent >= 80 && mb >= 150) {
                let reason = diskUsedPercent >= 80
                    ? "디스크 \(Formatters.compactPercent(diskUsedPercent)) 사용 · 안전 캐시"
                    : "500MB 이상 대용량 안전 캐시"
                return (.p1, reason)
            }
            if mb >= 100 || diskUsedPercent >= 85 {
                return (.p2, "비활성 상태의 안전한 개발 캐시")
            }
            return (.p3, "여유 시 정리 가능한 소규모 캐시")
        }

        // 수동 검토 항목 (앱 잔여물, AI 모델, node_modules, 다운로드, Docker)
        if item.category == .downloadsAndTrash && mb >= 500 {
            return (.p2, "용량이 큰 다운로드/설치 파일 (직접 확인)")
        }
        if item.category == .appLeftovers && mb >= 200 {
            return (.p2, "삭제된 앱의 대용량 잔여 파일 (직접 확인)")
        }
        if mb >= 1_000 {
            return (.p2, "1GB 이상 항목 (직접 확인 후 선택)")
        }
        return (.p3, "확인 필요 항목")
    }

    /// 자동 감지 결과를 필터링하고 우선순위(P1→P2→P3) · 크기(큰 순) · 오래된 순으로 정렬한다.
    public static func buildProposal(
        candidates: [CleanupItem],
        activeRuleIDs: Set<String>,
        snoozedPaths: [String: Date],
        now: Date,
        settings: AppSettings,
        diskUsedPercent: Double,
        allowedRuleIDs overrideAllowedRuleIDs: Set<String>? = nil
    ) -> [AutoCleanupCandidate] {
        let minBytes = UInt64(max(10, settings.autoMonitorMinSizeMB)) * 1_000_000
        let allowedRuleIDs = overrideAllowedRuleIDs ?? Set(autoSafeRules.map { $0.id })

        var output: [AutoCleanupCandidate] = []
        for item in candidates {
            guard item.category == .developerCaches, item.risk == .safe, item.action == .trashPath else {
                continue
            }
            let ruleID = item.id.split(separator: "::", maxSplits: 1).first.map(String.init) ?? ""
            guard allowedRuleIDs.contains(ruleID) else { continue }
            guard !activeRuleIDs.contains(ruleID) else { continue }
            guard item.sizeBytes >= minBytes else { continue }
            guard isPastGracePeriod(lastModified: item.lastModified, now: now, graceHours: settings.autoMonitorGraceHours) else {
                continue
            }

            let pathKey = snoozeKey(item.path)
            if let snoozeUntil = snoozedPaths[pathKey], snoozeUntil > now {
                continue
            }

            let (priority, reason) = classifyPriority(for: item, diskUsedPercent: diskUsedPercent)
            output.append(AutoCleanupCandidate(item: item, priority: priority, reason: reason))
        }

        return output.sorted { lhs, rhs in
            if lhs.priority != rhs.priority {
                return lhs.priority < rhs.priority
            }
            if lhs.item.sizeBytes != rhs.item.sizeBytes {
                return lhs.item.sizeBytes > rhs.item.sizeBytes
            }
            let lDate = lhs.item.lastModified ?? .distantFuture
            let rDate = rhs.item.lastModified ?? .distantFuture
            return lDate < rDate
        }
    }
}
