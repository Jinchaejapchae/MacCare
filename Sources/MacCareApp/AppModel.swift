import Foundation
import SwiftUI
import AppKit
import ServiceManagement
import UserNotifications
import MacCareCore

enum DashboardTab: String, CaseIterable, Identifiable {
    case overview = "현황"
    case processes = "프로세스"
    case cleanup = "디스크 최적화"
    case settings = "설정"

    var id: String { rawValue }

    var symbolName: String {
        switch self {
        case .overview: return "speedometer"
        case .processes: return "list.bullet.rectangle"
        case .cleanup: return "internaldrive"
        case .settings: return "gearshape"
        }
    }
}

@MainActor
final class AppModel: ObservableObject {
    static let shared = AppModel()

    var onOpenDashboard: (() -> Void)?

    @Published var snapshot: SystemSnapshot = .empty
    @Published var hardware: SystemHardwareInfo = .unknown
    @Published var cpuHistory: [Double] = []
    @Published var ramHistory: [Double] = []

    @Published var processes: [ProcessItem] = []
    @Published var processSort: ProcessSortMode = .cpu
    @Published var processQuery: String = ""
    @Published var processFilterTag: ProcessTag? = nil

    @Published var cleanupItems: [CleanupItem] = []
    @Published var selectedCleanupIDs: Set<String> = []
    @Published var isScanning: Bool = false
    @Published var scanPhase: String = ""
    @Published var lastScanDate: Date? = nil
    @Published var isCleaning: Bool = false
    @Published var cleanupResults: [CleanupResult] = []
    @Published var statusBanner: String? = nil

    // Dialog states stored on ObservableObject to avoid @State macro plugin requirement
    // when building with macOS 27+ CommandLineTools (without full Xcode).
    @Published var popoverPendingTerminate: ProcessItem? = nil
    @Published var terminateCandidate: ProcessItem? = nil
    @Published var forceTerminateCandidate: ProcessItem? = nil
    @Published var showCleanupConfirm: Bool = false

    // 저부하 자동 감지 & 우선순위 승인 제안 상태
    @Published var selfCPUPercent: Double = 0
    @Published var autoCandidates: [AutoCleanupCandidate] = []
    @Published var autoMonitorStatus: String = "저부하 대기 중"
    @Published var lastAutoCheckDate: Date? = nil
    @Published var isAutoChecking: Bool = false
    @Published var showAutoCleanConfirm: Bool = false
    @Published var autoCleanP1Only: Bool = false

    // 메모리·프로세스 자동 최적화 상태
    @Published var processSuggestions: [ProcessOptimizationCandidate] = []
    @Published var memoryOptimizerStatus: String = "대기 중 (3분 주기)"
    @Published var isOptimizingMemory: Bool = false
    @Published var lastMemoryOptimizeDate: Date? = nil

    // 앱 종료 시 캐시 자동 정리 상태
    @Published var quitCacheSuggestions: [AutoCleanupCandidate] = []
    @Published var quitCacheStatus: String = "앱 종료 감시 중 (유휴 CPU 0%)"

    // 최근 자동 최적화 / 앱 종료 캐시 정리 기록
    @Published var activityLog: [AutoActivityEntry] = []

    // 설정 입력 필드 (macOS 27 CommandLineTools @State 회피)
    @Published var excludedProcessDraft: String = ""
    @Published var quitCacheExcludedDraft: String = ""

    @Published var activeTab: DashboardTab = .overview
    @Published var settings: AppSettings {
        didSet {
            saveSettings()
            if oldValue.refreshIntervalSeconds != settings.refreshIntervalSeconds {
                restartTimer()
            }
            if oldValue.autoMonitorEnabled != settings.autoMonitorEnabled ||
                oldValue.autoMonitorIntervalMinutes != settings.autoMonitorIntervalMinutes {
                restartAutoMonitorTimer()
            }
            if oldValue.autoMemoryOptimizeEnabled != settings.autoMemoryOptimizeEnabled {
                restartMemoryOptimizerTimer()
            }
            if oldValue.cleanCacheOnAppQuitEnabled != settings.cleanCacheOnAppQuitEnabled ||
                oldValue.quitCacheMode != settings.quitCacheMode {
                updateQuitCacheStatusLabel()
            }
        }
    }

    @Published var launchAtLoginEnabled: Bool = false
    @Published var launchAtLoginAvailable: Bool = false
    @Published var launchAtLoginNote: String = ""

    private let metricsService = SystemMetricsService()
    private let scannerService = DiskScannerService()
    private let actionService = ActionService()

    private var timer: Timer?
    private var autoMonitorTimer: Timer?
    private var memoryOptimizerTimer: Timer?
    private var workspaceTerminationObserver: NSObjectProtocol?
    private var scanTask: Task<Void, Never>?
    private var activeScanID: UUID? = nil
    private var isCollectingMetrics = false
    private var isDashboardVisible = false
    private var snoozedAutoPaths: [String: Date] = [:]
    private var idleTracker = ProcessIdleTracker()
    private var deprioritizedPIDs: Set<Int32> = []
    private var quitCacheAppMeta: [String: (bundleID: String, appName: String)] = [:]
    private let maxHistoryCount = 60
    private let maxActivityLogCount = 30
    private let settingsKey = "MacCare.AppSettings.v1"
    private let snoozeKey = "MacCare.SnoozedAutoPaths.v1"
    private let activityLogKey = "MacCare.AutoActivityLog.v1"

