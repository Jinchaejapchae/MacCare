import SwiftUI
import AppKit
import MacCareCore

struct DashboardView: View {
    @ObservedObject var model: AppModel

    var body: some View {
        NavigationSplitView {
            List(
                DashboardTab.allCases,
                selection: Binding<DashboardTab?>(
                    get: { model.activeTab },
                    set: { if let selected = $0 { model.activeTab = selected } }
                )
            ) { tab in
                Label(tab.rawValue, systemImage: tab.symbolName)
                    .tag(tab)
            }
            .listStyle(.sidebar)
            .navigationSplitViewColumnWidth(min: 158, ideal: 174, max: 210)
            .safeAreaInset(edge: .bottom) {
                VStack(alignment: .leading, spacing: 4) {
                    Divider()
                    Text(model.hardware.modelIdentifier)
                        .font(.caption2.weight(.medium))
                    Text("\(model.hardware.logicalCores)코어 · \(Formatters.memoryGB(model.hardware.totalMemoryBytes))")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 12)
                .padding(.bottom, 10)
            }
        } detail: {
            VStack(spacing: 0) {
                if let banner = model.statusBanner {
                    HStack(spacing: 8) {
                        Image(systemName: "info.circle")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Text(banner)
                            .font(.caption)
                            .lineLimit(2)
                        Spacer()
                        Button {
                            model.statusBanner = nil
                        } label: {
                            Image(systemName: "xmark")
                                .font(.caption2)
                        }
                        .buttonStyle(.borderless)
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                    .background(Color.secondary.opacity(0.08))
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
        .confirmationDialog(
            "프로세스를 종료할까요?",
            isPresented: Binding(
                get: { model.terminateCandidate != nil },
                set: { if !$0 { model.terminateCandidate = nil } }
            ),
            titleVisibility: .visible
        ) {
            if let proc = model.terminateCandidate {
                Button("정상 종료 (SIGTERM)", role: .destructive) {
                    model.terminate(proc, force: false)
                    model.terminateCandidate = nil
                }
                Button("강제 종료 (SIGKILL)...") {
                    model.forceTerminateCandidate = proc
                    model.terminateCandidate = nil
                }
                Button("취소", role: .cancel) {
                    model.terminateCandidate = nil
                }
            }
        } message: {
            if let proc = model.terminateCandidate {
                Text("\(proc.displayName) (PID \(proc.pid))\n저장되지 않은 작업은 먼저 저장하세요.")
            }
        }
        .confirmationDialog(
            "정말 강제 종료(SIGKILL)할까요?",
            isPresented: Binding(
                get: { model.forceTerminateCandidate != nil },
                set: { if !$0 { model.forceTerminateCandidate = nil } }
            ),
            titleVisibility: .visible
        ) {
            if let proc = model.forceTerminateCandidate {
                Button("강제 종료 실행", role: .destructive) {
                    model.terminate(proc, force: true)
                    model.forceTerminateCandidate = nil
                }
                Button("취소", role: .cancel) {
                    model.forceTerminateCandidate = nil
                }
            }
        } message: {
            if let proc = model.forceTerminateCandidate {
                Text("\(proc.displayName) (PID \(proc.pid))를 즉시 종료합니다. 복구되지 않을 수 있습니다.")
            }
        }
        .confirmationDialog(
            model.selectedHasDestructive
                ? "복구 불가 항목이 포함되어 있습니다. 계속할까요?"
                : "선택한 항목을 휴지통으로 이동할까요?",
            isPresented: $model.showCleanupConfirm,
            titleVisibility: .visible
        ) {
            Button(
                model.selectedHasDestructive ? "확인하고 정리 실행" : "휴지통으로 이동",
                role: .destructive
            ) {
                model.runSelectedCleanup()
            }
            Button("취소", role: .cancel) {}
        } message: {
            let count = model.selectedCleanupItems.count
            let total = Formatters.bytes(model.selectedCleanupBytes)
            Text("선택된 \(count)개 항목 (약 \(total)).\n휴지통 이동 항목은 휴지통에서 복구할 수 있으며, 휴지통 비우기 및 Docker prune은 즉시 삭제됩니다.")
        }
        .confirmationDialog(
            model.autoCleanP1Only
                ? "우선순위 P1 항목만 휴지통으로 이동할까요?"
                : "제안된 안전 캐시를 모두 휴지통으로 이동할까요?",
            isPresented: $model.showAutoCleanConfirm,
            titleVisibility: .visible
        ) {
            Button("휴지통으로 이동", role: .destructive) {
                model.executeApprovedAutoClean()
            }
            Button("취소", role: .cancel) {}
        } message: {
            let targets = model.autoProposalPendingTargets
            let total = Formatters.bytes(targets.reduce(0) { $0 &+ $1.sizeBytes })
            Text("승인 대상 \(targets.count)개 (약 \(total)).\n작업 중인 앱·기본 시스템·AI 모델은 제외되었으며 휴지통에서 복구할 수 있습니다.")
        }
    }

    // MARK: - Overview Tab

    private var overviewTab: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack(alignment: .firstTextBaseline) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("시스템 현황")
                            .font(.title2.weight(.semibold))
                        Text("\(model.hardware.chipSummary) · \(model.hardware.osVersion)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    HStack(spacing: 5) {
                        Circle()
                            .fill(model.selfCPUPercent < 1.0 ? Color.green : Color.orange)
                            .frame(width: 6, height: 6)
                        Text(String(format: "MacCare %.2f%%", model.selfCPUPercent))
                            .font(.caption2.weight(.medium).monospacedDigit())
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Color.secondary.opacity(0.1))
                    .clipShape(Capsule())
                    .help("MacCare 자체의 전체 시스템 CPU 대비 실측 점유율 (목표: 1% 미만)")

                    Button {
                        model.refreshNow(includeProcesses: true)
                    } label: {
                        Label("새로고침", systemImage: "arrow.clockwise")
                    }
                    .controlSize(.small)
                }

                // Prioritized Auto-Monitor Proposal Card
                if !model.autoCandidates.isEmpty {
                    panelBox(stroke: Color.accentColor.opacity(0.45)) {
                        HStack {
                            Label("자동 감지 정리 제안 (우선순위 순)", systemImage: "sparkles")
                                .font(.subheadline.weight(.semibold))
                            Spacer()
                            Text("\(model.autoCandidates.count)개 · \(Formatters.bytes(model.autoProposalTotalBytes))")
                                .font(.caption.weight(.semibold).monospacedDigit())
                        }
                        Text("작업 중이지 않고 \(model.settings.autoMonitorGraceHours)시간 이상 수정 없는 안전 캐시만 추렸습니다. 승인 전에는 삭제하지 않습니다.")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        VStack(spacing: 6) {
                            ForEach(model.autoCandidates.prefix(6)) { candidate in
                                HStack(spacing: 8) {
                                    Text(candidate.priority.badge)
                                        .font(.system(size: 10, weight: .bold))
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background(priorityColor(candidate.priority).opacity(0.18))
                                        .foregroundStyle(priorityColor(candidate.priority))
                                        .clipShape(Capsule())
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(candidate.item.name)
                                            .font(.caption.weight(.medium))
                                        Text(candidate.reason)
                                            .font(.system(size: 10))
                                            .foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    Text(Formatters.bytes(candidate.item.sizeBytes))
                                        .font(.caption.weight(.semibold).monospacedDigit())
                                }
                            }
                        }
                        HStack(spacing: 8) {
                            if !model.autoP1Candidates.isEmpty {
                                Button("P1만 휴지통 이동 (\(model.autoP1Candidates.count)개)") {
                                    model.requestAutoCleanConfirm(p1Only: true)
                                }
                                .buttonStyle(.borderedProminent)
                                .controlSize(.small)
                            }
                            Button("전체 휴지통 이동") {
                                model.requestAutoCleanConfirm(p1Only: false)
                            }
                            .controlSize(.small)
                            Button("6시간 보류") {
                                model.snoozeAutoProposal(hours: 6)
                            }
                            .buttonStyle(.borderless)
                            .font(.caption)
                            Spacer()
                            Button("디스크 탭에서 검토") {
                                model.activeTab = .cleanup
                            }
                            .buttonStyle(.borderless)
                            .font(.caption)
                        }
                    }
                }

                // CPU & RAM panels
                HStack(alignment: .top, spacing: 14) {
                    panelBox {
                        HStack {
                            Label("CPU 사용량", systemImage: "cpu")
                                .font(.headline)
                            Spacer()
                            Text(Formatters.percent(model.snapshot.cpu.totalPercent))
                                .font(.title2.weight(.semibold).monospacedDigit())
                                .foregroundStyle(usageColor(for: model.snapshot.cpu.totalPercent))
                        }
                        SparklineView(
                            values: model.cpuHistory,
                            tint: usageColor(for: model.snapshot.cpu.totalPercent)
                        )
                        .frame(height: 82)
                        HStack {
                            statMini("사용자", Formatters.percent(model.snapshot.cpu.userPercent))
                            Spacer()
                            statMini("시스템", Formatters.percent(model.snapshot.cpu.systemPercent))
                            Spacer()
                            statMini("유휴", Formatters.percent(model.snapshot.cpu.idlePercent))
                        }
                        if model.snapshot.cpu.loadAverage.count == 3 {
                            Text(String(
                                format: "Load Average: %.2f / %.2f / %.2f (1m / 5m / 15m)",
                                model.snapshot.cpu.loadAverage[0],
                                model.snapshot.cpu.loadAverage[1],
                                model.snapshot.cpu.loadAverage[2]
                            ))
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                        }
                    }

                    panelBox {
                        HStack {
                            Label("메모리 (RAM)", systemImage: "memorychip")
                                .font(.headline)
                            Spacer()
                            Text(model.snapshot.memory.pressure.label)
                                .font(.caption.weight(.semibold))
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2)
                                .background(pressureColor(for: model.snapshot.memory.pressure.label).opacity(0.16))
                                .foregroundStyle(pressureColor(for: model.snapshot.memory.pressure.label))
                                .clipShape(Capsule())
                        }
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Text(Formatters.memoryGB(model.snapshot.memory.usedBytes))
                                .font(.title2.weight(.semibold).monospacedDigit())
                            Text("/ \(Formatters.memoryGB(model.snapshot.memory.totalBytes))")
                                .font(.callout.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                        SparklineView(
                            values: model.ramHistory,
                            tint: usageColor(for: model.snapshot.memory.usedPercent)
                        )
                        .frame(height: 54)
                        HStack {
                            statMini("앱", Formatters.memoryGB(model.snapshot.memory.appBytes))
                            Spacer()
                            statMini("와이어드", Formatters.memoryGB(model.snapshot.memory.wiredBytes))
                            Spacer()
                            statMini("압축", Formatters.memoryGB(model.snapshot.memory.compressedBytes))
                            Spacer()
                            statMini("스왑", Formatters.memoryGB(model.snapshot.memory.swapUsedBytes))
                        }
                    }
                }

                // Disk summary panel
                panelBox {
                    HStack {
                        Label("저장 공간 (/)", systemImage: "internaldrive")
                            .font(.headline)
                        Spacer()
                        Text("여유 \(Formatters.bytes(model.snapshot.disk.availableBytes))")
                            .font(.callout.weight(.semibold).monospacedDigit())
                            .foregroundStyle(model.snapshot.disk.usedPercent >= 85 ? .red : .primary)
                    }
                    MetricBar(
                        ratio: model.snapshot.disk.usedPercent / 100.0,
                        tint: usageColor(for: model.snapshot.disk.usedPercent)
                    )
                    HStack {
                        Text("사용 \(Formatters.bytes(model.snapshot.disk.usedBytes)) / 전체 \(Formatters.bytes(model.snapshot.disk.totalBytes)) (\(Formatters.compactPercent(model.snapshot.disk.usedPercent)))")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button("디스크 스캔하기") {
                            model.activeTab = .cleanup
                            model.startCleanupScan()
                        }
                        .controlSize(.small)
                    }
                    if model.snapshot.disk.purgeableBytes > 100_000_000 {
                        Text("APFS 제거 가능(자동 확보) 공간: \(Formatters.bytes(model.snapshot.disk.purgeableBytes))")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }

                // App-Quit Cache Approval Card (only when quitCacheMode == .askFirst)
                if !model.quitCacheSuggestions.isEmpty {
                    let totalQuitBytes = model.quitCacheSuggestions.reduce(UInt64(0)) { $0 &+ $1.item.sizeBytes }
                    panelBox(stroke: Color.blue.opacity(0.45)) {
                        HStack {
                            Label("앱 종료 캐시 승인 대기", systemImage: "trash")
                                .font(.subheadline.weight(.semibold))
                            Spacer()
                            Text("\(model.quitCacheSuggestions.count)개 · \(Formatters.bytes(totalQuitBytes))")
                                .font(.caption.weight(.semibold).monospacedDigit())
                        }
                        VStack(spacing: 6) {
                            ForEach(model.quitCacheSuggestions.prefix(6)) { candidate in
                                HStack(spacing: 8) {
                                    Text(candidate.priority.badge)
                                        .font(.system(size: 10, weight: .bold))
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background(priorityColor(candidate.priority).opacity(0.18))
                                        .foregroundStyle(priorityColor(candidate.priority))
                                        .clipShape(Capsule())
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(candidate.item.name)
                                            .font(.caption.weight(.medium))
                                        Text(candidate.reason)
                                            .font(.system(size: 10))
                                            .foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    Text(Formatters.bytes(candidate.item.sizeBytes))
                                        .font(.caption.weight(.semibold).monospacedDigit())
                                }
                            }
                        }
                        HStack(spacing: 8) {
                            Button("휴지통으로 이동") {
                                model.approveQuitCacheSuggestions()
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                            .disabled(model.isCleaning)
                            Button("무시") {
                                model.dismissQuitCacheSuggestions()
                            }
                            .buttonStyle(.borderless)
                            .font(.caption)
                            Spacer()
                        }
                    }
                }

                // Auto Memory/Process Optimizer & Quit-Cache Status Panel
                panelBox {
                    HStack {
                        Label("자동 최적화 현황", systemImage: "bolt")
                            .font(.headline)
                        Spacer()
                        Button(model.isOptimizingMemory ? "최적화 중…" : "지금 메모리·프로세스 최적화") {
                            model.optimizeMemoryAndProcesses(manual: true)
                        }
                        .controlSize(.small)
                        .disabled(model.isOptimizingMemory)
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 6) {
                            Text("메모리·프로세스:")
                                .font(.caption.weight(.medium))
                            Text(model.memoryOptimizerStatus)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        HStack(spacing: 6) {
                            Text("앱 종료 캐시:")
                                .font(.caption.weight(.medium))
                            Text(model.quitCacheStatus)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }

                    if !model.processSuggestions.isEmpty {
                        Divider()
                        Text("직접 확인 후 종료 권장 (유휴 고메모리 앱)")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                        VStack(spacing: 6) {
                            ForEach(model.processSuggestions.prefix(5)) { candidate in
                                HStack(spacing: 8) {
                                    Text(candidate.priority.badge)
                                        .font(.system(size: 9, weight: .bold))
                                        .padding(.horizontal, 5)
                                        .padding(.vertical, 1)
                                        .background(priorityColor(candidate.priority).opacity(0.18))
                                        .foregroundStyle(priorityColor(candidate.priority))
                                        .clipShape(Capsule())
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text("\(candidate.process.displayName) (PID \(candidate.process.pid))")
                                            .font(.caption.weight(.medium))
                                        Text(candidate.reason)
                                            .font(.system(size: 10))
                                            .foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    Button("종료") {
                                        model.terminateCandidate = candidate.process
                                    }
                                    .controlSize(.small)
                                    Button {
                                        model.dismissProcessSuggestion(candidate)
                                    } label: {
                                        Image(systemName: "xmark")
                                            .font(.caption2)
                                    }
                                    .buttonStyle(.borderless)
                                }
                            }
                        }
                    }

                    if !model.activityLog.isEmpty {
                        Divider()
                        HStack {
                            Text("최근 자동 최적화 기록")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                            Spacer()
                            Button("기록 지우기") {
                                model.clearActivityLog()
                            }
                            .buttonStyle(.borderless)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        }
                        VStack(spacing: 5) {
                            ForEach(model.activityLog.prefix(5)) { entry in
                                HStack(spacing: 8) {
                                    Text(entry.kind.label)
                                        .font(.system(size: 9, weight: .semibold))
                                        .padding(.horizontal, 5)
                                        .padding(.vertical, 1)
                                        .background(Color.secondary.opacity(0.14))
                                        .clipShape(RoundedRectangle(cornerRadius: 3))
                                    Text(entry.title)
                                        .font(.caption)
                                        .lineLimit(1)
                                    Spacer()
                                    if entry.reclaimedBytes > 0 {
                                        Text(Formatters.bytes(entry.reclaimedBytes))
                                            .font(.caption2.weight(.medium).monospacedDigit())
                                            .foregroundStyle(.green)
                                    }
                                    Text(Formatters.daysAgo(entry.timestamp))
                                        .font(.caption2)
                                        .foregroundStyle(.tertiary)
                                }
                            }
                        }
                    }
                }

                // Quick diagnosis hints
                let highCPU = model.snapshot.cpu.totalPercent >= model.settings.alertCPUThreshold
                let highRAM = model.snapshot.memory.usedPercent >= model.settings.alertRAMThreshold
                let highSwap = model.snapshot.memory.swapUsedBytes >= 2_000_000_000
                if highCPU || highRAM || highSwap {
                    panelBox(stroke: .orange.opacity(0.45)) {
                        Label("현재 맥북이 버벅일 수 있는 신호", systemImage: "exclamationmark.triangle")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.orange)
                        VStack(alignment: .leading, spacing: 4) {
                            if highCPU {
                                Text("• CPU 사용률이 \(Formatters.compactPercent(model.snapshot.cpu.totalPercent))로 높습니다. 프로세스 탭에서 상위 작업을 확인하세요.")
                            }
                            if highRAM {
                                Text("• RAM 사용률이 \(Formatters.compactPercent(model.snapshot.memory.usedPercent))로 높습니다. 안 쓰는 브라우저 탭·로컬 AI 서버 종료를 권장합니다.")
                            }
                            if highSwap {
                                Text("• 스왑 메모리가 \(Formatters.memoryGB(model.snapshot.memory.swapUsedBytes)) 사용 중입니다. RAM 부족으로 SSD에 기록 중일 수 있습니다.")
                            }
                        }
                        .font(.caption)
                    }
                }
            }
            .padding(20)
        }
    }

    // MARK: - Processes Tab

    private var processesTab: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Text("프로세스")
                    .font(.title3.weight(.semibold))
                Spacer()
                Button(model.isOptimizingMemory ? "최적화 중…" : "유휴 최적화") {
                    model.optimizeMemoryAndProcesses(manual: true)
                }
                .controlSize(.small)
                .disabled(model.isOptimizingMemory)
                TextField("이름·PID·명령 검색", text: $model.processQuery)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 190)
                Picker("정렬", selection: $model.processSort) {
                    ForEach(ProcessSortMode.allCases) { mode in
                        Text(mode.rawValue).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                .frame(width: 150)
                Button {
                    model.refreshNow(includeProcesses: true)
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .controlSize(.small)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)

            if !model.processSuggestions.isEmpty {
                HStack(spacing: 8) {
                    Image(systemName: "bolt")
                        .font(.caption)
                        .foregroundStyle(.orange)
                    Text("장시간 유휴 고메모리 프로세스 \(model.processSuggestions.count)개 발견 — 현황 탭 또는 아래 목록에서 확인 후 종료할 수 있습니다.")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    Spacer()
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 6)
            }

            HStack(spacing: 6) {
                tagChip(label: "전체", selected: model.processFilterTag == nil) {
                    model.processFilterTag = nil
                }
                ForEach([ProcessTag.ai, .dev, .browser, .system], id: \.rawValue) { tag in
                    tagChip(label: tag.rawValue, selected: model.processFilterTag == tag) {
                        model.processFilterTag = (model.processFilterTag == tag) ? nil : tag
                    }
                }
                Spacer()
                Text("\(model.filteredProcesses.count)개 표시")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 8)

            Divider()

            List(model.filteredProcesses) { proc in
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(proc.displayName)
                                .font(.system(size: 13, weight: .medium))
                                .lineLimit(1)
                            if let tag = proc.tag {
                                Text(tag.rawValue)
                                    .font(.system(size: 9, weight: .semibold))
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 1)
                                    .background(Color.secondary.opacity(0.14))
                                    .clipShape(RoundedRectangle(cornerRadius: 3))
                            }
                            if proc.isProtected {
                                Image(systemName: "lock.fill")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        Text("PID \(proc.pid) · \(proc.command)")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    Spacer(minLength: 10)
                    VStack(alignment: .trailing, spacing: 1) {
                        Text(Formatters.percent(proc.cpuPercent))
                            .font(.system(size: 12, weight: .semibold).monospacedDigit())
                            .foregroundStyle(proc.cpuPercent >= 50 ? .orange : .primary)
                        Text("CPU")
                            .font(.system(size: 9))
                            .foregroundStyle(.secondary)
                    }
                    .frame(width: 58, alignment: .trailing)

                    VStack(alignment: .trailing, spacing: 1) {
                        Text(Formatters.bytes(proc.memoryBytes))
                            .font(.system(size: 12, weight: .medium).monospacedDigit())
                        Text("RAM")
                            .font(.system(size: 9))
                            .foregroundStyle(.secondary)
                    }
                    .frame(width: 70, alignment: .trailing)

                    Button("종료") {
                        model.terminateCandidate = proc
                    }
                    .controlSize(.small)
                    .disabled(proc.isProtected)
                    .help(proc.isProtected ? "macOS 보호 프로세스 및 MacCare 자신은 종료할 수 없습니다." : "정상 종료(SIGTERM) 요청")
                }
                .padding(.vertical, 2)
            }
            .listStyle(.inset)
        }
    }

