import Foundation
import MacCareCore

/// macOS `CleanupSafety`의 Windows 판. 같은 원칙(홈 폴더 안만, 보호 폴더 차단, 휴지통 이동 기본)을
/// Windows 폴더 구조에 맞춰 적용한다.
public enum WinCleanupSafety {
    /// 종료하면 Windows가 멈추거나 로그아웃되는 핵심 프로세스와 MacCare 자신. (확장자 `.exe` 없이 소문자)
    public static let protectedProcessNames: Set<String> = [
        "system",
        "idle",
        "system idle process",
        "registry",
        "memory compression",
        "secure system",
        "smss",
        "csrss",
        "wininit",
        "winlogon",
        "services",
        "lsass",
        "lsaiso",
        "svchost",
        "explorer",
        "dwm",
        "fontdrvhost",
        "sihost",
        "ctfmon",
        "taskhostw",
        "runtimebroker",
        "spoolsv",
        "audiodg",
        "msmpeng",
        "nissrv",
        "securityhealthservice",
        "securityhealthsystray",
        "searchindexer",
        "searchhost",
        "startmenuexperiencehost",
        "shellexperiencehost",
        "textinputhost",
        "lockapp",
        "wudfhost",
        "dllhost",
        "conhost",
        "maccare"
    ]

    /// 홈 폴더 바로 아래에서 통째로 지우면 안 되는 폴더·파일 이름 (소문자 비교).
    public static let protectedHomeChildren: Set<String> = [
        "desktop",
        "documents",
        "downloads",
        "pictures",
        "music",
        "videos",
        "favorites",
        "contacts",
        "links",
        "saved games",
        "searches",
        "onedrive",
        "appdata",
        "3d objects",
        ".ssh",
        ".gnupg",
        ".aws",
        ".azure",
        ".config",
        ".gitconfig",
        ".cargo",
        ".rustup",
        ".nuget",
        ".gradle",
        ".m2",
        ".vscode",
        ".cache",
        ".docker",
        ".ollama",
        ".lmstudio",
        ".kube"
    ]

    /// 그 자체(폴더 전체)를 옮기면 안 되는 AppData 하위 경로 (홈 기준 상대 경로, 소문자).
    public static let protectedAppDataRoots: Set<String> = [
        "appdata\\local",
        "appdata\\roaming",
        "appdata\\locallow",
        "appdata\\local\\temp",
        "appdata\\local\\microsoft",
        "appdata\\local\\microsoft\\windows",
        "appdata\\local\\packages",
        "appdata\\local\\programs",
        "appdata\\local\\google",
        "appdata\\local\\google\\chrome",
        "appdata\\local\\google\\chrome\\user data",
        "appdata\\local\\microsoft\\edge",
        "appdata\\local\\microsoft\\edge\\user data",
        "appdata\\roaming\\microsoft",
        "appdata\\roaming\\microsoft\\windows"
    ]

    /// 하위 무엇이든 건드리면 안 되는 보안 민감 경로 (홈 기준 상대 경로 접두, 소문자).
    public static let sensitiveRelativePrefixes: [String] = [
        ".ssh",
        ".gnupg",
        ".aws",
        ".azure",
        ".kube",
        "appdata\\roaming\\microsoft\\credentials",
        "appdata\\roaming\\microsoft\\crypto",
        "appdata\\roaming\\microsoft\\protect",
        "appdata\\roaming\\microsoft\\systemcertificates",
        "appdata\\roaming\\microsoft\\vault",
        "appdata\\local\\microsoft\\credentials",
        "appdata\\local\\microsoft\\vault",
        "appdata\\local\\microsoft\\windows\\start menu",
        "appdata\\roaming\\microsoft\\windows\\start menu"
    ]

    /// 드라이브 기준 시스템 보호 폴더.
    public static let forbiddenSystemFolders: [String] = [
        "windows",
        "program files",
        "program files (x86)",
        "programdata",
        "$recycle.bin",
        "system volume information",
        "recovery",
        "boot",
        "perflogs"
    ]