    init() {
        let home = NSHomeDirectory()
        if let data = UserDefaults.standard.data(forKey: settingsKey),
           let decoded = try? JSONDecoder().decode(AppSettings.self, from: data) {
            self.settings = decoded
        } else {
            self.settings = AppSettings.defaultSettings(homeDirectory: home)
        }
        if let snoozeData = UserDefaults.standard.data(forKey: snoozeKey),
           let decodedSnooze = try? JSONDecoder().decode([String: Date].self, from: snoozeData) {
            let now = Date()
            self.snoozedAutoPaths = decodedSnooze.filter { $0.value > now }
        }
        if let logData = UserDefaults.standard.data(forKey: activityLogKey),
           let decodedLog = try? JSONDecoder().decode([AutoActivityEntry].self, from: logData) {
            self.activityLog = Array(decodedLog.prefix(maxActivityLogCount))
        }

        self.hardware = metricsService.readHardwareInfo()
        refreshLaunchAtLoginStatus()
        updateQuitCacheStatusLabel()
        startWorkspaceTerminationObserver()
        warmUpAndStart()
    }

    var menuBarLabel: String {
        Formatters.menuBarText(
            style: settings.menuBarStyle,
            cpuPercent: snapshot.cpu.totalPercent,
            memoryPercent: snapshot.memory.usedPercent
        )
    }

    var filteredProcesses: [ProcessItem] {
        let query = processQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let filtered = processes.filter { item in
            if let tag = processFilterTag, item.tag != tag {
                return false
            }
            if query.isEmpty {
                return true
            }
            return item.displayName.lowercased().contains(query)
                || item.command.lowercased().contains(query)
                || String(item.pid).contains(query)
        }

        switch processSort {
        case .cpu:
            return filtered.sorted { lhs, rhs in
                if lhs.cpuPercent != rhs.cpuPercent { return lhs.cpuPercent > rhs.cpuPercent }
                return lhs.memoryBytes > rhs.memoryBytes
            }
        case .memory:
            return filtered.sorted { lhs, rhs in
                if lhs.memoryBytes != rhs.memoryBytes { return lhs.memoryBytes > rhs.memoryBytes }
                return lhs.cpuPercent > rhs.cpuPercent
            }
        }
    }

    var topProcessesForPopover: [ProcessItem] {
        Array(
            processes
                .sorted { lhs, rhs in
                    if lhs.cpuPercent != rhs.cpuPercent { return lhs.cpuPercent > rhs.cpuPercent }
                    return lhs.memoryBytes > rhs.memoryBytes
                }
                .prefix(5)
        )
    }

    var totalReclaimableBytes: UInt64 {
        cleanupItems.reduce(0) { $0 &+ $1.sizeBytes }
    }

    var selectedCleanupItems: [CleanupItem] {
        cleanupItems.filter { selectedCleanupIDs.contains($0.id) }
    }

    var selectedCleanupBytes: UInt64 {
        selectedCleanupItems.reduce(0) { $0 &+ $1.sizeBytes }
    }

    var selectedHasDestructive: Bool {
        selectedCleanupItems.contains { $0.risk == .destructive }
    }

    func openDashboard(tab: DashboardTab? = nil) {
        if let tab {
            activeTab = tab
        }
        onOpenDashboard?()
    }

    func setDashboardVisible(_ visible: Bool) {
        isDashboardVisible = visible
        if visible {
            refreshNow(includeProcesses: true)
        }
    }

    func refreshNow(includeProcesses: Bool = true) {
        guard !isCollectingMetrics else { return }
        isCollectingMetrics = true

        let service = metricsService
        Task { [weak self] in
            let (snap, procs, selfCPU) = await Task.detached(priority: .utility) {
                (
                    service.collectSnapshot(),
                    includeProcesses ? service.readProcesses(limit: 120) : nil,
                    service.readSelfCPUPercent()
                )
            }.value
            guard let self else { return }
            self.snapshot = snap
            self.selfCPUPercent = selfCPU
            self.appendHistory(cpu: snap.cpu.totalPercent, ram: snap.memory.usedPercent)
            if let procs {
                self.processes = procs
                self.idleTracker.update(processes: procs, now: Date())
            }
            self.isCollectingMetrics = false
        }
    }

    private enum ScanEvent: Sendable {
        case progress(ScanProgress)
        case finished([CleanupItem])
    }

    func startCleanupScan() {
        guard !isScanning else { return }
        scanTask?.cancel()
        let scanID = UUID()
        activeScanID = scanID
        isScanning = true
        scanPhase = "스캔 준비 중…"
        cleanupResults = []
        statusBanner = nil

        let currentSettings = settings
        let home = NSHomeDirectory()
        let scanner = scannerService

        let task = Task { [weak self] in
            let stream = AsyncStream<ScanEvent> { continuation in
                let worker = Task.detached(priority: .utility) {
                    let items = scanner.scanAll(settings: currentSettings, homeDirectory: home) { progress in
                        if !Task.isCancelled {
                            continuation.yield(.progress(progress))
                        }
                    }
                    if !Task.isCancelled {
                        continuation.yield(.finished(items))
                    }
                    continuation.finish()
                }
                continuation.onTermination = { _ in
                    worker.cancel()
                }
            }

            for await event in stream {
                guard let self, !Task.isCancelled, self.isScanning, self.activeScanID == scanID else {
                    break
                }
                switch event {
                case .progress(let progress):
                    self.scanPhase = "\(progress.phase) (\(progress.scannedCount)개 발견)"
                case .finished(let items):
                    self.cleanupItems = items
                    self.selectedCleanupIDs = Set(items.filter { $0.recommendedSelected }.map { $0.id })
                    self.isScanning = false
                    self.activeScanID = nil
                    self.scanPhase = ""
                    self.lastScanDate = Date()
                    let totalText = Formatters.bytes(self.totalReclaimableBytes)
                    self.statusBanner = "스캔 완료: \(items.count)개 항목 · 최대 \(totalText) 확인됨 (아직 삭제되지 않음)"
                }
            }
        }
        scanTask = task
    }

