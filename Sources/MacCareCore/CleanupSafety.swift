import Foundation

public enum CleanupSafety {
    /// macOS 핵심 프로세스 및 MacCare 자신은 종료하지 않는다.
    public static let protectedProcessNames: Set<String> = [
        "kernel_task",
        "launchd",
        "windowserver",
        "loginwindow",
        "finder",
        "dock",
        "systemuiserver",
        "controlcenter",
        "coreaudiod",
        "mds",
        "mds_stores",
        "usereventagent",
        "securityd",
        "trustd",
        "opendirectoryd",
        "configd",
        "notifyd",
        "distnoted",
        "cfprefsd",
        "logd",
        "diskarbitrationd",
        "fseventsd",
        "hidd",
        "powerd",
        "maccare"
    ]

    /// 어떤 경우에도 직접 삭제(휴지통 이동)해서는 안 되는 사용자/시스템 루트 폴더 이름.
    public static let protectedHomeChildren: Set<String> = [
        "Desktop",
        "Documents",
        "Downloads",
        "Movies",
        "Music",
        "Pictures",
        "Public",
        "Library",
        ".ssh",
        ".gnupg",
        ".aws",
        ".config",
        ".zshrc",
        ".zprofile",
        ".bashrc",
        ".gitconfig"
    ]

    public static let forbiddenSystemPrefixes: [String] = [
        "/System",
        "/usr",
        "/bin",
        "/sbin",
        "/etc",
        "/var/db",
        "/private/var/db",
        "/Library/Apple",
        "/Applications"
    ]

    public static func isProtectedProcess(
        pid: Int32,
        displayName: String,
        command: String,
        selfPID: Int32
    ) -> Bool {
        if pid <= 1 || pid == selfPID {
            return true
        }
        let lowerName = displayName.lowercased()
        if protectedProcessNames.contains(lowerName) {
            return true
        }
        let firstToken = command.split(separator: " ", maxSplits: 1).first.map(String.init) ?? command
        let base = (firstToken as NSString).lastPathComponent.lowercased()
        if protectedProcessNames.contains(base) {
            return true
        }
        if firstToken.hasPrefix("/System/Library/CoreServices/Finder.app") ||
            firstToken.hasPrefix("/System/Library/PrivateFrameworks/SkyLight.framework") {
            return true
        }
        return false
    }

    public static func classifyProcessTag(displayName: String, command: String) -> ProcessTag? {
        let haystack = "\(displayName) \(command)".lowercased()
        let aiTokens = [
            "ollama", "llama-server", "llama.cpp", "mlx", "lm studio", "lmstudio",
            "claude", "codex", "antigravity", "gemini", "cursor", "windsurf", "huggingface"
        ]
        if aiTokens.contains(where: { haystack.contains($0) }) {
            return .ai
        }
        let devTokens = [
            "node", "npm", "pnpm", "yarn", "python", "uvicorn", "swift", "xcode",
            "sourcekit", "docker", "colima", "orbstack", "postgres", "redis", "cargo", "rustc", "gopls"
        ]
        if devTokens.contains(where: { haystack.contains($0) }) {
            return .dev
        }
        let browserTokens = [
            "chrome", "safari", "firefox", "arc", "edge", "brave", "webkit", "chromium"
        ]
        if browserTokens.contains(where: { haystack.contains($0) }) {
            return .browser
        }
        if command.hasPrefix("/System/") || command.hasPrefix("/usr/libexec/") {
            return .system
        }
        return nil
    }

    public struct PathValidationResult: Equatable, Sendable {
        public let isAllowed: Bool
        public let reason: String

        public static let allowed = PathValidationResult(isAllowed: true, reason: "OK")
        public static func denied(_ reason: String) -> PathValidationResult {
            PathValidationResult(isAllowed: false, reason: reason)
        }
    }

    public static func validateTrashTarget(
        path: String,
        homeDirectory: String,
        resolvedPath: String? = nil
    ) -> PathValidationResult {
        guard !path.isEmpty else {
            return .denied("빈 경로입니다.")
        }

        let normalizedHome = standardize(homeDirectory)
        let candidate = standardize(resolvedPath ?? path)
        let original = standardize(path)

        guard normalizedHome.hasPrefix("/"), normalizedHome != "/" else {
            return .denied("홈 디렉토리 경로가 올바르지 않습니다.")
        }

        let lowerCandidate = candidate.lowercased()
        let lowerOriginal = original.lowercased()
        let lowerHome = normalizedHome.lowercased()

        if candidate == "/" || original == "/" {
            return .denied("루트 디렉토리는 이동할 수 없습니다.")
        }

        for prefix in forbiddenSystemPrefixes {
            let lowerPrefix = prefix.lowercased()
            if lowerCandidate == lowerPrefix || lowerCandidate.hasPrefix(lowerPrefix + "/") ||
                lowerOriginal == lowerPrefix || lowerOriginal.hasPrefix(lowerPrefix + "/") {
                return .denied("시스템 보호 경로입니다: \(prefix)")
            }
        }

        guard lowerCandidate.hasPrefix(lowerHome + "/") else {
            return .denied("홈 디렉토리 외부 경로는 안전을 위해 차단됩니다.")
        }

        guard lowerOriginal.hasPrefix(lowerHome + "/") else {
            return .denied("원본 경로가 홈 디렉토리 밖에 있습니다.")
        }

        let relative = String(candidate.dropFirst(normalizedHome.count + 1))
        let components = relative.split(separator: "/").map(String.init)
        let lowerComponents = components.map { $0.lowercased() }
        if components.isEmpty {
            return .denied("홈 디렉토리 자체는 이동할 수 없습니다.")
        }

        // ~/.Trash 자체는 휴지통 비우기 액션으로만 처리
        if lowerComponents == [".trash"] {
            return .denied("휴지통 폴더 자체는 이동할 수 없습니다.")
        }

        let lowerProtectedHome = Set(protectedHomeChildren.map { $0.lowercased() })
        // 최상위 보호 폴더 직접 삭제 차단 (예: ~/Documents, ~/Downloads, ~/.ssh)
        if components.count == 1 && lowerProtectedHome.contains(lowerComponents[0]) {
            return .denied("보호된 상위 폴더입니다: ~/\(components[0])")
        }

        // ~/Library/Caches 루트 자체, ~/Library/Keychains 하위 전체 차단
        if lowerComponents == ["library", "caches"] || lowerComponents == ["library", "logs"] {
            return .denied("상위 캐시/로그 폴더 전체는 이동할 수 없습니다: ~/\(relative)")
        }
        if lowerComponents.count >= 2 && lowerComponents[0] == "library" && lowerComponents[1] == "keychains" {
            return .denied("키체인 폴더는 건드리지 않습니다.")
        }

        // 보안 민감 폴더 하위 전체 차단
        let sensitiveRoots: Set<String> = [".ssh", ".gnupg", ".aws"]
        if sensitiveRoots.contains(lowerComponents[0]) {
            return .denied("보안 민감 폴더는 건드리지 않습니다: ~/\(components[0])")
        }

        // .git 폴더 보호
        if lowerComponents.contains(".git") {
            return .denied("Git 저장소 메타데이터(.git)는 삭제할 수 없습니다.")
        }

        return .allowed
    }

    public static func standardize(_ path: String) -> String {
        var result = (path as NSString).standardizingPath
        while result.count > 1 && result.hasSuffix("/") {
            result.removeLast()
        }
        return result
    }
}
