import Foundation

public enum MemoryPressureLevel: String, Codable, Sendable {
    case normal
    case warning
    case critical

    public var label: String {
        switch self {
        case .normal: return "정상"
        case .warning: return "주의"
        case .critical: return "높음"
        }
    }
}

public struct CPUTickSample: Equatable, Sendable {
    public let user: UInt64
    public let system: UInt64
    public let idle: UInt64
    public let nice: UInt64

    public init(user: UInt64, system: UInt64, idle: UInt64, nice: UInt64) {
        self.user = user
        self.system = system
        self.idle = idle
        self.nice = nice
    }

    public var total: UInt64 {
        user &+ system &+ idle &+ nice
    }
}

public struct CPUSnapshot: Equatable, Sendable {
    public let userPercent: Double
    public let systemPercent: Double
    public let idlePercent: Double
    public let totalPercent: Double
    public let coreCount: Int
    public let loadAverage: [Double]

    public init(
        userPercent: Double,
        systemPercent: Double,
        idlePercent: Double,
        totalPercent: Double,
        coreCount: Int,
        loadAverage: [Double]
    ) {
        self.userPercent = userPercent
        self.systemPercent = systemPercent
        self.idlePercent = idlePercent
        self.totalPercent = totalPercent
        self.coreCount = coreCount
        self.loadAverage = loadAverage
    }

    public static let empty = CPUSnapshot(
        userPercent: 0,
        systemPercent: 0,
        idlePercent: 100,
        totalPercent: 0,
        coreCount: 1,
        loadAverage: [0, 0, 0]
    )
}

public struct MemorySnapshot: Equatable, Sendable {
    public let totalBytes: UInt64
    public let appBytes: UInt64
    public let wiredBytes: UInt64
    public let compressedBytes: UInt64
    public let cachedBytes: UInt64
    public let freeBytes: UInt64
    public let swapUsedBytes: UInt64
    public let swapTotalBytes: UInt64
    public let pressure: MemoryPressureLevel

    public init(
        totalBytes: UInt64,
        appBytes: UInt64,
        wiredBytes: UInt64,
        compressedBytes: UInt64,
        cachedBytes: UInt64,
        freeBytes: UInt64,
        swapUsedBytes: UInt64,
        swapTotalBytes: UInt64,
        pressure: MemoryPressureLevel
    ) {
        self.totalBytes = totalBytes
        self.appBytes = appBytes
        self.wiredBytes = wiredBytes
        self.compressedBytes = compressedBytes
        self.cachedBytes = cachedBytes
        self.freeBytes = freeBytes
        self.swapUsedBytes = swapUsedBytes
        self.swapTotalBytes = swapTotalBytes
        self.pressure = pressure
    }

    public var usedBytes: UInt64 {
        min(totalBytes, appBytes &+ wiredBytes &+ compressedBytes)
    }

    public var availableBytes: UInt64 {
        totalBytes > usedBytes ? totalBytes - usedBytes : 0
    }

    public var usedPercent: Double {
        guard totalBytes > 0 else { return 0 }
        return min(100, max(0, (Double(usedBytes) / Double(totalBytes)) * 100.0))
    }

    public static let empty = MemorySnapshot(
        totalBytes: 0,
        appBytes: 0,
        wiredBytes: 0,
        compressedBytes: 0,
        cachedBytes: 0,
        freeBytes: 0,
        swapUsedBytes: 0,
        swapTotalBytes: 0,
        pressure: .normal
    )
}

public struct DiskSnapshot: Equatable, Sendable {
    public let mountPath: String
    public let totalBytes: UInt64
    public let availableBytes: UInt64
    public let purgeableBytes: UInt64

    public init(
        mountPath: String = "/",
        totalBytes: UInt64,
        availableBytes: UInt64,
        purgeableBytes: UInt64 = 0
    ) {
        self.mountPath = mountPath
        self.totalBytes = totalBytes
        self.availableBytes = availableBytes
        self.purgeableBytes = purgeableBytes
    }

    public var usedBytes: UInt64 {
        totalBytes > availableBytes ? totalBytes - availableBytes : 0
    }

