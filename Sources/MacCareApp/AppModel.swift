import Foundation
import SwiftUI
import AppKit
import ServiceManagement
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

    @Published var activeTab: DashboardTab = .overview
    @Published var settings: AppSettings {
        didSet {
            saveSettings()
            if oldValue.refreshIntervalSeconds != settings.refreshIntervalSeconds {
                restartTimer()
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
    private var scanTask: Task<Void, Never>?
    private var activeScanID: UUID? = nil
    private var isCollectingMetrics = false
    private var isDashboardVisible = false
    private let maxHistoryCount = 60
    private let settingsKey = "MacCare.AppSettings.v1"

    init() {
        let home = NSHomeDirectory()
        if let data = UserDefaults.standard.data(forKey: settingsKey),
           let decoded = try? JSONDecoder().decode(AppSettings.self, from: data) {
            self.settings = decoded
        } else {
            self.settings = AppSettings.defaultSettings(homeDirectory: home)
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
            let (snap, procs) = await Task.detached(priority: .utility) {
                (service.collectSnapshot(), includeProcesses ? service.readProcesses(limit: 120) : nil)
            }.value
            guard let self else { return }
            self.snapshot = snap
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

    private func warmUpAndStart() {
        // 첫 CPU 샘플은 틱 기준점을 저장하고, 0.35초 뒤 실제 %를 즉시 계산한다.
        _ = metricsService.collectSnapshot()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
            self?.refreshNow(includeProcesses: true)
        }
        restartTimer()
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
}
