import Foundation
import MacCareCore

/// Windows 규칙이 어느 폴더를 기준으로 하는지.
public enum WinBaseFolder: String, Sendable, CaseIterable {
    /// `%USERPROFILE%` (예: C:\Users\name)
    case home
    /// `%LOCALAPPDATA%` (예: C:\Users\name\AppData\Local)
    case localAppData
    /// `%APPDATA%` (예: C:\Users\name\AppData\Roaming)
    case roamingAppData
}

/// 사용자 폴더 위치 묶음. 실제 값은 앱에서 환경 변수로 채운다.
public struct WinUserFolders: Equatable, Sendable {
    public let home: String
    public let localAppData: String
    public let roamingAppData: String

    public init(home: String, localAppData: String? = nil, roamingAppData: String? = nil) {
        let normalizedHome = WinPath.normalize(home)
        self.home = normalizedHome
        self.localAppData = WinPath.normalize(localAppData ?? WinPath.join(normalizedHome, "AppData\\Local"))
        self.roamingAppData = WinPath.normalize(roamingAppData ?? WinPath.join(normalizedHome, "AppData\\Roaming"))
    }

    public func path(for base: WinBaseFolder) -> String {
        switch base {
        case .home: return home
        case .localAppData: return localAppData
        case .roamingAppData: return roamingAppData
        }
    }

    public var downloads: String { WinPath.join(home, "Downloads") }
}

/// 맥 `CleanupRule`에 기준 폴더를 더한 Windows 규칙.
public struct WinCleanupRule: Equatable, Sendable {
    public let rule: CleanupRule
    public let base: WinBaseFolder

    public init(_ base: WinBaseFolder, _ rule: CleanupRule) {
        self.base = base
        self.rule = rule
    }

    public var id: String { rule.id }

    public func fullPath(in folders: WinUserFolders) -> String {
        WinPath.join(folders.path(for: base), rule.relativePath)
    }
}