    func cancelScan() {
        scanTask?.cancel()
        scanTask = nil
        activeScanID = nil
        isScanning = false
        scanPhase = ""
        statusBanner = "스캔을 중단했습니다."
    }

    func toggleSelection(for itemID: String) {
        if selectedCleanupIDs.contains(itemID) {
            selectedCleanupIDs.remove(itemID)
        } else {
            selectedCleanupIDs.insert(itemID)
        }
    }

    func selectSafeRecommended() {
        selectedCleanupIDs = Set(cleanupItems.filter { $0.recommendedSelected && $0.risk == .safe }.map { $0.id })
    }

    func clearSelection() {
        selectedCleanupIDs.removeAll()
    }

    func runSelectedCleanup() {
        let targets = selectedCleanupItems
        guard !targets.isEmpty, !isCleaning else { return }

        isCleaning = true
        statusBanner = "\(targets.count)개 항목 정리 중…"
        let service = actionService
        let home = NSHomeDirectory()

        Task { [weak self] in
            let results = await Task.detached(priority: .userInitiated) {
                service.executeCleanup(items: targets, homeDirectory: home)
            }.value
            guard let self else { return }
            self.cleanupResults = results
            let succeededIDs = Set(results.filter { $0.succeeded }.map { $0.item.id })
            let freed = results.filter { $0.succeeded }.reduce(UInt64(0)) { $0 &+ $1.freedBytes }
            let failedCount = results.filter { !$0.succeeded }.count

            self.cleanupItems.removeAll { succeededIDs.contains($0.id) }
            self.selectedCleanupIDs.subtract(succeededIDs)
            self.isCleaning = false

            if failedCount == 0 {
                self.statusBanner = "정리 완료: \(succeededIDs.count)개 항목 · 약 \(Formatters.bytes(freed)) 확보"
            } else {
                self.statusBanner = "정리 부분 완료: 성공 \(succeededIDs.count)개 (\(Formatters.bytes(freed))), 실패 \(failedCount)개"
            }
            self.refreshNow(includeProcesses: false)
        }
    }