    public var usedPercent: Double {
        guard totalBytes > 0 else { return 0 }
        return min(100, max(0, (Double(usedBytes) / Double(totalBytes)) * 100.0))
    }

    public static let empty = DiskSnapshot(totalBytes: 0, availableBytes: 0, purgeableBytes: 0)
}

public struct SystemSnapshot: Equatable, Sendable {
    public let timestamp: Date
    public let cpu: CPUSnapshot
    public let memory: MemorySnapshot
    public let disk: DiskSnapshot
    public let uptimeSeconds: TimeInterval

    public init(
        timestamp: Date,
        cpu: CPUSnapshot,
        memory: MemorySnapshot,
        disk: DiskSnapshot,
        uptimeSeconds: TimeInterval
    ) {
        self.timestamp = timestamp
        self.cpu = cpu
        self.memory = memory
        self.disk = disk
        self.uptimeSeconds = uptimeSeconds
    }

    public static let empty = SystemSnapshot(
        timestamp: Date(),
        cpu: .empty,
        memory: .empty,
        disk: .empty,
        uptimeSeconds: 0
    )
}

public enum ProcessTag: String, Codable, Sendable {
    case ai = "AI"
    case dev = "DEV"
    case browser = "WEB"
    case system = "SYS"
}

public struct ProcessItem: Identifiable, Equatable, Sendable {
    public let pid: Int32
    public let ppid: Int32
    public let cpuPercent: Double
    public let memoryBytes: UInt64
    public let command: String
    public let displayName: String
    public let isProtected: Bool
    public let tag: ProcessTag?

    public var id: Int32 { pid }

    public init(
        pid: Int32,
        ppid: Int32,
        cpuPercent: Double,
        memoryBytes: UInt64,
        command: String,
        displayName: String,
        isProtected: Bool,
        tag: ProcessTag?
    ) {
        self.pid = pid
        self.ppid = ppid
        self.cpuPercent = cpuPercent
        self.memoryBytes = memoryBytes
        self.command = command
        self.displayName = displayName
        self.isProtected = isProtected
        self.tag = tag
    }
}

public enum ProcessSortMode: String, CaseIterable, Identifiable, Sendable {
    case cpu = "CPU 순"
    case memory = "RAM 순"

    public var id: String { rawValue }
}

public enum CleanupCategory: String, CaseIterable, Identifiable, Codable, Sendable {
    case appLeftovers
    case systemCaches
    case developerCaches
    case staleNodeModules
    case localAIModels
    case downloadsAndTrash
    case docker

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .appLeftovers: return "앱 삭제 잔여물"
        case .systemCaches: return "시스템 · 앱 캐시"
        case .developerCaches: return "개발자 캐시"
        case .staleNodeModules: return "오래된 node_modules"
        case .localAIModels: return "로컬 AI 모델 캐시"
        case .downloadsAndTrash: return "다운로드 · 휴지통"
        case .docker: return "Docker 미사용 캐시"
        }
    }

    public var subtitle: String {
        switch self {
        case .appLeftovers: return "삭제된 앱의 Library 잔여 파일·설정·LaunchAgents (수동 확인 후 선택)"
        case .systemCaches: return "앱 재실행 시 다시 만들어지는 캐시 및 로그"
        case .developerCaches: return "Homebrew · npm · pnpm · pip · uv · Xcode DerivedData"
        case .staleNodeModules: return "지정 기간 이상 수정 없는 프로젝트의 node_modules"
        case .localAIModels: return "HuggingFace · Ollama · MLX · LM Studio 모델 (수동 선택)"
        case .downloadsAndTrash: return "설치 파일(.dmg/.pkg) · 대용량 · 오래된 다운로드 및 휴지통"
        case .docker: return "docker builder/image prune 대상 (복구 불가 · 수동 실행)"
        }
    }

    public var symbolName: String {
        switch self {
        case .appLeftovers: return "app.badge.checkmark"
        case .systemCaches: return "internaldrive"
        case .developerCaches: return "hammer"
        case .staleNodeModules: return "shippingbox"
        case .localAIModels: return "cpu"
        case .downloadsAndTrash: return "trash"
        case .docker: return "cube.transparent"
        }
    }
}