public enum WinCleanupCatalog {
    public static let rules: [WinCleanupRule] = [
        // 개발자 캐시 (기본 권장 선택: 다시 받으면 되는 안전한 항목)
        WinCleanupRule(.localAppData, CleanupRule(
            id: "dev-npm",
            category: .developerCaches,
            name: "npm 캐시 (_cacache)",
            relativePath: "npm-cache\\_cacache",
            note: "Node.js 패키지 다운로드 캐시",
            risk: .safe,
            recommendedSelected: true
        )),
        WinCleanupRule(.localAppData, CleanupRule(
            id: "dev-pnpm",
            category: .developerCaches,
            name: "pnpm store 캐시",
            relativePath: "pnpm\\store",
            note: "pnpm 패키지 저장소 캐시 (설치된 프로젝트는 유지)",
            risk: .safe,
            recommendedSelected: false
        )),
        WinCleanupRule(.localAppData, CleanupRule(
            id: "dev-yarn",
            category: .developerCaches,
            name: "Yarn 캐시",
            relativePath: "Yarn\\Cache",
            note: "Yarn 패키지 다운로드 캐시",
            risk: .safe,
            recommendedSelected: true
        )),
        WinCleanupRule(.localAppData, CleanupRule(
            id: "dev-pip",
            category: .developerCaches,
            name: "pip 캐시",
            relativePath: "pip\\Cache",
            note: "Python pip wheel 다운로드 캐시",
            risk: .safe,
            recommendedSelected: true
        )),
        WinCleanupRule(.localAppData, CleanupRule(
            id: "dev-uv",
            category: .developerCaches,
            name: "uv 캐시",
            relativePath: "uv\\cache",
            note: "Python uv 패키지 캐시",
            risk: .safe,
            recommendedSelected: true
        )),
        WinCleanupRule(.localAppData, CleanupRule(
            id: "dev-nuget-http",
            category: .developerCaches,
            name: "NuGet HTTP 캐시",
            relativePath: "NuGet\\v3-cache",
            note: ".NET 패키지 다운로드 캐시",
            risk: .safe,
            recommendedSelected: true
        )),
        WinCleanupRule(.home, CleanupRule(
            id: "dev-nuget-packages",
            category: .developerCaches,
            name: "NuGet 전역 패키지",
            relativePath: ".nuget\\packages",
            note: "복원된 .NET 패키지 (다음 빌드 때 다시 받음)",
            risk: .safe,
            recommendedSelected: false
        )),
        WinCleanupRule(.home, CleanupRule(
            id: "dev-gradle",
            category: .developerCaches,
            name: "Gradle 캐시",
            relativePath: ".gradle\\caches",
            note: "Android·Java 빌드 의존성 캐시 (다음 빌드 때 다시 받음)",
            risk: .safe,
            recommendedSelected: false
        )),
        WinCleanupRule(.home, CleanupRule(
            id: "dev-cargo",
            category: .developerCaches,
            name: "Cargo 레지스트리 캐시",
            relativePath: ".cargo\\registry\\cache",
            note: "Rust 크레이트 다운로드 캐시",
            risk: .safe,
            recommendedSelected: true
        )),
        WinCleanupRule(.localAppData, CleanupRule(
            id: "dev-go",
            category: .developerCaches,
            name: "Go 빌드 캐시",
            relativePath: "go-build",
            note: "Go 컴파일러 캐시",
            risk: .safe,
            recommendedSelected: true
        )),

        // 시스템 · 앱 캐시 (기본 미체크로 신중하게)
        WinCleanupRule(.localAppData, CleanupRule(
            id: "sys-user-temp",
            category: .systemCaches,
            name: "임시 파일",
            relativePath: "Temp",
            note: "앱이 남긴 임시 파일 (사용 중인 파일은 건너뜀)",
            risk: .review,
            recommendedSelected: false,
            enumerateChildren: true,
            minimumSizeBytes: 50_000_000
        )),
        WinCleanupRule(.localAppData, CleanupRule(
            id: "sys-crashdumps",
            category: .systemCaches,
            name: "앱 충돌 덤프",
            relativePath: "CrashDumps",
            note: "앱이 비정상 종료될 때 남긴 덤프 파일",
            risk: .safe,
            recommendedSelected: false,
            enumerateChildren: true,
            minimumSizeBytes: 20_000_000
        )),
        WinCleanupRule(.localAppData, CleanupRule(
            id: "sys-d3dscache",
            category: .systemCaches,
            name: "DirectX 셰이더 캐시",
            relativePath: "D3DSCache",
            note: "게임·그래픽 앱 셰이더 캐시 (실행 시 재생성)",
            risk: .safe,
            recommendedSelected: false,
            minimumSizeBytes: 50_000_000
        )),
        WinCleanupRule(.localAppData, CleanupRule(
            id: "sys-wer",
            category: .systemCaches,
            name: "Windows 오류 보고서",
            relativePath: "Microsoft\\Windows\\WER\\ReportArchive",
            note: "보낸 오류 보고서 보관본",
            risk: .safe,
            recommendedSelected: false,
            minimumSizeBytes: 20_000_000
        )),
        WinCleanupRule(.localAppData, CleanupRule(
            id: "sys-chrome-cache",
            category: .systemCaches,
            name: "Chrome 캐시",
            relativePath: "Google\\Chrome\\User Data\\Default\\Cache",
            note: "Chrome 웹 캐시 (Chrome을 닫고 정리 권장)",
            risk: .review,
            recommendedSelected: false,
            minimumSizeBytes: 50_000_000
        )),
        WinCleanupRule(.localAppData, CleanupRule(
            id: "sys-edge-cache",
            category: .systemCaches,
            name: "Edge 캐시",
            relativePath: "Microsoft\\Edge\\User Data\\Default\\Cache",
            note: "Edge 웹 캐시 (Edge를 닫고 정리 권장)",
            risk: .review,
            recommendedSelected: false,
            minimumSizeBytes: 50_000_000
        )),
        WinCleanupRule(.roamingAppData, CleanupRule(
            id: "sys-vscode-cache",
            category: .systemCaches,
            name: "VS Code 캐시",
            relativePath: "Code\\CachedData",
            note: "VS Code가 다시 만드는 캐시 (VS Code를 닫고 정리 권장)",
            risk: .review,
            recommendedSelected: false,
            minimumSizeBytes: 50_000_000
        )),

        // 로컬 AI 모델 캐시 (절대 자동 선택 금지, 모델 폴더별 용량 표시)
        WinCleanupRule(.home, CleanupRule(
            id: "ai-hf-hub",
            category: .localAIModels,
            name: "HuggingFace",
            relativePath: ".cache\\huggingface\\hub",
            note: "다운로드된 모델 가중치 (삭제 시 다시 내려받아야 함)",
            risk: .review,
            recommendedSelected: false,
            enumerateChildren: true,
            minimumSizeBytes: 100_000_000
        )),
        WinCleanupRule(.home, CleanupRule(
            id: "ai-ollama",
            category: .localAIModels,
            name: "Ollama 모델 저장소",
            relativePath: ".ollama\\models",
            note: "Ollama 로컬 모델 전체 (CLI `ollama rm` 권장)",
            risk: .review,
            recommendedSelected: false,
            enumerateChildren: false,
            minimumSizeBytes: 100_000_000
        )),
        WinCleanupRule(.home, CleanupRule(
            id: "ai-lmstudio",
            category: .localAIModels,
            name: "LM Studio 모델",
            relativePath: ".lmstudio\\models",
            note: "LM Studio 로컬 모델 폴더",
            risk: .review,
            recommendedSelected: false,
            enumerateChildren: true,
            minimumSizeBytes: 100_000_000
        )),
        WinCleanupRule(.home, CleanupRule(
            id: "ai-lmstudio-legacy",
            category: .localAIModels,
            name: "LM Studio 캐시",
            relativePath: ".cache\\lm-studio\\models",
            note: "LM Studio 구버전 경로 모델 폴더",
            risk: .review,
            recommendedSelected: false,
            enumerateChildren: true,
            minimumSizeBytes: 100_000_000
        )),
        WinCleanupRule(.home, CleanupRule(
            id: "ai-torch",
            category: .localAIModels,
            name: "PyTorch 모델 캐시",
            relativePath: ".cache\\torch",
            note: "PyTorch hub 가중치 캐시",
            risk: .review,
            recommendedSelected: false,
            enumerateChildren: false,
            minimumSizeBytes: 100_000_000
        ))
    ]

