import Foundation

public struct CleanupRule: Equatable, Sendable {
    public let id: String
    public let category: CleanupCategory
    public let name: String
    public let relativePath: String
    public let note: String
    public let risk: CleanupRiskLevel
    public let recommendedSelected: Bool
    /// true면 폴더 안의 하위 항목별로 각각 쪼개서 표시한다.
    public let enumerateChildren: Bool
    /// 하위 항목을 나열할 때의 최소 표시 크기(바이트)
    public let minimumSizeBytes: UInt64

    public init(
        id: String,
        category: CleanupCategory,
        name: String,
        relativePath: String,
        note: String,
        risk: CleanupRiskLevel,
        recommendedSelected: Bool,
        enumerateChildren: Bool = false,
        minimumSizeBytes: UInt64 = 10_000_000
    ) {
        self.id = id
        self.category = category
        self.name = name
        self.relativePath = relativePath
        self.note = note
        self.risk = risk
        self.recommendedSelected = recommendedSelected
        self.enumerateChildren = enumerateChildren
        self.minimumSizeBytes = minimumSizeBytes
    }
}

public enum CleanupCatalog {
    public static let rules: [CleanupRule] = [
        // 개발자 캐시 (기본 권장 선택: 재생성 가능하고 안전한 항목)
        CleanupRule(
            id: "dev-homebrew",
            category: .developerCaches,
            name: "Homebrew 다운로드 캐시",
            relativePath: "Library/Caches/Homebrew",
            note: "설치 후 남은 병(bottle) 파일 · 언제든 재다운로드 가능",
            risk: .safe,
            recommendedSelected: true
        ),
        CleanupRule(
            id: "dev-npm",
            category: .developerCaches,
            name: "npm 캐시 (_cacache)",
            relativePath: ".npm/_cacache",
            note: "Node.js 패키지 다운로드 캐시",
            risk: .safe,
            recommendedSelected: true
        ),
        CleanupRule(
            id: "dev-pnpm",
            category: .developerCaches,
            name: "pnpm store 캐시",
            relativePath: "Library/pnpm/store",
            note: "pnpm 패키지 저장소 캐시 (설치된 프로젝트는 유지)",
            risk: .safe,
            recommendedSelected: false
        ),
        CleanupRule(
            id: "dev-yarn",
            category: .developerCaches,
            name: "Yarn 캐시",
            relativePath: "Library/Caches/Yarn",
            note: "Yarn 패키지 다운로드 캐시",
            risk: .safe,
            recommendedSelected: true
        ),
        CleanupRule(
            id: "dev-pip",
            category: .developerCaches,
            name: "pip 캐시",
            relativePath: "Library/Caches/pip",
            note: "Python pip wheel 다운로드 캐시",
            risk: .safe,
            recommendedSelected: true
        ),
        CleanupRule(
            id: "dev-uv",
            category: .developerCaches,
            name: "uv 캐시",
            relativePath: ".cache/uv",
            note: "Python uv 패키지 캐시",
            risk: .safe,
            recommendedSelected: true
        ),
        CleanupRule(
            id: "dev-xcode-derived",
            category: .developerCaches,
            name: "Xcode DerivedData",
            relativePath: "Library/Developer/Xcode/DerivedData",
            note: "빌드 중간 산출물 · 다음 빌드 시 자동 재생성",
            risk: .safe,
            recommendedSelected: true
        ),
        CleanupRule(
            id: "dev-xcode-sim-cache",
            category: .developerCaches,
            name: "iOS 시뮬레이터 캐시",
            relativePath: "Library/Developer/CoreSimulator/Caches",
            note: "Xcode 시뮬레이터 임시 캐시",
            risk: .safe,
            recommendedSelected: true
        ),
        CleanupRule(
            id: "dev-cocoapods",
            category: .developerCaches,
            name: "CocoaPods 캐시",
            relativePath: "Library/Caches/CocoaPods",
            note: "Pod 다운로드 캐시",
            risk: .safe,
            recommendedSelected: true
        ),
        CleanupRule(
            id: "dev-spm",
            category: .developerCaches,
            name: "SwiftPM 캐시",
            relativePath: "Library/Caches/org.swift.swiftpm",
            note: "Swift 패키지 매니저 캐시",
            risk: .safe,
            recommendedSelected: true
        ),
        CleanupRule(
            id: "dev-cargo",
            category: .developerCaches,
            name: "Cargo 레지스트리 캐시",
            relativePath: ".cargo/registry/cache",
            note: "Rust 크레이트 다운로드 캐시",
            risk: .safe,
            recommendedSelected: true
        ),
        CleanupRule(
            id: "dev-go",
            category: .developerCaches,
            name: "Go 빌드 캐시",
            relativePath: "Library/Caches/go-build",
            note: "Go 컴파일러 캐시",
            risk: .safe,
            recommendedSelected: true
        ),

        // 시스템 · 앱 캐시 (하위 앱별 분해 표시, 기본 미체크로 신중하게)
        CleanupRule(
            id: "sys-user-caches",
            category: .systemCaches,
            name: "앱 캐시",
            relativePath: "Library/Caches",
            note: "브라우저·에디터·메신저 등 앱 캐시 (재실행 시 재생성)",
            risk: .review,
            recommendedSelected: false,
            enumerateChildren: true,
            minimumSizeBytes: 50_000_000
        ),
        CleanupRule(
            id: "sys-user-logs",
            category: .systemCaches,
            name: "사용자 앱 로그",
            relativePath: "Library/Logs",
            note: "오래된 충돌·디버그 로그 파일",
            risk: .safe,
            recommendedSelected: false,
            enumerateChildren: true,
            minimumSizeBytes: 20_000_000
        ),

        // 로컬 AI 모델 캐시 (절대 자동 선택 금지, 모델 폴더별 용량 표시)
        CleanupRule(
            id: "ai-hf-hub",
            category: .localAIModels,
            name: "HuggingFace",
            relativePath: ".cache/huggingface/hub",
            note: "다운로드된 모델 가중치 (삭제 시 다시 내려받아야 함)",
            risk: .review,
            recommendedSelected: false,
            enumerateChildren: true,
            minimumSizeBytes: 100_000_000
        ),
        CleanupRule(
            id: "ai-ollama",
            category: .localAIModels,
            name: "Ollama 모델 저장소",
            relativePath: ".ollama/models",
            note: "Ollama 로컬 모델 전체 (CLI `ollama rm` 권장)",
            risk: .review,
            recommendedSelected: false,
            enumerateChildren: false,
            minimumSizeBytes: 100_000_000
        ),
        CleanupRule(
            id: "ai-lmstudio",
            category: .localAIModels,
            name: "LM Studio 모델",
            relativePath: ".lmstudio/models",
            note: "LM Studio 로컬 모델 폴더",
            risk: .review,
            recommendedSelected: false,
            enumerateChildren: true,
            minimumSizeBytes: 100_000_000
        ),
        CleanupRule(
            id: "ai-lmstudio-legacy",
            category: .localAIModels,
            name: "LM Studio 캐시",
            relativePath: ".cache/lm-studio/models",
            note: "LM Studio 구버전 경로 모델 폴더",
            risk: .review,
            recommendedSelected: false,
            enumerateChildren: true,
            minimumSizeBytes: 100_000_000
        ),
        CleanupRule(
            id: "ai-torch",
            category: .localAIModels,
            name: "PyTorch 모델 캐시",
            relativePath: ".cache/torch",
            note: "PyTorch hub 가중치 캐시",
            risk: .review,
            recommendedSelected: false,
            enumerateChildren: false,
            minimumSizeBytes: 100_000_000
        )
    ]