public enum CleanupActionKind: String, Codable, Sendable {
    case trashPath
    case emptyTrash
    case dockerPruneBuilder
    case dockerPruneImages
    case revealOnly
}

public enum CleanupRiskLevel: String, Codable, Sendable {
    case safe
    case review
    case destructive

    public var label: String {
        switch self {
        case .safe: return "안전"
        case .review: return "확인 필요"
        case .destructive: return "복구 불가"
        }
    }
}

public struct CleanupItem: Identifiable, Equatable, Sendable {
    public let id: String
    public let category: CleanupCategory
    public let name: String
    public let path: String
    public let sizeBytes: UInt64
    public let lastModified: Date?
    public let note: String
    public let risk: CleanupRiskLevel
    public let action: CleanupActionKind
    public let recommendedSelected: Bool

    public init(
        id: String,
        category: CleanupCategory,
        name: String,
        path: String,
        sizeBytes: UInt64,
        lastModified: Date?,
        note: String,
        risk: CleanupRiskLevel,
        action: CleanupActionKind,
        recommendedSelected: Bool
    ) {
        self.id = id
        self.category = category
        self.name = name
        self.path = path
        self.sizeBytes = sizeBytes
        self.lastModified = lastModified
        self.note = note
        self.risk = risk
        self.action = action
        self.recommendedSelected = recommendedSelected
    }
}

public struct CleanupResult: Equatable, Sendable {
    public let item: CleanupItem
    public let succeeded: Bool
    public let freedBytes: UInt64
    public let message: String

    public init(item: CleanupItem, succeeded: Bool, freedBytes: UInt64, message: String) {
        self.item = item
        self.succeeded = succeeded
        self.freedBytes = freedBytes
        self.message = message
    }
}

public struct DockerSummary: Equatable, Sendable {
    public let available: Bool
    public let imagesReclaimableBytes: UInt64
    public let buildCacheReclaimableBytes: UInt64
    public let rawOutput: String

    public init(
        available: Bool,
        imagesReclaimableBytes: UInt64,
        buildCacheReclaimableBytes: UInt64,
        rawOutput: String
    ) {
        self.available = available
        self.imagesReclaimableBytes = imagesReclaimableBytes
        self.buildCacheReclaimableBytes = buildCacheReclaimableBytes
        self.rawOutput = rawOutput
    }
}

public enum MenuBarDisplayStyle: String, CaseIterable, Identifiable, Codable, Sendable {
    case both = "CPU + RAM"
    case cpuOnly = "CPU만"
    case ramOnly = "RAM만"
    case iconOnly = "아이콘만"

    public var id: String { rawValue }
}

public enum CleanupPriority: Int, Comparable, Codable, Sendable {
    case p1 = 1
    case p2 = 2
    case p3 = 3

    public static func < (lhs: CleanupPriority, rhs: CleanupPriority) -> Bool {
        lhs.rawValue < rhs.rawValue
    }

    public var badge: String {
        "P\(rawValue)"
    }

    public var label: String {
        switch self {
        case .p1: return "높음 · 즉시 권장"
        case .p2: return "중간 · 여유 시 권장"
        case .p3: return "낮음 · 참고"
        }
    }
}

public struct AutoCleanupCandidate: Identifiable, Equatable, Sendable {
    public let item: CleanupItem
    public let priority: CleanupPriority
    public let reason: String

    public var id: String { item.id }

    public init(item: CleanupItem, priority: CleanupPriority, reason: String) {
        self.item = item
        self.priority = priority
        self.reason = reason
    }
}

public enum ProcessOptimizationActionKind: String, Codable, Sendable {
    case deprioritize
    case terminateIdleWorker
    case suggestTerminate

    public var label: String {
        switch self {
        case .deprioritize: return "우선순위 하향(저전력)"
        case .terminateIdleWorker: return "유휴 워커 안전 종료"
        case .suggestTerminate: return "종료 제안"
        }
    }
}

