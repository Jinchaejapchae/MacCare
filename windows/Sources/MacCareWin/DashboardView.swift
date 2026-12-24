#if os(Windows)
import Foundation
import SwiftCrossUI
import MacCareCore
import MacCareWinCore

/// 맥 `DashboardView`와 같은 구성: 왼쪽 사이드바(현황 · 프로세스 · 디스크 최적화 · 설정) + 상태 배너 + 탭 내용.
struct DashboardView: View {
    var model: AppModel

    @Environment(\.chooseFile) var chooseFile

    var body: some View {
        NavigationSplitView {
            VStack(alignment: .leading, spacing: 0) {
                List(
                    DashboardTab.allCases,
                    id: \.self,
                    selection: Binding<DashboardTab?>(
                        get: { model.activeTab },
                        set: { if let selected = $0 { model.activeTab = selected } }
                    )
                ) { tab in
                    Text(tab.description)
                        .padding(.vertical, 4)
                }
                Spacer()
                VStack(alignment: .leading, spacing: 4) {
                    Divider()
                    Text(model.hardware.modelIdentifier)
                        .font(.caption2.weight(.medium))
                        .lineLimit(2)
                    Text("\(model.hardware.logicalCores)코어 · \(Formatters.memoryGB(model.hardware.totalMemoryBytes))")
                        .font(.caption2)
                        .foregroundColor(Palette.secondary)
                }
                .padding(.horizontal, 12)
                .padding(.bottom, 10)
            }
            .frame(minWidth: 158, idealWidth: 174, maxWidth: 210)
        } detail: {
            VStack(alignment: .leading, spacing: 0) {
                if let banner = model.statusBanner {
                    HStack(spacing: 8) {
                        Text("ℹ")
                            .font(.caption)
                            .foregroundColor(Palette.secondary)
                        Text(banner)
                            .font(.caption)
                            .lineLimit(2)
                        Spacer()
                        Button("✕") {
                            model.statusBanner = nil
                        }
                        .buttonStyle(.borderless)
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                    .background(Palette.banner)
                    Divider()
                }

                switch model.activeTab {
                case .overview:
                    overviewTab
                case .processes:
                    processesTab
                case .cleanup:
                    cleanupTab
                case .settings:
                    settingsTab
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .frame(minWidth: 780, minHeight: 520)
        .onAppear { model.setDashboardVisible(true) }
        .onDisappear { model.setDashboardVisible(false) }
        .alert(terminateTitle, isPresented: Binding(
            get: { model.terminateCandidate != nil },
            set: { if !$0 { model.terminateCandidate = nil } }
        )) {
            Button("정상 종료 (창 닫기 요청)") {
                if let proc = model.terminateCandidate {
                    model.terminate(proc, force: false)
                }
                model.terminateCandidate = nil
            }
            Button("강제 종료...") {
                model.forceTerminateCandidate = model.terminateCandidate
                model.terminateCandidate = nil
            }
            Button("취소") {
                model.terminateCandidate = nil
            }
        }
        .alert(forceTitle, isPresented: Binding(
            get: { model.forceTerminateCandidate != nil },
            set: { if !$0 { model.forceTerminateCandidate = nil } }
        )) {
            Button("강제 종료 실행") {
                if let proc = model.forceTerminateCandidate {
                    model.terminate(proc, force: true)
                }
                model.forceTerminateCandidate = nil
            }
            Button("취소") {
                model.forceTerminateCandidate = nil
            }
        }
        .alert(cleanupTitle, isPresented: Binding(
            get: { model.showCleanupConfirm },
            set: { model.showCleanupConfirm = $0 }
        )) {
            Button(model.selectedHasDestructive ? "확인하고 정리 실행" : "휴지통으로 이동") {
                model.showCleanupConfirm = false
                model.runSelectedCleanup()
            }
            Button("취소") {
                model.showCleanupConfirm = false
            }
        }
        .alert(autoCleanTitle, isPresented: Binding(
            get: { model.showAutoCleanConfirm },
            set: { model.showAutoCleanConfirm = $0 }
        )) {
            Button("휴지통으로 이동") {
                model.showAutoCleanConfirm = false
                model.executeApprovedAutoClean()
            }
            Button("취소") {
                model.showAutoCleanConfirm = false
            }
        }
    }

    // MARK: - Dialog titles (맥 confirmationDialog의 제목 + 메시지)

    private var terminateTitle: String {
        guard let proc = model.terminateCandidate else { return "프로세스를 종료할까요?" }
        return "프로세스를 종료할까요?\n\(proc.displayName) (PID \(proc.pid))\n저장되지 않은 작업은 먼저 저장하세요."
    }

    private var forceTitle: String {
        guard let proc = model.forceTerminateCandidate else { return "정말 강제 종료할까요?" }
        return "정말 강제 종료할까요?\n\(proc.displayName) (PID \(proc.pid))를 즉시 종료합니다. 저장하지 않은 내용은 사라질 수 있습니다."
    }

    private var cleanupTitle: String {
        let head = model.selectedHasDestructive
            ? "복구 불가 항목이 포함되어 있습니다. 계속할까요?"
            : "선택한 항목을 휴지통으로 이동할까요?"
        let count = model.selectedCleanupItems.count
        let total = Formatters.bytes(model.selectedCleanupBytes)
        return "\(head)\n선택된 \(count)개 항목 (약 \(total)).\n휴지통 이동 항목은 휴지통에서 복구할 수 있으며, 휴지통 비우기 및 Docker prune은 즉시 삭제됩니다."
    }

    private var autoCleanTitle: String {
        let head = model.autoCleanP1Only
            ? "우선순위 P1 항목만 휴지통으로 이동할까요?"
            : "제안된 안전 캐시를 모두 휴지통으로 이동할까요?"
        let targets = model.autoProposalPendingTargets
        let total = Formatters.bytes(targets.reduce(0) { $0 &+ $1.sizeBytes })
        return "\(head)\n승인 대상 \(targets.count)개 (약 \(total)).\n작업 중인 앱·기본 시스템·AI 모델은 제외되었으며 휴지통에서 복구할 수 있습니다."
    }

    // MARK: - Overview Tab

    private var overviewTab: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack(alignment: .center) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("시스템 현황")
                            .font(.title2.weight(.semibold))
                        Text("\(model.hardware.chipSummary) · \(model.hardware.osVersion)")
                            .font(.caption)
                            .foregroundColor(Palette.secondary)
                    }
                    Spacer()
                    HStack(spacing: 5) {
                        Circle()
                            .fill(model.selfCPUPercent < 1.0 ? Color.green : Color.orange)
                            .frame(width: 6, height: 6)
                        Text(String(format: "MacCare %.2f%%", model.selfCPUPercent))
                            .font(.caption2.weight(.medium))
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Palette.secondary.opacity(0.1))
                    .cornerRadius(10)
                    .help("MacCare 자체의 전체 시스템 CPU 대비 실측 점유율 (목표: 1% 미만)")

                    Button("⟳ 새로고침") {
                        model.refreshNow(includeProcesses: true)
                    }
                }

                if !model.autoCandidates.isEmpty {
                    autoProposalCard
                }

                HStack(alignment: .top, spacing: 14) {
                    PanelBox {
                        HStack {
                            SymbolLabel(title: "CPU 사용량", symbol: "🧠", font: .headline)
                            Spacer()
                            Text(Formatters.percent(model.snapshot.cpu.totalPercent))
                                .font(.title2.weight(.semibold))
                                .foregroundColor(usageColor(for: model.snapshot.cpu.totalPercent))
                        }
                        SparklineView(values: model.cpuHistory, tint: usageColor(for: model.snapshot.cpu.totalPercent))
                            .frame(height: 82)
                        HStack {
                            StatMini(title: "사용자", value: Formatters.percent(model.snapshot.cpu.userPercent))
                            Spacer()
                            StatMini(title: "시스템", value: Formatters.percent(model.snapshot.cpu.systemPercent))
                            Spacer()
                            StatMini(title: "유휴", value: Formatters.percent(model.snapshot.cpu.idlePercent))
                        }
                        if model.snapshot.cpu.loadAverage.count == 3 {
                            Text(String(
                                format: "평균 CPU: %.0f%% / %.0f%% / %.0f%% (1분 / 5분 / 15분)",
                                model.snapshot.cpu.loadAverage[0],
                                model.snapshot.cpu.loadAverage[1],
                                model.snapshot.cpu.loadAverage[2]
                            ))
                            .font(.caption2)
                            .foregroundColor(Palette.secondary)
                        }
                    }

                    PanelBox {
                        HStack {
                            SymbolLabel(title: "메모리 (RAM)", symbol: "🧩", font: .headline)
                            Spacer()
                            Badge(text: model.snapshot.memory.pressure.label, tint: pressureColor(for: model.snapshot.memory.pressure.label), size: 11)
                        }
                        HStack(alignment: .bottom, spacing: 6) {
                            Text(Formatters.memoryGB(model.snapshot.memory.usedBytes))
                                .font(.title2.weight(.semibold))
                            Text("/ \(Formatters.memoryGB(model.snapshot.memory.totalBytes))")
                                .font(.callout)
                                .foregroundColor(Palette.secondary)
                        }
                        SparklineView(values: model.ramHistory, tint: usageColor(for: model.snapshot.memory.usedPercent))
                            .frame(height: 54)
                        HStack {
                            StatMini(title: "앱", value: Formatters.memoryGB(model.snapshot.memory.appBytes))
                            Spacer()
                            StatMini(title: "커널 고정", value: Formatters.memoryGB(model.snapshot.memory.wiredBytes))
                            Spacer()
                            StatMini(title: "압축", value: Formatters.memoryGB(model.snapshot.memory.compressedBytes))
                            Spacer()
                            StatMini(title: "페이지 파일", value: Formatters.memoryGB(model.snapshot.memory.swapUsedBytes))
                        }
                    }
                }

                PanelBox {
                    HStack {
                        SymbolLabel(title: "저장 공간 (\(model.snapshot.disk.mountPath))", symbol: "💽", font: .headline)
                        Spacer()
                        Text("여유 \(Formatters.bytes(model.snapshot.disk.availableBytes))")
                            .font(.callout.weight(.semibold))
                            .foregroundColor(model.snapshot.disk.usedPercent >= 85 ? Color.red : Palette.primary)
                    }
                    MetricBar(ratio: model.snapshot.disk.usedPercent / 100.0, tint: usageColor(for: model.snapshot.disk.usedPercent))
                    HStack {
                        Text("사용 \(Formatters.bytes(model.snapshot.disk.usedBytes)) / 전체 \(Formatters.bytes(model.snapshot.disk.totalBytes)) (\(Formatters.compactPercent(model.snapshot.disk.usedPercent)))")
                            .font(.caption)
                            .foregroundColor(Palette.secondary)
                        Spacer()
                        Button("디스크 스캔하기") {
                            model.activeTab = .cleanup
                            model.startCleanupScan()
                        }
                    }
                }

                diagnosisCard
            }
            .padding(20)
        }
    }

    private var autoProposalCard: some View {
        PanelBox(stroke: Palette.accent.opacity(0.45)) {
            HStack {
                SymbolLabel(title: "자동 감지 정리 제안 (우선순위 순)", symbol: "✨", font: .subheadline.weight(.semibold))
                Spacer()
                Text("\(model.autoCandidates.count)개 · \(Formatters.bytes(model.autoProposalTotalBytes))")
                    .font(.caption.weight(.semibold))
            }
            Text("작업 중이지 않고 \(model.settings.autoMonitorGraceHours)시간 이상 수정 없는 안전 캐시만 추렸습니다. 승인 전에는 삭제하지 않습니다.")
                .font(.caption2)
                .foregroundColor(Palette.secondary)
            VStack(spacing: 6) {
                ForEach(Array(model.autoCandidates.prefix(6))) { candidate in
                    HStack(spacing: 8) {
                        Badge(text: candidate.priority.badge, tint: priorityColor(candidate.priority), size: 10)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(candidate.item.name)
                                .font(.caption.weight(.medium))
                            Text(candidate.reason)
                                .font(.system(size: 10))
                                .foregroundColor(Palette.secondary)
                        }
                        Spacer()
                        Text(Formatters.bytes(candidate.item.sizeBytes))
                            .font(.caption.weight(.semibold))
                    }
                }
            }
            HStack(spacing: 8) {
                if !model.autoP1Candidates.isEmpty {
                    Button("P1만 휴지통 이동 (\(model.autoP1Candidates.count)개)") {
                        model.requestAutoCleanConfirm(p1Only: true)
                    }
                }
                Button("전체 휴지통 이동") {
                    model.requestAutoCleanConfirm(p1Only: false)
                }
                Button("6시간 보류") {
                    model.snoozeAutoProposal(hours: 6)
                }
                .buttonStyle(.borderless)
                Spacer()
                Button("디스크 탭에서 검토") {
                    model.activeTab = .cleanup
                }
                .buttonStyle(.borderless)
            }
        }
    }

    @ViewBuilder
    private var diagnosisCard: some View {
        let highCPU = model.snapshot.cpu.totalPercent >= model.settings.alertCPUThreshold
        let highRAM = model.snapshot.memory.usedPercent >= model.settings.alertRAMThreshold
        let highSwap = model.snapshot.memory.swapUsedBytes >= 2_000_000_000
        if highCPU || highRAM || highSwap {
            PanelBox(stroke: Color.orange.opacity(0.45)) {
                Text("⚠ 지금 PC가 버벅일 수 있는 신호")
                    .font(.subheadline.weight(.semibold))
                    .foregroundColor(.orange)
                VStack(alignment: .leading, spacing: 4) {
                    if highCPU {
                        Text("• CPU 사용률이 \(Formatters.compactPercent(model.snapshot.cpu.totalPercent))로 높습니다. 프로세스 탭에서 상위 작업을 확인하세요.")
                    }
                    if highRAM {
                        Text("• RAM 사용률이 \(Formatters.compactPercent(model.snapshot.memory.usedPercent))로 높습니다. 안 쓰는 브라우저 탭·로컬 AI 서버 종료를 권장합니다.")
                    }
                    if highSwap {
                        Text("• 페이지 파일을 \(Formatters.memoryGB(model.snapshot.memory.swapUsedBytes))쯤 쓰고 있습니다. RAM이 부족해 SSD에 기록 중일 수 있습니다.")
                    }
                }
                .font(.caption)
            }
        }
    }

    // MARK: - Processes Tab

    private var processesTab: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                Text("프로세스")
                    .font(.title3.weight(.semibold))
                Spacer()
                TextField("이름·PID·경로 검색", text: Binding(
                    get: { model.processQuery },
                    set: { model.processQuery = $0 }
                ))
                .frame(width: 210)
                HStack(spacing: 2) {
                    ForEach(ProcessSortMode.allCases) { mode in
                        TagChip(label: mode.rawValue, selected: model.processSort == mode) {
                            model.processSort = mode
                        }
                    }
                }
                Button("⟳") {
                    model.refreshNow(includeProcesses: true)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)

            HStack(spacing: 6) {
                TagChip(label: "전체", selected: model.processFilterTag == nil) {
                    model.processFilterTag = nil
                }
                ForEach([ProcessTag.ai, .dev, .browser, .system], id: \.rawValue) { tag in
                    TagChip(label: tag.rawValue, selected: model.processFilterTag == tag) {
                        model.processFilterTag = (model.processFilterTag == tag) ? nil : tag
                    }
                }
                Spacer()
                Text("\(model.filteredProcesses.count)개 표시")
                    .font(.caption2)
                    .foregroundColor(Palette.secondary)
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 8)

            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(model.filteredProcesses) { proc in
                        processRow(proc)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
            }
        }
    }

    private func processRow(_ proc: ProcessItem) -> some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(proc.displayName)
                        .font(.system(size: 13, weight: .medium))
                        .lineLimit(1)
                    if let tag = proc.tag {
                        Badge(text: tag.rawValue, tint: Palette.secondary)
                    }
                    if proc.isProtected {
                        Text("🔒")
                            .font(.caption2)
                    }
                }
                Text("PID \(proc.pid) · \(proc.command)")
                    .font(.caption2)
                    .foregroundColor(Palette.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 10)
            VStack(alignment: .trailing, spacing: 1) {
                Text(Formatters.percent(proc.cpuPercent))
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(proc.cpuPercent >= 50 ? Color.orange : Palette.primary)
                Text("CPU")
                    .font(.system(size: 9))
                    .foregroundColor(Palette.secondary)
            }
            .frame(width: 58, alignment: .trailing)

            VStack(alignment: .trailing, spacing: 1) {
                Text(Formatters.bytes(proc.memoryBytes))
                    .font(.system(size: 12, weight: .medium))
                Text("RAM")
                    .font(.system(size: 9))
                    .foregroundColor(Palette.secondary)
            }
            .frame(width: 70, alignment: .trailing)

            Button("종료") {
                model.terminateCandidate = proc
            }
            .disabled(proc.isProtected)
            .help(proc.isProtected ? "Windows 보호 프로세스 및 MacCare 자신은 종료할 수 없습니다." : "정상 종료(창 닫기) 요청")
        }
        .padding(.vertical, 2)
    }

    // MARK: - Cleanup Tab

    private var cleanupTab: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("디스크 최적화")
                        .font(.title3.weight(.semibold))
                    if let date = model.lastScanDate {
                        Text("마지막 스캔: \(Formatters.daysAgo(date)) · 모든 삭제는 휴지통 이동 기본")
                            .font(.caption2)
                            .foregroundColor(Palette.secondary)
                    } else {
                        Text("스캔은 읽기 전용(Dry-Run)입니다. 선택 후 실행해야 이동됩니다.")
                            .font(.caption2)
                            .foregroundColor(Palette.secondary)
                    }
                }
                Spacer()
                if model.isScanning {
                    ProgressView()
                    Button("중단") {
                        model.cancelScan()
                    }
                } else {
                    Button(model.lastScanDate == nil ? "디스크 스캔" : "다시 스캔") {
                        model.startCleanupScan()
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)

            if model.isScanning && !model.scanPhase.isEmpty {
                HStack {
                    Text(model.scanPhase)
                        .font(.caption)
                        .foregroundColor(Palette.secondary)
                    Spacer()
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 8)
            }

            Divider()

            if model.cleanupItems.isEmpty {
                VStack(spacing: 12) {
                    Text("💽")
                        .font(.system(size: 34))
                    Text(model.isScanning ? "디스크를 분석하고 있습니다…" : (model.lastScanDate == nil ? "먼저 [디스크 스캔]을 눌러 정리 후보를 확인하세요." : "정리할 큰 캐시나 오래된 항목을 찾지 못했습니다."))
                        .font(.callout)
                        .foregroundColor(Palette.secondary)
                    if model.lastScanDate == nil && !model.isScanning {
                        Button("지금 스캔 시작") {
                            model.startCleanupScan()
                        }
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        ForEach(CleanupCategory.allCases) { category in
                            let rows = model.items(in: category)
                            if !rows.isEmpty {
                                cleanupCategorySection(category, rows: rows)
                            }
                        }

                        if !model.cleanupResults.isEmpty {
                            PanelBox {
                                Text("최근 실행 결과")
                                    .font(.subheadline.weight(.semibold))
                                ForEach(Array(model.cleanupResults.enumerated()), id: \.offset) { pair in
                                    let result = pair.element
                                    HStack(spacing: 8) {
                                        Text(result.succeeded ? "✔" : "⚠")
                                            .foregroundColor(result.succeeded ? Color.green : Color.red)
                                        Text(result.item.name)
                                            .font(.caption.weight(.medium))
                                        Spacer()
                                        Text(result.message)
                                            .font(.caption2)
                                            .foregroundColor(Palette.secondary)
                                    }
                                }
                            }
                        }
                    }
                    .padding(16)
                }

                Divider()
                HStack(spacing: 10) {
                    Button("안전 항목만 선택") {
                        model.selectSafeRecommended()
                    }
                    Button("선택 해제") {
                        model.clearSelection()
                    }
                    Spacer()
                    Text("선택: \(model.selectedCleanupItems.count)개 · \(Formatters.bytes(model.selectedCleanupBytes))")
                        .font(.caption.weight(.medium))
                    Button(model.selectedHasDestructive ? "선택 항목 정리 실행" : "휴지통으로 이동") {
                        model.showCleanupConfirm = true
                    }
                    .disabled(model.selectedCleanupItems.isEmpty || model.isCleaning)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
            }
        }
    }

    private func cleanupCategorySection(_ category: CleanupCategory, rows: [CleanupItem]) -> some View {
        let catBytes = rows.reduce(UInt64(0)) { $0 &+ $1.sizeBytes }
        return PanelBox {
            HStack {
                SymbolLabel(title: category.title, symbol: categorySymbol(category), font: .subheadline.weight(.semibold))
                Spacer()
                Text("\(rows.count)개 · \(Formatters.bytes(catBytes))")
                    .font(.caption)
                    .foregroundColor(Palette.secondary)
            }
            Text(categorySubtitle(category))
                .font(.caption2)
                .foregroundColor(Palette.secondary)

            Divider()

            VStack(alignment: .leading, spacing: 8) {
                ForEach(rows) { item in
                    cleanupRow(item)
                }
            }
        }
    }

    private func cleanupRow(_ item: CleanupItem) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Toggle("", isOn: Binding(
                get: { model.selectedCleanupIDs.contains(item.id) },
                set: { _ in model.toggleSelection(for: item.id) }
            ))
            .toggleStyle(.checkbox)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(item.name)
                        .font(.caption.weight(.medium))
                    let pInfo = model.priorityInfo(for: item)
                    Badge(text: pInfo.priority.badge, tint: priorityColor(pInfo.priority))
                    Badge(text: item.risk.label, tint: riskColor(item.risk))
                }
                Text(item.note)
                    .font(.caption2)
                    .foregroundColor(Palette.secondary)
                HStack(spacing: 8) {
                    Text(WinPath.shortPath(item.path, homeDirectory: model.homeDirectory))
                        .lineLimit(1)
                    if let mod = item.lastModified {
                        Text("· 수정 \(Formatters.daysAgo(mod))")
                    }
                }
                .font(.system(size: 10))
                .foregroundColor(Palette.tertiary)
            }
            Spacer(minLength: 8)
            Text(Formatters.bytes(item.sizeBytes))
                .font(.caption.weight(.semibold))
                .frame(width: 68, alignment: .trailing)

            if item.action == .trashPath {
                Button("📁") {
                    model.revealInExplorer(item.path)
                }
                .buttonStyle(.borderless)
                .help("탐색기에서 열기")
            }
        }
    }

    private func categorySymbol(_ category: CleanupCategory) -> String {
        switch category {
        case .appLeftovers: return "🧹"
        case .systemCaches: return "🗂"
        case .developerCaches: return "🛠"
        case .staleNodeModules: return "📦"
        case .localAIModels: return "🤖"
        case .downloadsAndTrash: return "🗑"
        case .docker: return "🐳"
        }
    }

    /// 맥 설명 중 macOS에만 있는 이름을 Windows에 맞게 바꾼다.
    private func categorySubtitle(_ category: CleanupCategory) -> String {
        switch category {
        case .appLeftovers: return "삭제된 앱이 AppData에 남긴 폴더 (수동 확인 후 선택)"
        case .systemCaches: return "임시 파일·충돌 덤프·셰이더·브라우저 캐시 (재실행 시 재생성)"
        case .developerCaches: return "npm · pnpm · Yarn · pip · uv · NuGet · Gradle · Cargo · Go"
        case .downloadsAndTrash: return "설치 파일(.exe/.msi/.iso) · 대용량 · 오래된 다운로드 및 휴지통"
        default: return category.subtitle
        }
    }

    // MARK: - Settings Tab

    private var settingsTab: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                PanelBox {
                    Text("알림 영역 및 모니터링")
                        .font(.subheadline.weight(.semibold))
                    HStack {
                        Text("트레이 아이콘 표시")
                        Spacer()
                        Picker(
                            of: MenuBarDisplayStyle.allCases.map { Choice(value: $0, label: $0.rawValue) },
                            selection: Binding<Choice<MenuBarDisplayStyle>?>(
                                get: { Choice(value: model.settings.menuBarStyle, label: model.settings.menuBarStyle.rawValue) },
                                set: { if let picked = $0 { model.settings.menuBarStyle = picked.value } }
                            )
                        )
                    }
                    HStack {
                        Text("갱신 주기")
                        Spacer()
                        Picker(
                            of: refreshChoices,
                            selection: Binding<Choice<Double>?>(
                                get: { refreshChoices.first { $0.value == model.settings.refreshIntervalSeconds } },
                                set: { if let picked = $0 { model.settings.refreshIntervalSeconds = picked.value } }
                            )
                        )
                    }
                    Toggle("Windows 로그인 시 자동 실행", isOn: Binding(
                        get: { model.launchAtLoginEnabled },
                        set: { model.setLaunchAtLogin($0) }
                    ))
                    .disabled(!model.launchAtLoginAvailable)
                    if !model.launchAtLoginNote.isEmpty {
                        Text(model.launchAtLoginNote)
                            .font(.caption2)
                            .foregroundColor(Palette.secondary)
                    }
                }

                PanelBox {
                    Text("저부하 자동 감지 (승인 후 휴지통 이동)")
                        .font(.subheadline.weight(.semibold))
                    Toggle("자동 감지 켜기 (리소스 1% 미만 목표)", isOn: Binding(
                        get: { model.settings.autoMonitorEnabled },
                        set: { model.settings.autoMonitorEnabled = $0 }
                    ))
                    HStack {
                        Text("감지 주기")
                        Spacer()
                        Picker(
                            of: intervalChoices,
                            selection: Binding<Choice<Int>?>(
                                get: { intervalChoices.first { $0.value == model.settings.autoMonitorIntervalMinutes } },
                                set: { if let picked = $0 { model.settings.autoMonitorIntervalMinutes = picked.value } }
                            )
                        )
                        .disabled(!model.settings.autoMonitorEnabled)
                    }
                    HStack {
                        Text("작업 유예 시간 (최근 수정 보호)")
                        Spacer()
                        Picker(
                            of: graceChoices,
                            selection: Binding<Choice<Int>?>(
                                get: { graceChoices.first { $0.value == model.settings.autoMonitorGraceHours } },
                                set: { if let picked = $0 { model.settings.autoMonitorGraceHours = picked.value } }
                            )
                        )
                        .disabled(!model.settings.autoMonitorEnabled)
                    }
                    StepperRow(
                        label: "CPU 보호 임계치: \(Int(model.settings.autoMonitorMaxCPUPercent))% 이상 시 건너뜀",
                        onDecrement: { model.settings.autoMonitorMaxCPUPercent = max(20, model.settings.autoMonitorMaxCPUPercent - 5) },
                        onIncrement: { model.settings.autoMonitorMaxCPUPercent = min(85, model.settings.autoMonitorMaxCPUPercent + 5) }
                    )
                    .disabled(!model.settings.autoMonitorEnabled)
                    Toggle("우선순위 정리 알림 보내기", isOn: Binding(
                        get: { model.settings.autoMonitorNotifications },
                        set: { model.settings.autoMonitorNotifications = $0 }
                    ))
                    .disabled(!model.settings.autoMonitorEnabled)
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(model.autoMonitorStatus)
                                .font(.caption2)
                                .foregroundColor(Palette.secondary)
                            Text(String(format: "MacCare 현재 자가 CPU 점유: %.2f%%", model.selfCPUPercent))
                                .font(.caption2)
                                .foregroundColor(Palette.secondary)
                        }
                        Spacer()
                        Button(model.isAutoChecking ? "감지 중…" : "지금 감지 테스트") {
                            model.runAutoMonitorCheck(manual: true)
                        }
                        .disabled(model.isAutoChecking)
                    }
                    Text("작업 중인 앱·기본 시스템·앱 잔여물·AI 모델은 자동 제안에서 제외되며, 항상 우선순위(P1/P2/P3)로 먼저 물어본 뒤 휴지통으로만 이동합니다.")
                        .font(.caption2)
                        .foregroundColor(Palette.secondary)
                }

                PanelBox {
                    Text("디스크 스캔 기준")
                        .font(.subheadline.weight(.semibold))
                    StepperRow(
                        label: "오래된 항목 기준: \(model.settings.staleDaysThreshold)일",
                        onDecrement: { model.settings.staleDaysThreshold = max(7, model.settings.staleDaysThreshold - 7) },
                        onIncrement: { model.settings.staleDaysThreshold = min(180, model.settings.staleDaysThreshold + 7) }
                    )
                    StepperRow(
                        label: "대용량 다운로드 기준: \(model.settings.largeDownloadMBThreshold) MB",
                        onDecrement: { model.settings.largeDownloadMBThreshold = max(50, model.settings.largeDownloadMBThreshold - 50) },
                        onIncrement: { model.settings.largeDownloadMBThreshold = min(2_000, model.settings.largeDownloadMBThreshold + 50) }
                    )
                }

                PanelBox {
                    Text("오래된 node_modules 탐색 폴더")
                        .font(.subheadline.weight(.semibold))
                    ForEach(model.settings.devScanRoots, id: \.self) { root in
                        HStack {
                            Text(WinPath.shortPath(root, homeDirectory: model.homeDirectory))
                                .font(.caption)
                                .lineLimit(1)
                            Spacer()
                            Button("제거") {
                                model.removeScanRoot(path: root)
                            }
                            .buttonStyle(.borderless)
                            .foregroundColor(.red)
                        }
                    }
                    HStack {
                        TextField("폴더 경로 (예: C:\\Users\\이름\\Projects)", text: Binding(
                            get: { model.newScanRootText },
                            set: { model.newScanRootText = $0 }
                        ))
                        Button("추가") {
                            model.addScanRoot(path: model.newScanRootText)
                            model.newScanRootText = ""
                        }
                        Button("폴더 선택…") {
                            Task {
                                if let url = await chooseFile(
                                    title: "폴더 추가",
                                    message: "오래된 node_modules를 탐색할 상위 폴더를 선택하세요.",
                                    defaultButtonLabel: "폴더 추가",
                                    allowSelectingFiles: false,
                                    allowSelectingDirectories: true
                                ) {
                                    model.addScanRoot(path: url.path)
                                }
                            }
                        }
                    }
                }

                PanelBox {
                    HStack {
                        Button("기본 설정으로 복원") {
                            model.resetDefaults()
                        }
                        Spacer()
                        Button("MacCare 종료") {
                            model.quitApp()
                        }
                        .foregroundColor(.red)
                    }
                }
            }
            .padding(16)
        }
    }

    private var refreshChoices: [Choice<Double>] {
        [
            Choice(value: 1.0, label: "1초 (빠름)"),
            Choice(value: 2.0, label: "2초 (권장)"),
            Choice(value: 5.0, label: "5초 (저전력)")
        ]
    }

    private var intervalChoices: [Choice<Int>] {
        [
            Choice(value: 10, label: "10분"),
            Choice(value: 15, label: "15분 (권장)"),
            Choice(value: 30, label: "30분"),
            Choice(value: 60, label: "60분")
        ]
    }

    private var graceChoices: [Choice<Int>] {
        [
            Choice(value: 6, label: "6시간"),
            Choice(value: 24, label: "24시간 (권장)"),
            Choice(value: 72, label: "72시간")
        ]
    }
}

/// 맥 tagChip / 세그먼트 컨트롤 대용.
struct TagChip: View {
    let label: String
    let selected: Bool
    let action: @MainActor @Sendable () -> Void

    var body: some View {
        Button(selected ? "● \(label)" : label, action: action)
            .buttonStyle(.borderless)
            .foregroundColor(selected ? Palette.accent : Palette.primary)
    }
}

/// 맥 Stepper 대용: 라벨 + [−] [+]
struct StepperRow: View {
    let label: String
    let onDecrement: @MainActor @Sendable () -> Void
    let onIncrement: @MainActor @Sendable () -> Void

    var body: some View {
        HStack {
            Text(label)
            Spacer()
            Button("−", action: onDecrement)
            Button("+", action: onIncrement)
        }
    }
}
#endif