    /// `Library/Caches` 하위에서 이미 개발자 캐시 카테고리로 따로 집계되는 폴더들은 중복 노출하지 않는다.
    public static let excludedSystemCacheNames: Set<String> = [
        "Homebrew",
        "Yarn",
        "pip",
        "CocoaPods",
        "org.swift.swiftpm",
        "go-build",
        "com.apple.helpd",
        "com.apple.bird",
        "CloudKit"
    ]

    /// `node_modules` 탐색 시 내려가지 않을 폴더 이름.
    public static let skippedWalkDirectoryNames: Set<String> = [
        ".git",
        ".build",
        "DerivedData",
        ".Trash",
        "Library",
        ".next",
        ".venv",
        "venv",
        "target",
        "dist",
        "build"
    ]

    public static func shouldReportStaleNodeModules(
        lastModified: Date?,
        now: Date,
        staleDaysThreshold: Int
    ) -> Bool {
        guard let lastModified else { return false }
        let thresholdSeconds = Double(max(1, staleDaysThreshold)) * 86_400.0
        return now.timeIntervalSince(lastModified) >= thresholdSeconds
    }

    public static let installerExtensions: Set<String> = ["dmg", "pkg", "xip", "mpkg"]

    public static func isInstallerFile(_ fileName: String) -> Bool {
        let ext = (fileName as NSString).pathExtension.lowercased()
        return installerExtensions.contains(ext)
    }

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
}