public struct ProcessOptimizationCandidate: Identifiable, Equatable, Sendable {
    public let process: ProcessItem
    public let action: ProcessOptimizationActionKind
    public let priority: CleanupPriority
    public let idleMinutes: Int
    public let reason: String

    public var id: String { "\(action.rawValue)::\(process.pid)" }

    public init(
        process: ProcessItem,
        action: ProcessOptimizationActionKind,
        priority: CleanupPriority,
        idleMinutes: Int,
        reason: String
    ) {
        self.process = process
        self.action = action
        self.priority = priority
        self.idleMinutes = idleMinutes
        self.reason = reason
    }
}

public struct ProcessOptimizationPlan: Equatable, Sendable {
    public let autoActions: [ProcessOptimizationCandidate]
    public let suggestions: [ProcessOptimizationCandidate]

    public init(
        autoActions: [ProcessOptimizationCandidate],
        suggestions: [ProcessOptimizationCandidate]
    ) {
        self.autoActions = autoActions
        self.suggestions = suggestions
    }

    public static let empty = ProcessOptimizationPlan(autoActions: [], suggestions: [])
}

public enum AutoActivityKind: String, Codable, Sendable {
    case processOptimized
    case quitCacheCleaned
    case autoCacheCleaned

    public var label: String {
        switch self {
        case .processOptimized: return "메모리·프로세스"
        case .quitCacheCleaned: return "앱 종료 캐시"
        case .autoCacheCleaned: return "안전 캐시"
        }
    }
}

public struct AutoActivityEntry: Identifiable, Codable, Equatable, Sendable {
    public let id: UUID
    public let timestamp: Date
    public let kind: AutoActivityKind
    public let title: String
    public let detail: String
    public let reclaimedBytes: UInt64

    public init(
        id: UUID = UUID(),
        timestamp: Date = Date(),
        kind: AutoActivityKind,
        title: String,
        detail: String,
        reclaimedBytes: UInt64
    ) {
        self.id = id
        self.timestamp = timestamp
        self.kind = kind
        self.title = title
        self.detail = detail
        self.reclaimedBytes = reclaimedBytes
    }
}

public enum QuitCachePolicyMode: String, CaseIterable, Identifiable, Codable, Sendable {
    case autoTrash = "자동 휴지통 이동"
    case askFirst = "우선순위 제안으로 묻기"

    public var id: String { rawValue }
}

public struct AppSettings: Codable, Equatable, Sendable {
    public var refreshIntervalSeconds: Double
    public var menuBarStyle: MenuBarDisplayStyle
    public var staleDaysThreshold: Int
    public var largeDownloadMBThreshold: Int
    public var devScanRoots: [String]
    public var alertCPUThreshold: Double
    public var alertRAMThreshold: Double

    // 저부하 자동 감지 설정 (승인 없이 절대 자동 삭제하지 않음)
    public var autoMonitorEnabled: Bool
    public var autoMonitorIntervalMinutes: Int
    public var autoMonitorGraceHours: Int
    public var autoMonitorMaxCPUPercent: Double
    public var autoMonitorMinSizeMB: Int
    public var autoMonitorNotifications: Bool

    // 메모리·프로세스 자동 최적화 설정
    public var autoMemoryOptimizeEnabled: Bool
    public var autoMemoryTriggerRAMPercent: Double
    public var autoMemoryIdleMinutes: Int
    public var autoMemoryMinProcessMB: Int
    public var autoTerminateStatelessWorkers: Bool
    public var excludedProcessNames: [String]

    // 앱 종료 시 캐시 자동 정리 설정
    public var cleanCacheOnAppQuitEnabled: Bool
    public var quitCacheMode: QuitCachePolicyMode
    public var quitCacheMinSizeMB: Int
    public var quitCacheExcludedBundleIDs: [String]