    func terminate(_ item: ProcessItem, force: Bool = false) {
        let (ok, message) = actionService.terminateProcess(item, force: force)
        statusBanner = message
        if ok {
            processSuggestions.removeAll { $0.process.pid == item.pid }
            Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 800_000_000)
                self?.refreshNow(includeProcesses: true)
            }
        }
    }

    func revealInFinder(_ path: String) {
        actionService.revealInFinder(path: path)
    }

    func items(in category: CleanupCategory) -> [CleanupItem] {
        cleanupItems.filter { $0.category == category }
    }

    func addScanRoot(path: String) {
        let standardized = CleanupSafety.standardize((path as NSString).expandingTildeInPath)
        guard !standardized.isEmpty, !settings.devScanRoots.contains(standardized) else { return }
        settings.devScanRoots.append(standardized)
    }

    func removeScanRoot(path: String) {
        settings.devScanRoots.removeAll { $0 == path }
    }

    func chooseAndAddScanRoot() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "폴더 추가"
        panel.message = "오래된 node_modules를 탐색할 상위 폴더를 선택하세요."
        if panel.runModal() == .OK, let url = panel.url {
            addScanRoot(path: url.path)
        }
    }

    func setLaunchAtLogin(_ enabled: Bool) {
        guard launchAtLoginAvailable else { return }
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            refreshLaunchAtLoginStatus()
        } catch {
            launchAtLoginNote = "로그인 항목 설정 실패: \(error.localizedDescription)"
            refreshLaunchAtLoginStatus()
        }
    }

    func refreshLaunchAtLoginStatus() {
        let isAppBundle = Bundle.main.bundleURL.pathExtension == "app"
        launchAtLoginAvailable = isAppBundle
        guard isAppBundle else {
            launchAtLoginEnabled = false
            launchAtLoginNote = ".app 번들로 설치한 뒤 사용할 수 있습니다."
            return
        }
        let status = SMAppService.mainApp.status
        launchAtLoginEnabled = (status == .enabled)
        switch status {
        case .enabled:
            launchAtLoginNote = "로그인할 때 메뉴바에 자동 실행됩니다."
        case .requiresApproval:
            launchAtLoginNote = "시스템 설정 > 일반 > 로그인 항목에서 허용이 필요합니다."
        case .notRegistered, .notFound:
            launchAtLoginNote = "꺼짐"
        @unknown default:
            launchAtLoginNote = ""
        }
    }

    func resetDefaults() {
        settings = AppSettings.defaultSettings(homeDirectory: NSHomeDirectory())
        statusBanner = "설정을 기본값으로 되돌렸습니다."
    }

    // MARK: - Low-Overhead Auto Monitor (Ask Before Trash)

    var autoP1Candidates: [AutoCleanupCandidate] {
        autoCandidates.filter { $0.priority == .p1 }
    }

    var autoProposalTotalBytes: UInt64 {
        autoCandidates.reduce(0) { $0 &+ $1.item.sizeBytes }
    }

    var autoProposalPendingTargets: [CleanupItem] {
        let pool = autoCleanP1Only ? autoP1Candidates : autoCandidates
        return pool.map { $0.item }
    }

    func priorityInfo(for item: CleanupItem) -> (priority: CleanupPriority, reason: String) {
        AutoCleanPolicy.classifyPriority(for: item, diskUsedPercent: snapshot.disk.usedPercent)
    }

    func runAutoMonitorCheck(manual: Bool = false) {
        guard !isAutoChecking, !isScanning, !isCleaning else { return }

        if !manual {
            let gate = AutoCleanPolicy.shouldRunBackgroundScan(
                currentCPUPercent: snapshot.cpu.totalPercent,
                memoryPressure: snapshot.memory.pressure,
                settings: settings
            )
            guard gate.allowed else {
                autoMonitorStatus = gate.reason
                return
            }
        }

        isAutoChecking = true
        autoMonitorStatus = "저부하 감지 중…"
        let currentSettings = settings
        let diskUsed = snapshot.disk.usedPercent
        let snoozed = snoozedAutoPaths
        let home = NSHomeDirectory()
        let metrics = metricsService
        let scanner = scannerService
        let previousIDs = Set(autoCandidates.map { $0.id })

        Task { [weak self] in
            let (found, selfCPU) = await Task.detached(priority: .background) {
                let procCommands = metrics.readProcesses(limit: 120).map { $0.command }
                let candidates = scanner.scanAutoSafeCandidates(
                    settings: currentSettings,
                    activeProcessCommands: procCommands,
                    diskUsedPercent: diskUsed,
                    snoozedPaths: snoozed,
                    homeDirectory: home,
                    timeBudgetSeconds: 1.5
                )
                return (candidates, metrics.readSelfCPUPercent())
            }.value

            guard let self else { return }
            self.isAutoChecking = false
            self.selfCPUPercent = selfCPU
            self.lastAutoCheckDate = Date()
            self.autoCandidates = found

            if found.isEmpty {
                self.autoMonitorStatus = manual
                    ? "지금 정리할 비활성 안전 캐시가 없습니다."
                    : "저부하 대기 중 · 제안 항목 없음"
            } else {
                let p1Count = found.filter { $0.priority == .p1 }.count
                let totalText = Formatters.bytes(found.reduce(0) { $0 &+ $1.item.sizeBytes })
                self.autoMonitorStatus = "승인 대기: \(found.count)개 (P1 \(p1Count)개) · \(totalText)"
                let hasNew = found.contains { !previousIDs.contains($0.id) }
                if hasNew || manual {
                    self.postAutoCleanNotification(candidates: found)
                }
            }
        }
    }

    func requestAutoCleanConfirm(p1Only: Bool) {
        let targets = p1Only ? autoP1Candidates : autoCandidates
        guard !targets.isEmpty else { return }
        autoCleanP1Only = p1Only
        showAutoCleanConfirm = true
    }

    func executeApprovedAutoClean() {
        let targets = autoProposalPendingTargets
        guard !targets.isEmpty, !isCleaning else { return }

        isCleaning = true
        statusBanner = "승인한 안전 캐시 \(targets.count)개 휴지통으로 이동 중…"
        let service = actionService
        let home = NSHomeDirectory()

        Task { [weak self] in
            let results = await Task.detached(priority: .userInitiated) {
                service.executeCleanup(items: targets, homeDirectory: home)
            }.value
            guard let self else { return }
            self.cleanupResults = results
            let succeededIDs = Set(results.filter { $0.succeeded }.map { $0.item.id })
            let freed = results.filter { $0.succeeded }.reduce(UInt64(0)) { $0 &+ $1.freedBytes }
            let failedCount = results.filter { !$0.succeeded }.count

            self.autoCandidates.removeAll { succeededIDs.contains($0.id) }
            self.cleanupItems.removeAll { succeededIDs.contains($0.id) }
            self.selectedCleanupIDs.subtract(succeededIDs)
            self.isCleaning = false

            if failedCount == 0 {
                self.statusBanner = "자동 제안 정리 완료: \(succeededIDs.count)개 · 약 \(Formatters.bytes(freed)) 휴지통 이동"
            } else {
                self.statusBanner = "자동 제안 정리 부분 완료: 성공 \(succeededIDs.count)개 (\(Formatters.bytes(freed))), 실패 \(failedCount)개"
            }
            if !succeededIDs.isEmpty {
                self.recordActivity(
                    kind: .autoCacheCleaned,
                    title: "안전 캐시 \(succeededIDs.count)개 정리",
                    detail: "승인 후 휴지통으로 이동됨",
                    reclaimedBytes: freed
                )
            }
            self.autoMonitorStatus = self.autoCandidates.isEmpty ? "저부하 대기 중 · 정리 완료" : "남은 승인 대기: \(self.autoCandidates.count)개"
            self.refreshNow(includeProcesses: false)
        }
    }

    func snoozeAutoProposal(hours: Double = 6.0) {
        let until = Date().addingTimeInterval(hours * 3_600.0)
        for candidate in autoCandidates {
            let key = CleanupSafety.standardize(candidate.item.path).lowercased()
            snoozedAutoPaths[key] = until
        }
        saveSnoozedPaths()
        autoCandidates = []
        autoMonitorStatus = "제안을 \(Int(hours))시간 동안 보류했습니다."
    }

    // MARK: - Automatic Memory & Process Optimizer

    func optimizeMemoryAndProcesses(manual: Bool = false) {
        guard !isOptimizingMemory else { return }
        if !manual && !settings.autoMemoryOptimizeEnabled {
            memoryOptimizerStatus = "자동 최적화 꺼짐"
            return
        }

        isOptimizingMemory = true
        if manual {
            memoryOptimizerStatus = "유휴 메모리·프로세스 분석 중…"
        }

        let currentSettings = settings
        let frontmostPID = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let currentTracker = idleTracker
        let alreadyDeprioritized = deprioritizedPIDs
        let metrics = metricsService
        let actions = actionService

        Task { [weak self] in
            let outcome = await Task.detached(priority: .background) {
                let snap = metrics.collectSnapshot()
                let procs = metrics.readProcesses(limit: 180)
                let now = Date()

                var updatedTracker = currentTracker
                updatedTracker.update(processes: procs, now: now)

                let livePIDs = Set(procs.map { $0.pid })
                var updatedDeprioritized = alreadyDeprioritized.intersection(livePIDs)

                let plan = ProcessMemoryOptimizer.evaluate(
                    processes: procs,
                    memory: snap.memory,
                    idleTracker: updatedTracker,
                    now: now,
                    settings: currentSettings,
                    frontmostPID: frontmostPID,
                    alreadyDeprioritizedPIDs: updatedDeprioritized,
                    forceManual: manual
                )

                var terminatedCount = 0
                var deprioritizedCount = 0
                var reclaimedBytes: UInt64 = 0
                var newLogs: [AutoActivityEntry] = []

                for candidate in plan.autoActions {
                    switch candidate.action {
                    case .terminateIdleWorker:
                        let (ok, _) = actions.terminateProcess(candidate.process, force: false)
                        if ok {
                            terminatedCount += 1
                            reclaimedBytes &+= candidate.process.memoryBytes
                            updatedTracker.remove(pid: candidate.process.pid)
                            updatedDeprioritized.remove(candidate.process.pid)
                            newLogs.append(
                                AutoActivityEntry(
                                    timestamp: now,
                                    kind: .processOptimized,
                                    title: "\(candidate.process.displayName) 안전 종료",
                                    detail: candidate.reason,
                                    reclaimedBytes: candidate.process.memoryBytes
                                )
                            )
                        }
                    case .deprioritize:
                        let (ok, _) = actions.deprioritizeProcess(candidate.process, niceValue: 10)
                        if ok {
                            deprioritizedCount += 1
                            updatedDeprioritized.insert(candidate.process.pid)
                            newLogs.append(
                                AutoActivityEntry(
                                    timestamp: now,
                                    kind: .processOptimized,
                                    title: "\(candidate.process.displayName) 우선순위 하향",
                                    detail: candidate.reason,
                                    reclaimedBytes: 0
                                )
                            )
                        }
                    case .suggestTerminate:
                        break
                    }
                }

                let selfCPU = metrics.readSelfCPUPercent()
                return (snap, procs, updatedTracker, updatedDeprioritized, plan.suggestions, terminatedCount, deprioritizedCount, reclaimedBytes, newLogs, selfCPU)
            }.value

            guard let self else { return }
            let (snap, procs, updatedTracker, updatedDeprioritized, suggestions, terminatedCount, deprioritizedCount, reclaimedBytes, newLogs, selfCPU) = outcome

            self.isOptimizingMemory = false
            self.snapshot = snap
            self.processes = procs
            self.idleTracker = updatedTracker
            self.deprioritizedPIDs = updatedDeprioritized
            self.processSuggestions = suggestions
            self.selfCPUPercent = selfCPU
            self.lastMemoryOptimizeDate = Date()

            for entry in newLogs {
                self.recordActivity(entry)
            }

            if terminatedCount > 0 || deprioritizedCount > 0 {
                var parts: [String] = []
                if terminatedCount > 0 {
                    parts.append("유휴 워커 \(terminatedCount)개 종료(\(Formatters.bytes(reclaimedBytes)))")
                }
                if deprioritizedCount > 0 {
                    parts.append("백그라운드 \(deprioritizedCount)개 우선순위 하향")
                }
                let summary = parts.joined(separator: " · ")
                self.memoryOptimizerStatus = "최적화 완료: \(summary)"
                if manual {
                    self.statusBanner = "메모리·프로세스 최적화 완료: \(summary)"
                }
            } else if !suggestions.isEmpty {
                self.memoryOptimizerStatus = "직접 확인 필요한 유휴 고메모리 프로세스 \(suggestions.count)개"
                if manual {
                    self.statusBanner = "자동 종료 대상은 없으며, 확인 후 종료할 유휴 프로세스 \(suggestions.count)개를 표시했습니다."
                }
            } else {
                let ramPct = Formatters.compactPercent(snap.memory.usedPercent)
                self.memoryOptimizerStatus = manual
                    ? "지금 정리할 불필요 유휴 프로세스가 없습니다 (RAM \(ramPct))."
                    : "정상 감시 중 (RAM \(ramPct) · 3분 주기)"
                if manual {
                    self.statusBanner = "메모리·프로세스 점검 완료: 불필요한 유휴 프로세스가 없습니다."
                }
            }
        }
    }

    func dismissProcessSuggestion(_ candidate: ProcessOptimizationCandidate) {
        processSuggestions.removeAll { $0.id == candidate.id }
    }

    func addExcludedProcess(_ raw: String) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if !settings.excludedProcessNames.contains(where: { $0.caseInsensitiveCompare(trimmed) == .orderedSame }) {
            settings.excludedProcessNames.append(trimmed)
        }
        excludedProcessDraft = ""
    }

    func removeExcludedProcess(_ name: String) {
        settings.excludedProcessNames.removeAll { $0 == name }
    }

    // MARK: - App-Quit Cache Auto Cleaner (Event-Driven, 0% Idle CPU)

    private func startWorkspaceTerminationObserver() {
        workspaceTerminationObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didTerminateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else {
                return
            }
            // 브라우저/Electron 렌더러 등 배경 전용 헬퍼(.prohibited) 종료는 본체 앱 실행 중일 수 있으므로 무시한다.
            guard app.activationPolicy != .prohibited else { return }
            let bundleID = app.bundleIdentifier ?? ""
            let appName = app.localizedName ?? ""
            Task { @MainActor [weak self] in
                self?.handleApplicationTerminated(bundleID: bundleID, appName: appName)
            }
        }
    }

    /// bundleID(빈 문자열 포함)와 localizedName 모두를 대조해 앱 또는 동일 번들 패밀리가 재실행 중인지 확인한다.
    private func isApplicationRunning(bundleID: String, appName: String) -> Bool {
        let lowerBundle = bundleID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let lowerName = appName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

        for running in NSWorkspace.shared.runningApplications {
            if !lowerBundle.isEmpty, let runningBundle = running.bundleIdentifier?.lowercased(), !runningBundle.isEmpty {
                if runningBundle == lowerBundle ||
                    runningBundle.hasPrefix(lowerBundle + ".") ||
                    lowerBundle.hasPrefix(runningBundle + ".") {
                    return true
                }
            }
            if !lowerName.isEmpty, let runningName = running.localizedName?.lowercased(), !runningName.isEmpty {
                if runningName == lowerName {
                    return true
                }
            }
        }
        return false
    }

    private func handleApplicationTerminated(bundleID: String, appName: String) {
        guard settings.cleanCacheOnAppQuitEnabled else { return }
        guard AppQuitCachePolicy.isEligibleApp(
            bundleID: bundleID,
            appName: appName,
            excluded: settings.quitCacheExcludedBundleIDs
        ) else {
            return
        }

        let currentSettings = settings
        let home = NSHomeDirectory()
        let scanner = scannerService
        let actions = actionService
        let label = appName.isEmpty ? bundleID : appName

        Task { [weak self] in
            // 앱이 종료 직후 파일을 정리할 시간을 주고, 자동 재시작(업데이트 등) 여부를 확인한다.
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            guard let self, self.settings.cleanCacheOnAppQuitEnabled else { return }
            guard !self.isApplicationRunning(bundleID: bundleID, appName: appName) else { return }

            let items = await Task.detached(priority: .background) {
                scanner.scanQuitCaches(
                    bundleID: bundleID,
                    appName: appName,
                    minSizeMB: currentSettings.quitCacheMinSizeMB,
                    excluded: currentSettings.quitCacheExcludedBundleIDs,
                    homeDirectory: home,
                    timeBudgetSeconds: 1.2
                )
            }.value

            guard !items.isEmpty else { return }
            // 스캔(최대 1.2초) 도중 앱이 재실행되었다면 캐시를 건드리지 않고 즉시 중단한다 (TOCTOU 방지).
            guard self.settings.cleanCacheOnAppQuitEnabled,
                  !self.isApplicationRunning(bundleID: bundleID, appName: appName) else {
                return
            }

            if self.settings.quitCacheMode == .autoTrash {
                let results = await Task.detached(priority: .utility) {
                    actions.executeCleanup(items: items, homeDirectory: home)
                }.value

                let succeeded = results.filter { $0.succeeded }
                let freed = succeeded.reduce(UInt64(0)) { $0 &+ $1.freedBytes }
                guard !succeeded.isEmpty else { return }

                let summary = "\(label) 종료 캐시 \(succeeded.count)개 · \(Formatters.bytes(freed)) 휴지통 이동"
                self.quitCacheStatus = summary
                self.recordActivity(
                    kind: .quitCacheCleaned,
                    title: "\(label) 종료 시 캐시 정리",
                    detail: "\(succeeded.count)개 캐시 폴더 휴지통 이동",
                    reclaimedBytes: freed
                )
                if freed >= 50_000_000 {
                    self.postSimpleNotification(
                        identifier: "MacCare.QuitCache.\(bundleID.isEmpty ? label : bundleID)",
                        title: "MacCare 앱 종료 캐시 정리",
                        body: summary
                    )
                }
            } else {
                let diskUsed = self.snapshot.disk.usedPercent
                let existingKeys = Set(self.quitCacheSuggestions.map { CleanupSafety.standardize($0.item.path).lowercased() })
                var addedBytes: UInt64 = 0
                var addedCount = 0

                for item in items {
                    let key = CleanupSafety.standardize(item.path).lowercased()
                    guard !existingKeys.contains(key) else { continue }
                    let pInfo = AutoCleanPolicy.classifyPriority(for: item, diskUsedPercent: diskUsed)
                    self.quitCacheAppMeta[item.id] = (bundleID: bundleID, appName: appName)
                    self.quitCacheSuggestions.append(
                        AutoCleanupCandidate(
                            item: item,
                            priority: pInfo.priority,
                            reason: "\(label) 종료 직후 감지된 캐시"
                        )
                    )
                    addedBytes &+= item.sizeBytes
                    addedCount += 1
                }

                if addedCount > 0 {
                    self.quitCacheSuggestions.sort { lhs, rhs in
                        if lhs.priority != rhs.priority { return lhs.priority < rhs.priority }
                        return lhs.item.sizeBytes > rhs.item.sizeBytes
                    }
                    self.quitCacheStatus = "\(label) 종료 캐시 승인 대기 (\(Formatters.bytes(addedBytes)))"
                    self.postSimpleNotification(
                        identifier: "MacCare.QuitCacheAsk",
                        title: "MacCare 앱 종료 캐시 확인",
                        body: "\(label) 종료 후 \(Formatters.bytes(addedBytes)) 캐시가 남았습니다. 확인 후 휴지통으로 이동하세요."
                    )
                }
            }
        }
    }

    func approveQuitCacheSuggestions(_ candidates: [AutoCleanupCandidate]? = nil) {
        let requested = candidates ?? quitCacheSuggestions
        guard !requested.isEmpty, !isCleaning else { return }

        // 승인 시점에 앱이 다시 실행 중이면 보호를 위해 해당 캐시는 건너뛴다.
        var eligible: [CleanupItem] = []
        var skippedRunningIDs = Set<String>()
        for candidate in requested {
            if let meta = quitCacheAppMeta[candidate.id],
               isApplicationRunning(bundleID: meta.bundleID, appName: meta.appName) {
                skippedRunningIDs.insert(candidate.id)
                continue
            }
            eligible.append(candidate.item)
        }

        if !skippedRunningIDs.isEmpty {
            quitCacheSuggestions.removeAll { skippedRunningIDs.contains($0.id) }
            for id in skippedRunningIDs { quitCacheAppMeta.removeValue(forKey: id) }
        }

        guard !eligible.isEmpty else {
            statusBanner = "앱이 다시 실행 중이어서 캐시 정리를 건너뛰었습니다."
            updateQuitCacheStatusLabel()
            return
        }

        isCleaning = true
        let service = actionService
        let home = NSHomeDirectory()
        let skippedCount = skippedRunningIDs.count

        Task { [weak self] in
            let results = await Task.detached(priority: .userInitiated) {
                service.executeCleanup(items: eligible, homeDirectory: home)
            }.value
            guard let self else { return }
            self.isCleaning = false

            let succeededIDs = Set(results.filter { $0.succeeded }.map { $0.item.id })
            let missingIDs = Set(
                results
                    .filter { !$0.succeeded && !FileManager.default.fileExists(atPath: $0.item.path) }
                    .map { $0.item.id }
            )
            let removeIDs = succeededIDs.union(missingIDs)
            let freed = results.filter { $0.succeeded }.reduce(UInt64(0)) { $0 &+ $1.freedBytes }

            self.quitCacheSuggestions.removeAll { removeIDs.contains($0.id) }
            for id in removeIDs { self.quitCacheAppMeta.removeValue(forKey: id) }

            if !succeededIDs.isEmpty {
                let skipSuffix = skippedCount > 0 ? " (재실행 앱 \(skippedCount)개 제외)" : ""
                self.statusBanner = "앱 종료 캐시 \(succeededIDs.count)개 · \(Formatters.bytes(freed)) 휴지통 이동 완료\(skipSuffix)"
                self.recordActivity(
                    kind: .quitCacheCleaned,
                    title: "앱 종료 캐시 \(succeededIDs.count)개 승인 정리",
                    detail: "휴지통으로 이동됨",
                    reclaimedBytes: freed
                )
            } else if skippedCount > 0 {
                self.statusBanner = "재실행 중인 앱 \(skippedCount)개의 캐시는 보호를 위해 건너뛰었습니다."
            }
            self.updateQuitCacheStatusLabel()
        }
    }

    func dismissQuitCacheSuggestions() {
        quitCacheSuggestions = []
        quitCacheAppMeta = [:]
        updateQuitCacheStatusLabel()
    }

    func addQuitCacheExcluded(_ raw: String) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if !settings.quitCacheExcludedBundleIDs.contains(where: { $0.caseInsensitiveCompare(trimmed) == .orderedSame }) {
            settings.quitCacheExcludedBundleIDs.append(trimmed)
        }
        quitCacheExcludedDraft = ""
    }

    func removeQuitCacheExcluded(_ id: String) {
        settings.quitCacheExcludedBundleIDs.removeAll { $0 == id }
    }

    func clearActivityLog() {
        activityLog = []
        saveActivityLog()
    }

    private func recordActivity(kind: AutoActivityKind, title: String, detail: String, reclaimedBytes: UInt64) {
        recordActivity(AutoActivityEntry(kind: kind, title: title, detail: detail, reclaimedBytes: reclaimedBytes))
    }

    private func recordActivity(_ entry: AutoActivityEntry) {
        activityLog.insert(entry, at: 0)
        if activityLog.count > maxActivityLogCount {
            activityLog = Array(activityLog.prefix(maxActivityLogCount))
        }
        saveActivityLog()
    }

    private func updateQuitCacheStatusLabel() {
        if !settings.cleanCacheOnAppQuitEnabled {
            quitCacheStatus = "앱 종료 시 캐시 정리 꺼짐"
        } else {
            quitCacheStatus = "앱 종료 감시 중 · \(settings.quitCacheMode.rawValue) (유휴 CPU 0%)"
        }
    }

    private func postAutoCleanNotification(candidates: [AutoCleanupCandidate]) {
        let p1Count = candidates.filter { $0.priority == .p1 }.count
        let total = Formatters.bytes(candidates.reduce(0) { $0 &+ $1.item.sizeBytes })
        let body = p1Count > 0
            ? "우선순위 P1 \(p1Count)개 포함 · 작업 중이지 않은 안전 캐시입니다. MacCare에서 확인 후 휴지통으로 이동하세요."
            : "작업 중이지 않은 안전 캐시를 찾았습니다. MacCare에서 우선순위를 확인하고 승인하세요."
        postSimpleNotification(
            identifier: "MacCare.AutoProposal",
            title: "MacCare 정리 제안 (\(candidates.count)개 · \(total))",
            body: body
        )
    }

    private func postSimpleNotification(identifier: String, title: String, body: String) {
        guard settings.autoMonitorNotifications else { return }
        // .app 번들 외부에서 직접 바이너리를 실행할 때 UNUserNotificationCenter 예외 방지
        guard Bundle.main.bundleURL.pathExtension == "app", Bundle.main.bundleIdentifier != nil else {
            return
        }
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { granted, _ in
            guard granted else { return }
            let content = UNMutableNotificationContent()
            content.title = title
            content.body = body
            let request = UNNotificationRequest(
                identifier: identifier,
                content: content,
                trigger: nil
            )
            UNUserNotificationCenter.current().add(request, withCompletionHandler: nil)
        }
    }

    private func warmUpAndStart() {
        // 첫 CPU 샘플과 자가 부하 기준점을 저장하고, 0.35초 뒤 실제 %를 즉시 계산한다.
        _ = metricsService.collectSnapshot()
        _ = metricsService.readSelfCPUPercent()
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 350_000_000)
            self?.refreshNow(includeProcesses: true)
        }
        restartTimer()
        restartAutoMonitorTimer()
        restartMemoryOptimizerTimer()
    }

    private func restartTimer() {
        timer?.invalidate()
        let interval = max(1.0, min(10.0, settings.refreshIntervalSeconds))
        timer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.refreshNow(includeProcesses: self.isDashboardVisible)
            }
        }
        timer?.tolerance = interval * 0.2
    }

    private func restartAutoMonitorTimer() {
        autoMonitorTimer?.invalidate()
        guard settings.autoMonitorEnabled else {
            autoMonitorStatus = "자동 감지 꺼짐"
            return
        }
        autoMonitorStatus = "저부하 대기 중 (\(settings.autoMonitorIntervalMinutes)분 주기)"
        let interval = Double(max(5, min(120, settings.autoMonitorIntervalMinutes))) * 60.0
        autoMonitorTimer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.runAutoMonitorCheck(manual: false)
            }
        }
        // 시스템 전력/타이머 통합을 허용해 유휴 CPU 점유를 최소화한다.
        autoMonitorTimer?.tolerance = interval * 0.25
    }

    private func restartMemoryOptimizerTimer() {
        memoryOptimizerTimer?.invalidate()
        guard settings.autoMemoryOptimizeEnabled else {
            memoryOptimizerStatus = "자동 최적화 꺼짐"
            return
        }
        memoryOptimizerStatus = "정상 감시 중 (3분 주기 · RAM \(Int(settings.autoMemoryTriggerRAMPercent))%+)"
        let interval: TimeInterval = 180.0
        memoryOptimizerTimer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.optimizeMemoryAndProcesses(manual: false)
            }
        }
        memoryOptimizerTimer?.tolerance = 45.0
    }

    private func appendHistory(cpu: Double, ram: Double) {
        cpuHistory.append(cpu)
        if cpuHistory.count > maxHistoryCount {
            cpuHistory.removeFirst(cpuHistory.count - maxHistoryCount)
        }
        ramHistory.append(ram)
        if ramHistory.count > maxHistoryCount {
            ramHistory.removeFirst(ramHistory.count - maxHistoryCount)
        }
    }

    private func saveSettings() {
        if let data = try? JSONEncoder().encode(settings) {
            UserDefaults.standard.set(data, forKey: settingsKey)
        }
    }

    private func saveSnoozedPaths() {
        let now = Date()
        let pruned = snoozedAutoPaths.filter { $0.value > now }
        snoozedAutoPaths = pruned
        if let data = try? JSONEncoder().encode(pruned) {
            UserDefaults.standard.set(data, forKey: snoozeKey)
        }
    }

    private func saveActivityLog() {
        if let data = try? JSONEncoder().encode(activityLog) {
            UserDefaults.standard.set(data, forKey: activityLogKey)
        }
    }
}