    // MARK: - Cleanup Tab

    private var cleanupTab: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("디스크 최적화")
                        .font(.title3.weight(.semibold))
                    if let date = model.lastScanDate {
                        Text("마지막 스캔: \(Formatters.daysAgo(date)) · 모든 삭제는 휴지통 이동 기본")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    } else {
                        Text("스캔은 읽기 전용(Dry-Run)입니다. 선택 후 실행해야 이동됩니다.")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer()
                if model.isScanning {
                    ProgressView()
                        .controlSize(.small)
                    Button("중단") {
                        model.cancelScan()
                    }
                    .controlSize(.small)
                } else {
                    Button(model.lastScanDate == nil ? "디스크 스캔" : "다시 스캔") {
                        model.startCleanupScan()
                    }
                    .controlSize(.small)
                    .keyboardShortcut("r", modifiers: .command)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)

            if model.isScanning && !model.scanPhase.isEmpty {
                HStack {
                    Text(model.scanPhase)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 8)
            }

            Divider()

            if model.cleanupItems.isEmpty {
                VStack(spacing: 12) {
                    Image(systemName: "internaldrive")
                        .font(.system(size: 34))
                        .foregroundStyle(.secondary)
                    Text(model.isScanning ? "디스크를 분석하고 있습니다…" : (model.lastScanDate == nil ? "먼저 [디스크 스캔]을 눌러 정리 후보를 확인하세요." : "정리할 큰 캐시나 오래된 항목을 찾지 못했습니다."))
                        .font(.callout)
                        .foregroundStyle(.secondary)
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
                            panelBox {
                                Text("최근 실행 결과")
                                    .font(.subheadline.weight(.semibold))
                                ForEach(Array(model.cleanupResults.enumerated()), id: \.offset) { _, result in
                                    HStack(spacing: 8) {
                                        Image(systemName: result.succeeded ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                                            .foregroundStyle(result.succeeded ? .green : .red)
                                        Text(result.item.name)
                                            .font(.caption.weight(.medium))
                                        Spacer()
                                        Text(result.message)
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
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
                    .controlSize(.small)
                    Button("선택 해제") {
                        model.clearSelection()
                    }
                    .controlSize(.small)
                    Spacer()
                    Text("선택: \(model.selectedCleanupItems.count)개 · \(Formatters.bytes(model.selectedCleanupBytes))")
                        .font(.caption.weight(.medium).monospacedDigit())
                    Button(model.selectedHasDestructive ? "선택 항목 정리 실행" : "휴지통으로 이동") {
                        model.showCleanupConfirm = true
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(model.selectedCleanupItems.isEmpty || model.isCleaning)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
            }
        }
    }

    private func cleanupCategorySection(_ category: CleanupCategory, rows: [CleanupItem]) -> some View {
        let catBytes = rows.reduce(UInt64(0)) { $0 &+ $1.sizeBytes }
        return panelBox {
            HStack {
                Label(category.title, systemImage: category.symbolName)
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Text("\(rows.count)개 · \(Formatters.bytes(catBytes))")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            Text(category.subtitle)
                .font(.caption2)
                .foregroundStyle(.secondary)

            Divider()

            VStack(spacing: 8) {
                ForEach(rows) { item in
                    HStack(alignment: .top, spacing: 10) {
                        Toggle("", isOn: Binding(
                            get: { model.selectedCleanupIDs.contains(item.id) },
                            set: { _ in model.toggleSelection(for: item.id) }
                        ))
                        .toggleStyle(.checkbox)
                        .labelsHidden()
                        .padding(.top, 2)

                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text(item.name)
                                    .font(.caption.weight(.medium))
                                let pInfo = model.priorityInfo(for: item)
                                Text(pInfo.priority.badge)
                                    .font(.system(size: 9, weight: .bold))
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 1)
                                    .background(priorityColor(pInfo.priority).opacity(0.16))
                                    .foregroundStyle(priorityColor(pInfo.priority))
                                    .clipShape(Capsule())
                                Text(item.risk.label)
                                    .font(.system(size: 9, weight: .semibold))
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 1)
                                    .background(riskColor(item.risk).opacity(0.16))
                                    .foregroundStyle(riskColor(item.risk))
                                    .clipShape(Capsule())
                            }
                            Text(item.note)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                            HStack(spacing: 8) {
                                Text(Formatters.shortPath(item.path, homeDirectory: NSHomeDirectory()))
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                if let mod = item.lastModified {
                                    Text("· 수정 \(Formatters.daysAgo(mod))")
                                }
                            }
                            .font(.system(size: 10))
                            .foregroundStyle(.tertiary)
                        }
                        Spacer(minLength: 8)
                        Text(Formatters.bytes(item.sizeBytes))
                            .font(.caption.weight(.semibold).monospacedDigit())
                            .frame(width: 68, alignment: .trailing)

                        if item.action == .trashPath {
                            Button {
                                model.revealInFinder(item.path)
                            } label: {
                                Image(systemName: "folder")
                                    .font(.caption)
                            }
                            .buttonStyle(.borderless)
                            .help("Finder에서 열기")
                        }
                    }
                }
            }
        }
    }

    // MARK: - Settings Tab

    private var settingsTab: some View {
        Form {
            Section("메뉴바 및 모니터링") {
                Picker("메뉴바 표시", selection: $model.settings.menuBarStyle) {
                    ForEach(MenuBarDisplayStyle.allCases) { style in
                        Text(style.rawValue).tag(style)
                    }
                }
                Picker("갱신 주기", selection: $model.settings.refreshIntervalSeconds) {
                    Text("1초 (빠름)").tag(1.0)
                    Text("2초 (권장)").tag(2.0)
                    Text("5초 (저전력)").tag(5.0)
                }
                Toggle(
                    "로그인 시 자동 실행",
                    isOn: Binding(
                        get: { model.launchAtLoginEnabled },
                        set: { model.setLaunchAtLogin($0) }
                    )
                )
                .disabled(!model.launchAtLoginAvailable)
                if !model.launchAtLoginNote.isEmpty {
                    Text(model.launchAtLoginNote)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }

            Section("저부하 자동 감지 (승인 후 휴지통 이동)") {
                Toggle("자동 감지 켜기 (리소스 1% 미만 목표)", isOn: $model.settings.autoMonitorEnabled)
                Picker("감지 주기", selection: $model.settings.autoMonitorIntervalMinutes) {
                    Text("10분").tag(10)
                    Text("15분 (권장)").tag(15)
                    Text("30분").tag(30)
                    Text("60분").tag(60)
                }
                .disabled(!model.settings.autoMonitorEnabled)
                Picker("작업 유예 시간 (최근 수정 보호)", selection: $model.settings.autoMonitorGraceHours) {
                    Text("6시간").tag(6)
                    Text("24시간 (권장)").tag(24)
                    Text("72시간").tag(72)
                }
                .disabled(!model.settings.autoMonitorEnabled)
                Stepper(
                    "CPU 보호 임계치: \(Int(model.settings.autoMonitorMaxCPUPercent))% 이상 시 건너뜀",
                    value: $model.settings.autoMonitorMaxCPUPercent,
                    in: 20...85,
                    step: 5
                )
                .disabled(!model.settings.autoMonitorEnabled)
                Toggle("우선순위 정리 알림 보내기", isOn: $model.settings.autoMonitorNotifications)
                    .disabled(!model.settings.autoMonitorEnabled)
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(model.autoMonitorStatus)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        Text(String(format: "MacCare 현재 자가 CPU 점유: %.2f%%", model.selfCPUPercent))
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button(model.isAutoChecking ? "감지 중…" : "지금 감지 테스트") {
                        model.runAutoMonitorCheck(manual: true)
                    }
                    .controlSize(.small)
                    .disabled(model.isAutoChecking)
                }
                Text("작업 중인 앱·기본 시스템·앱 잔여물·AI 모델은 자동 제안에서 제외되며, 항상 우선순위(P1/P2/P3)로 먼저 물어본 뒤 휴지통으로만 이동합니다.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

            Section("메모리 · 프로세스 자동 최적화") {
                Toggle("유휴 메모리·프로세스 자동 최적화 켜기 (3분 주기)", isOn: $model.settings.autoMemoryOptimizeEnabled)
                Stepper(
                    "작동 RAM 기준: \(Int(model.settings.autoMemoryTriggerRAMPercent))% 이상 (또는 압력 주의/높음)",
                    value: $model.settings.autoMemoryTriggerRAMPercent,
                    in: 50...95,
                    step: 5
                )
                .disabled(!model.settings.autoMemoryOptimizeEnabled)
                Picker("연속 유휴 판단 기준", selection: $model.settings.autoMemoryIdleMinutes) {
                    Text("5분").tag(5)
                    Text("15분 (권장)").tag(15)
                    Text("30분").tag(30)
                    Text("60분").tag(60)
                }
                .disabled(!model.settings.autoMemoryOptimizeEnabled)
                Stepper(
                    "대상 최소 메모리: \(model.settings.autoMemoryMinProcessMB) MB",
                    value: $model.settings.autoMemoryMinProcessMB,
                    in: 100...2000,
                    step: 50
                )
                .disabled(!model.settings.autoMemoryOptimizeEnabled)
                Toggle("장시간 유휴 무상태 워커 자동 안전 종료 (SIGTERM)", isOn: $model.settings.autoTerminateStatelessWorkers)
                    .disabled(!model.settings.autoMemoryOptimizeEnabled)
                Text("활성 전면 앱·시스템 프로세스·일반 작업 앱은 절대 자동 종료하지 않습니다. 언어 서버·유휴 로컬 AI 워커 등 재시작 가능한 백그라운드 워커만 안전 종료하며, 일반 고메모리 유휴 앱은 비파괴 우선순위 하향(nice +10)과 종료 제안만 표시합니다.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)

                ForEach(model.settings.excludedProcessNames, id: \.self) { name in
                    HStack {
                        Text(name)
                            .font(.caption)
                        Spacer()
                        Button("제거") {
                            model.removeExcludedProcess(name)
                        }
                        .buttonStyle(.borderless)
                        .font(.caption)
                        .foregroundStyle(.red)
                    }
                }
                HStack(spacing: 8) {
                    TextField("제외할 프로세스 이름 (예: ollama, node)", text: $model.excludedProcessDraft)
                        .textFieldStyle(.roundedBorder)
                    Button("제외 추가") {
                        model.addExcludedProcess(model.excludedProcessDraft)
                    }
                    .controlSize(.small)
                    .disabled(model.excludedProcessDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                HStack {
                    Text(model.memoryOptimizerStatus)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button(model.isOptimizingMemory ? "최적화 중…" : "지금 최적화 실행") {
                        model.optimizeMemoryAndProcesses(manual: true)
                    }
                    .controlSize(.small)
                    .disabled(model.isOptimizingMemory)
                }
            }

            Section("프로그램 종료 시 캐시 자동 정리") {
                Toggle("앱 종료 시 캐시 자동 정리 켜기 (유휴 CPU 0%)", isOn: $model.settings.cleanCacheOnAppQuitEnabled)
                Picker("정리 방식", selection: $model.settings.quitCacheMode) {
                    ForEach(QuitCachePolicyMode.allCases) { mode in
                        Text(mode.rawValue).tag(mode)
                    }
                }
                .disabled(!model.settings.cleanCacheOnAppQuitEnabled)
                Picker("최소 캐시 크기", selection: $model.settings.quitCacheMinSizeMB) {
                    Text("1 MB 이상").tag(1)
                    Text("5 MB 이상 (권장)").tag(5)
                    Text("10 MB 이상").tag(10)
                    Text("25 MB 이상").tag(25)
                    Text("50 MB 이상").tag(50)
                }
                .disabled(!model.settings.cleanCacheOnAppQuitEnabled)
                Text("앱이 완전히 종료된 뒤 2초 확인 후 로그인·설정·북마크는 건드리지 않고 재생성 가능한 캐시 폴더(Library/Caches, GPUCache, Code Cache 등)만 휴지통으로 이동합니다. Apple 시스템 앱·MacCare·1Password는 자동 보호됩니다.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)

                ForEach(model.settings.quitCacheExcludedBundleIDs, id: \.self) { appID in
                    HStack {
                        Text(appID)
                            .font(.caption)
                        Spacer()
                        Button("제거") {
                            model.removeQuitCacheExcluded(appID)
                        }
                        .buttonStyle(.borderless)
                        .font(.caption)
                        .foregroundStyle(.red)
                    }
                }
                HStack(spacing: 8) {
                    TextField("캐시 유지할 앱 이름 또는 번들 ID (예: Chrome, Xcode)", text: $model.quitCacheExcludedDraft)
                        .textFieldStyle(.roundedBorder)
                    Button("제외 추가") {
                        model.addQuitCacheExcluded(model.quitCacheExcludedDraft)
                    }
                    .controlSize(.small)
                    .disabled(model.quitCacheExcludedDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                Text(model.quitCacheStatus)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

            Section("디스크 스캔 기준") {
                Stepper(
                    "오래된 항목 기준: \(model.settings.staleDaysThreshold)일",
                    value: $model.settings.staleDaysThreshold,
                    in: 7...180,
                    step: 7
                )
                Stepper(
                    "대용량 다운로드 기준: \(model.settings.largeDownloadMBThreshold) MB",
                    value: $model.settings.largeDownloadMBThreshold,
                    in: 50...2000,
                    step: 50
                )
            }

            Section("오래된 node_modules 탐색 폴더") {
                ForEach(model.settings.devScanRoots, id: \.self) { root in
                    HStack {
                        Text(Formatters.shortPath(root, homeDirectory: NSHomeDirectory()))
                            .font(.caption)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer()
                        Button("제거") {
                            model.removeScanRoot(path: root)
                        }
                        .buttonStyle(.borderless)
                        .font(.caption)
                        .foregroundStyle(.red)
                    }
                }
                Button("폴더 추가…") {
                    model.chooseAndAddScanRoot()
                }
                .controlSize(.small)
            }

            Section {
                HStack {
                    Button("기본 설정으로 복원") {
                        model.resetDefaults()
                    }
                    Spacer()
                    Button("MacCare 종료") {
                        NSApp.terminate(nil)
                    }
                    .foregroundStyle(.red)
                }
            }
        }
        .formStyle(.grouped)
        .padding(.vertical, 6)
    }

    // MARK: - Helpers

    private func panelBox<Content: View>(stroke: Color = Color.secondary.opacity(0.2), @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            content()
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(nsColor: .controlBackgroundColor))
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .stroke(stroke, lineWidth: 1)
        )
    }

    private func statMini(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(title)
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
            Text(value)
                .font(.caption.weight(.medium).monospacedDigit())
        }
    }

    private func tagChip(label: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(label)
                .font(.caption2.weight(.medium))
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(selected ? Color.accentColor.opacity(0.2) : Color.secondary.opacity(0.1))
                .foregroundStyle(selected ? Color.accentColor : Color.primary)
                .clipShape(Capsule())
        }
        .buttonStyle(.borderless)
    }

    private func riskColor(_ risk: CleanupRiskLevel) -> Color {
        switch risk {
        case .safe: return .green
        case .review: return .orange
        case .destructive: return .red
        }
    }

    private func priorityColor(_ priority: CleanupPriority) -> Color {
        switch priority {
        case .p1: return .red
        case .p2: return .orange
        case .p3: return .blue
        }
    }
}