    public init(
        refreshIntervalSeconds: Double = 2.0,
        menuBarStyle: MenuBarDisplayStyle = .both,
        staleDaysThreshold: Int = 30,
        largeDownloadMBThreshold: Int = 100,
        devScanRoots: [String] = [],
        alertCPUThreshold: Double = 85,
        alertRAMThreshold: Double = 85,
        autoMonitorEnabled: Bool = true,
        autoMonitorIntervalMinutes: Int = 15,
        autoMonitorGraceHours: Int = 24,
        autoMonitorMaxCPUPercent: Double = 45,
        autoMonitorMinSizeMB: Int = 50,
        autoMonitorNotifications: Bool = true,
        autoMemoryOptimizeEnabled: Bool = true,
        autoMemoryTriggerRAMPercent: Double = 78,
        autoMemoryIdleMinutes: Int = 15,
        autoMemoryMinProcessMB: Int = 250,
        autoTerminateStatelessWorkers: Bool = true,
        excludedProcessNames: [String] = [],
        cleanCacheOnAppQuitEnabled: Bool = true,
        quitCacheMode: QuitCachePolicyMode = .autoTrash,
        quitCacheMinSizeMB: Int = 5,
        quitCacheExcludedBundleIDs: [String] = []
    ) {
        self.refreshIntervalSeconds = refreshIntervalSeconds
        self.menuBarStyle = menuBarStyle
        self.staleDaysThreshold = staleDaysThreshold
        self.largeDownloadMBThreshold = largeDownloadMBThreshold
        self.devScanRoots = devScanRoots
        self.alertCPUThreshold = alertCPUThreshold
        self.alertRAMThreshold = alertRAMThreshold
        self.autoMonitorEnabled = autoMonitorEnabled
        self.autoMonitorIntervalMinutes = autoMonitorIntervalMinutes
        self.autoMonitorGraceHours = autoMonitorGraceHours
        self.autoMonitorMaxCPUPercent = autoMonitorMaxCPUPercent
        self.autoMonitorMinSizeMB = autoMonitorMinSizeMB
        self.autoMonitorNotifications = autoMonitorNotifications
        self.autoMemoryOptimizeEnabled = autoMemoryOptimizeEnabled
        self.autoMemoryTriggerRAMPercent = autoMemoryTriggerRAMPercent
        self.autoMemoryIdleMinutes = autoMemoryIdleMinutes
        self.autoMemoryMinProcessMB = autoMemoryMinProcessMB
        self.autoTerminateStatelessWorkers = autoTerminateStatelessWorkers
        self.excludedProcessNames = excludedProcessNames
        self.cleanCacheOnAppQuitEnabled = cleanCacheOnAppQuitEnabled
        self.quitCacheMode = quitCacheMode
        self.quitCacheMinSizeMB = quitCacheMinSizeMB
        self.quitCacheExcludedBundleIDs = quitCacheExcludedBundleIDs
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        refreshIntervalSeconds = try c.decodeIfPresent(Double.self, forKey: .refreshIntervalSeconds) ?? 2.0
        menuBarStyle = try c.decodeIfPresent(MenuBarDisplayStyle.self, forKey: .menuBarStyle) ?? .both
        staleDaysThreshold = try c.decodeIfPresent(Int.self, forKey: .staleDaysThreshold) ?? 30
        largeDownloadMBThreshold = try c.decodeIfPresent(Int.self, forKey: .largeDownloadMBThreshold) ?? 100
        devScanRoots = try c.decodeIfPresent([String].self, forKey: .devScanRoots) ?? []
        alertCPUThreshold = try c.decodeIfPresent(Double.self, forKey: .alertCPUThreshold) ?? 85
        alertRAMThreshold = try c.decodeIfPresent(Double.self, forKey: .alertRAMThreshold) ?? 85
        autoMonitorEnabled = try c.decodeIfPresent(Bool.self, forKey: .autoMonitorEnabled) ?? true
        autoMonitorIntervalMinutes = try c.decodeIfPresent(Int.self, forKey: .autoMonitorIntervalMinutes) ?? 15
        autoMonitorGraceHours = try c.decodeIfPresent(Int.self, forKey: .autoMonitorGraceHours) ?? 24
        autoMonitorMaxCPUPercent = try c.decodeIfPresent(Double.self, forKey: .autoMonitorMaxCPUPercent) ?? 45
        autoMonitorMinSizeMB = try c.decodeIfPresent(Int.self, forKey: .autoMonitorMinSizeMB) ?? 50
        autoMonitorNotifications = try c.decodeIfPresent(Bool.self, forKey: .autoMonitorNotifications) ?? true
        autoMemoryOptimizeEnabled = try c.decodeIfPresent(Bool.self, forKey: .autoMemoryOptimizeEnabled) ?? true
        autoMemoryTriggerRAMPercent = try c.decodeIfPresent(Double.self, forKey: .autoMemoryTriggerRAMPercent) ?? 78
        autoMemoryIdleMinutes = try c.decodeIfPresent(Int.self, forKey: .autoMemoryIdleMinutes) ?? 15
        autoMemoryMinProcessMB = try c.decodeIfPresent(Int.self, forKey: .autoMemoryMinProcessMB) ?? 250
        autoTerminateStatelessWorkers = try c.decodeIfPresent(Bool.self, forKey: .autoTerminateStatelessWorkers) ?? true
        excludedProcessNames = try c.decodeIfPresent([String].self, forKey: .excludedProcessNames) ?? []
        cleanCacheOnAppQuitEnabled = try c.decodeIfPresent(Bool.self, forKey: .cleanCacheOnAppQuitEnabled) ?? true
        quitCacheMode = try c.decodeIfPresent(QuitCachePolicyMode.self, forKey: .quitCacheMode) ?? .autoTrash
        quitCacheMinSizeMB = try c.decodeIfPresent(Int.self, forKey: .quitCacheMinSizeMB) ?? 5
        quitCacheExcludedBundleIDs = try c.decodeIfPresent([String].self, forKey: .quitCacheExcludedBundleIDs) ?? []
    }

