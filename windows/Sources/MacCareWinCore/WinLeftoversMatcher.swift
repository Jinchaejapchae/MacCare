import Foundation

/// 맥의 "앱 삭제 잔여물"에 해당하는 Windows 판.
/// `%LOCALAPPDATA%`·`%APPDATA%` 바로 아래의 앱 폴더 중, 설치 목록·실행 중 프로그램 어디에도
/// 이름이 안 걸리는 것만 후보로 본다. 맥처럼 기본 미선택 · 직접 확인 후 선택.
public enum WinLeftoverLocation: String, CaseIterable, Sendable {
    case localAppData = "AppData\\Local"
    case roamingAppData = "AppData\\Roaming"

    public var displayLabel: String {
        switch self {
        case .localAppData: return "로컬 앱 데이터"
        case .roamingAppData: return "로밍 앱 데이터"
        }
    }

    public var minimumSizeBytes: UInt64 { 50_000_000 }
}

public enum WinLeftoversMatcher {
    /// 시스템·공용·개발 도구·이 앱이 쓰는 폴더처럼 잔여물로 단정하면 위험한 이름 (영숫자만 남긴 소문자).
    public static let protectedSlugs: Set<String> = [
        "microsoft", "packages", "temp", "programs", "google", "mozilla", "apple",
        "applecomputer", "nvidia", "nvidiacorporation", "amd", "ati", "intel", "realtek",
        "adobe", "comms", "connecteddevicesplatform", "crashdumps", "d3dscache",
        "npmcache", "npm", "pip", "uv", "yarn", "pnpm", "nuget", "gobuild", "go",
        "maccare", "jetbrains", "github", "githubdesktop", "docker", "python", "pypa",
        "virtualstore", "publishers", "squirreltemp", "elevateddiagnostics",
        "peerdistrepub", "fontcache", "iconcache", "history", "inetcache", "cache",
        "caches", "logs", "windows", "windowsapps", "systemcertificates", "identities",
        "code", "vscode", "cursor", "anthropic", "claude", "openai", "ollama", "lmstudio",
        "huggingface", "pytorch", "conda", "anaconda", "jupyter", "ipython", "node",
        "nodejs", "electron", "onedrive", "icloud", "applemobiledevicesupport",
        "logishrd", "steamvr"
    ]

    public static func slug(_ raw: String) -> String {
        raw.lowercased().filter { ($0.isLetter || $0.isNumber) && $0.isASCII }
    }

    /// 설치된 프로그램 이름·게시자·설치 폴더 이름, 실행 중인 실행 파일 이름·폴더 이름을 비교용 토큰으로 만든다.
    public static func tokens(from names: [String]) -> Set<String> {
        var result = Set<String>()
        for name in names {
            let full = slug(name)
            if full.count >= 3 { result.insert(full) }
            for word in name.split(whereSeparator: { !$0.isLetter && !$0.isNumber }) {
                let piece = slug(String(word))
                if piece.count >= 4 { result.insert(piece) }
            }
        }
        return result
    }

    public static func isOrphaned(folderName: String, knownTokens: Set<String>) -> Bool {
        let trimmed = folderName.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty || trimmed.hasPrefix(".") || trimmed.hasPrefix("{") || trimmed.hasPrefix("$") {
            return false
        }
        let candidate = slug(trimmed)
        // 짧은 이름은 오탐 위험이 커서 후보로 보지 않는다.
        guard candidate.count >= 4 else { return false }
        if protectedSlugs.contains(candidate) {
            return false
        }
        for protected in protectedSlugs where protected.count >= 5 && candidate.hasPrefix(protected) {
            return false
        }
        for token in knownTokens where token.count >= 4 {
            if candidate == token || candidate.contains(token) || token.contains(candidate) {
                return false
            }
        }
        return true
    }

    public static func displayLabel(for folderName: String, location: WinLeftoverLocation) -> String {
        "\(folderName) · \(location.displayLabel)"
    }
}