    public static func processBaseName(_ exeOrPath: String) -> String {
        var base = WinPath.lastComponent(exeOrPath).lowercased()
        if base.hasSuffix(".exe") {
            base = String(base.dropLast(4))
        }
        return base
    }

    public static func isProtectedProcess(pid: UInt32, exeName: String, selfPID: UInt32) -> Bool {
        if pid == 0 || pid == 4 || pid == selfPID {
            return true
        }
        return protectedProcessNames.contains(processBaseName(exeName))
    }

    /// 맥과 같은 태그 기준(AI/DEV/WEB)을 쓰고, Windows 폴더에서 도는 시스템 프로그램은 SYS로 분류한다.
    public static func classifyProcessTag(exeName: String, imagePath: String) -> ProcessTag? {
        let base = processBaseName(exeName)
        if let tag = CleanupSafety.classifyProcessTag(displayName: base, command: base),
           tag != .system {
            return tag
        }
        let lowerPath = WinPath.normalize(imagePath).lowercased()
        if lowerPath.hasPrefix("c:\\windows\\") || protectedProcessNames.contains(base) {
            return .system
        }
        return nil
    }

    public static func validateTrashTarget(
        path: String,
        homeDirectory: String,
        resolvedPath: String? = nil
    ) -> CleanupSafety.PathValidationResult {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return .denied("빈 경로입니다.")
        }
        let home = WinPath.normalize(homeDirectory)
        guard home.count > 3, home.contains(":\\") else {
            return .denied("홈 폴더 경로가 올바르지 않습니다.")
        }

        let original = WinPath.normalize(trimmed)
        let candidate = WinPath.normalize(resolvedPath ?? trimmed)

        for value in [original, candidate] {
            if value.hasPrefix("\\\\") {
                return .denied("네트워크·장치 경로는 차단됩니다.")
            }
            if value.count <= 3 {
                return .denied("드라이브 루트는 이동할 수 없습니다.")
            }
            let lower = value.lowercased()
            for folder in forbiddenSystemFolders {
                let afterDrive = lower.dropFirst(3)
                if afterDrive == Substring(folder) || afterDrive.hasPrefix(folder + "\\") {
                    return .denied("시스템 보호 경로입니다: \(value.prefix(3))\(folder)")
                }
            }
        }

        guard let components = WinPath.relativeComponents(of: candidate, under: home) else {
            if WinPath.key(candidate) == WinPath.key(home) {
                return .denied("홈 폴더 자체는 이동할 수 없습니다.")
            }
            return .denied("홈 폴더 밖 경로는 안전을 위해 차단됩니다.")
        }
        guard WinPath.relativeComponents(of: original, under: home) != nil else {
            return .denied("원본 경로가 홈 폴더 밖에 있습니다.")
        }

        let lowerComponents = components.map { $0.lowercased() }
        let relativeKey = lowerComponents.joined(separator: "\\")

        if lowerComponents.count == 1 {
            let first = lowerComponents[0]
            if protectedHomeChildren.contains(first) || first.hasPrefix("onedrive - ") || first.hasPrefix("ntuser") {
                return .denied("보호된 상위 폴더입니다: ~\\\(components[0])")
            }
        }

        if protectedAppDataRoots.contains(relativeKey) {
            return .denied("상위 시스템 폴더 전체는 이동할 수 없습니다: ~\\\(components.joined(separator: "\\"))")
        }

        for prefix in sensitiveRelativePrefixes {
            if relativeKey == prefix || relativeKey.hasPrefix(prefix + "\\") {
                return .denied("보안 민감 폴더는 건드리지 않습니다: ~\\\(prefix)")
            }
        }

        if lowerComponents.contains(".git") {
            return .denied("Git 저장소 메타데이터(.git)는 삭제할 수 없습니다.")
        }

        return .allowed
    }
}