    public static func defaultSettings(homeDirectory: String) -> AppSettings {
        AppSettings(
            refreshIntervalSeconds: 2.0,
            menuBarStyle: .both,
            staleDaysThreshold: 30,
            largeDownloadMBThreshold: 100,
            devScanRoots: [
                (homeDirectory as NSString).appendingPathComponent("Projects"),
                (homeDirectory as NSString).appendingPathComponent("Developer"),
                (homeDirectory as NSString).appendingPathComponent("Documents"),
                (homeDirectory as NSString).appendingPathComponent("Desktop")
            ],
            alertCPUThreshold: 85,
            alertRAMThreshold: 85,
            autoMonitorEnabled: true,
            autoMonitorIntervalMinutes: 15,
            autoMonitorGraceHours: 24,
            autoMonitorMaxCPUPercent: 45,
            autoMonitorMinSizeMB: 50,
            autoMonitorNotifications: true,
            autoMemoryOptimizeEnabled: true,
            autoMemoryTriggerRAMPercent: 78,
            autoMemoryIdleMinutes: 15,
            autoMemoryMinProcessMB: 250,
            autoTerminateStatelessWorkers: true,
            excludedProcessNames: [],
            cleanCacheOnAppQuitEnabled: true,
            quitCacheMode: .autoTrash,
            quitCacheMinSizeMB: 5,
            quitCacheExcludedBundleIDs: []
        )
    }
}

public struct SystemHardwareInfo: Equatable, Sendable {
    public let modelIdentifier: String
    public let chipSummary: String
    public let totalMemoryBytes: UInt64
    public let logicalCores: Int
    public let osVersion: String

    public init(
        modelIdentifier: String,
        chipSummary: String,
        totalMemoryBytes: UInt64,
        logicalCores: Int,
        osVersion: String
    ) {
        self.modelIdentifier = modelIdentifier
        self.chipSummary = chipSummary
        self.totalMemoryBytes = totalMemoryBytes
        self.logicalCores = logicalCores
        self.osVersion = osVersion
    }

    public static let unknown = SystemHardwareInfo(
        modelIdentifier: "Mac",
        chipSummary: "Apple Silicon / Intel",
        totalMemoryBytes: 0,
        logicalCores: 1,
        osVersion: ""
    )
}
