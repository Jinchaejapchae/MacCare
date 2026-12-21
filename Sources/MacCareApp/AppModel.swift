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
    private var scanTask: Task<Void, Never>?
    private var activeScanID: UUID? = nil
    private var isCollectingMetrics = false
    private var isDashboardVisible = false
    private var snoozedAutoPaths: [String: Date] = [:]
    private let maxHistoryCount = 60
    private let settingsKey = "MacCare.AppSettings.v1"
    private let snoozeKey = "MacCare.SnoozedAutoPaths.v1"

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

        self.hardware = metricsService.readHardwareInfo()
        refreshLaunchAtLoginStatus()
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
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in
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

    private func postAutoCleanNotification(candidates: [AutoCleanupCandidate]) {
        guard settings.autoMonitorNotifications else { return }
        // .app 번들 외부에서 직접 바이너리를 실행할 때 UNUserNotificationCenter 예외 방지
        guard Bundle.main.bundleURL.pathExtension == "app", Bundle.main.bundleIdentifier != nil else {
            return
        }
        let center = UNUserNotificationCenter.current()
        let p1Count = candidates.filter { $0.priority == .p1 }.count
        let total = Formatters.bytes(candidates.reduce(0) { $0 &+ $1.item.sizeBytes })

        center.requestAuthorization(options: [.alert, .sound]) { granted, _ in
            guard granted else { return }
            let content = UNMutableNotificationContent()
            content.title = "MacCare 정리 제안 (\(candidates.count)개 · \(total))"
            if p1Count > 0 {
                content.body = "우선순위 P1 \(p1Count)개 포함 · 작업 중이지 않은 안전 캐시입니다. MacCare에서 확인 후 휴지통으로 이동하세요."
            } else {
                content.body = "작업 중이지 않은 안전 캐시를 찾았습니다. MacCare에서 우선순위를 확인하고 승인하세요."
            }
            let request = UNNotificationRequest(
                identifier: "MacCare.AutoProposal",
                content: content,
                trigger: nil
            )
            center.add(request, withCompletionHandler: nil)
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
}