    /// 자동 감지에 쓸 수 있는 규칙 (맥과 같은 기준: 개발자 캐시 · 안전 · 기본 선택 · 통째 폴더).
    public static var autoSafeRules: [WinCleanupRule] {
        let ids = Set(AutoCleanPolicy.autoSafeRules(from: rules.map { $0.rule }).map { $0.id })
        return rules.filter { ids.contains($0.id) }
    }

    public static var autoSafeRuleIDs: Set<String> {
        Set(autoSafeRules.map { $0.id })
    }

    /// 각 안전 캐시 규칙이 작업 중일 때 보호할 실행 파일 이름 키워드.
    public static let activeProcessKeywordsByRuleID: [String: [String]] = [
        "dev-npm": ["node", "npm", "npx", "next", "vite", "webpack", "esbuild", "tsx"],
        "dev-yarn": ["node", "yarn", "next", "vite"],
        "dev-pip": ["python", "pythonw", "py", "pip", "pip3", "pytest", "uvicorn", "poetry"],
        "dev-uv": ["python", "pythonw", "py", "uv", "pytest", "uvicorn"],
        "dev-nuget-http": ["dotnet", "nuget", "msbuild", "devenv"],
        "dev-cargo": ["cargo", "rustc", "rust-analyzer"],
        "dev-go": ["go", "gopls", "dlv"]
    ]

    public static let installerExtensions: Set<String> = [
        "exe", "msi", "msix", "msixbundle", "appx", "appxbundle", "iso"
    ]

    public static func isInstallerFile(_ fileName: String) -> Bool {
        installerExtensions.contains(WinPath.fileExtension(fileName))
    }

    /// 맥 `CleanupCatalog.shouldReportDownload`와 같은 기준. 설치 파일 확장자만 Windows용으로 바꾼다.
    public static func shouldReportDownload(
        sizeBytes: UInt64,
        lastModified: Date?,
        now: Date,
        staleDaysThreshold: Int,
        largeMBThreshold: Int,
        fileName: String = ""
    ) -> Bool {
        let largeBytes = UInt64(max(1, largeMBThreshold)) * 1_000_000
        if sizeBytes >= largeBytes {
            return true
        }
        if !fileName.isEmpty && isInstallerFile(fileName) {
            if sizeBytes >= 10_000_000 {
                return true
            }
            if let lastModified, now.timeIntervalSince(lastModified) >= 7 * 86_400.0 && sizeBytes >= 1_000_000 {
                return true
            }
        }
        guard let lastModified else { return false }
        let thresholdSeconds = Double(max(1, staleDaysThreshold)) * 86_400.0
        return sizeBytes >= 10_000_000 && now.timeIntervalSince(lastModified) >= thresholdSeconds
    }

    /// `node_modules` 탐색 시 내려가지 않을 폴더 이름 (소문자).
    public static let skippedWalkDirectoryNames: Set<String> = [
        ".git",
        ".build",
        "appdata",
        "$recycle.bin",
        ".next",
        ".venv",
        "venv",
        "target",
        "dist",
        "build",
        "bin",
        "obj",
        "onedrive"
    ]

    public static func defaultSettings(homeDirectory: String) -> AppSettings {
        var settings = AppSettings.defaultSettings(homeDirectory: homeDirectory)
        let home = WinPath.normalize(homeDirectory)
        settings.devScanRoots = [
            WinPath.join(home, "Projects"),
            WinPath.join(home, "source\\repos"),
            WinPath.join(home, "Documents"),
            WinPath.join(home, "Desktop")
        ]
        return settings
    }
}
