#if os(Windows)
import Foundation
import SwiftCrossUI
import MacCareCore
import MacCareWinCore

/// 맥 `MenuBarView`(메뉴바 팝오버)와 같은 구성: 머리말 · CPU/RAM/디스크 · 상위 프로세스 · 디스크 스캔 · 아래 버튼.
struct PopoverView: View {
    var model: AppModel
    var onOpenDashboard: (DashboardTab) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            headerSection
            Divider()
            metricsSection
            Divider()
            topProcessesSection
            Divider()
            quickDiskSection
            Divider()
            footerSection
        }
        .padding(14)
        .frame(width: 356)
        .alert(terminateTitle, isPresented: Binding(
            get: { model.popoverPendingTerminate != nil },
            set: { if !$0 { model.popoverPendingTerminate = nil } }
        )) {
            Button("정상 종료 (창 닫기 요청)") {
                if let item = model.popoverPendingTerminate {
                    model.terminate(item, force: false)
                }
                model.popoverPendingTerminate = nil
            }
            Button("취소") {
                model.popoverPendingTerminate = nil
            }
        }
    }

    private var terminateTitle: String {
        guard let item = model.popoverPendingTerminate else { return "프로세스를 종료할까요?" }
        return "프로세스를 종료할까요?\n\(item.displayName) (PID \(item.pid))\nCPU \(Formatters.percent(item.cpuPercent)) · RAM \(Formatters.bytes(item.memoryBytes))"
    }

    private var headerSection: some View {
        HStack(alignment: .center) {
            VStack(alignment: .leading, spacing: 2) {
                Text("MacCare")
                    .font(.system(size: 14, weight: .semibold))
                Text("가동 \(Formatters.uptime(model.snapshot.uptimeSeconds)) · \(model.hardware.logicalCores)코어")
                    .font(.caption2)
                    .foregroundColor(Palette.secondary)
            }
            Spacer()
            Button("⟳") {
                model.refreshNow(includeProcesses: true)
            }
            .buttonStyle(.borderless)
            .help("지금 새로고침")
        }
    }

    private var metricsSection: some View {
        VStack(spacing: 10) {
            // CPU
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    SymbolLabel(title: "CPU", symbol: "🧠")
                    Spacer()
                    Text(Formatters.percent(model.snapshot.cpu.totalPercent))
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(usageColor(for: model.snapshot.cpu.totalPercent))
                }
                SparklineView(values: model.cpuHistory, tint: usageColor(for: model.snapshot.cpu.totalPercent))
                    .frame(height: 26)
                HStack {
                    Text("사용자 \(Formatters.compactPercent(model.snapshot.cpu.userPercent)) · 시스템 \(Formatters.compactPercent(model.snapshot.cpu.systemPercent))")
                    Spacer()
                    if let avg1 = model.snapshot.cpu.loadAverage.first {
                        Text("1분 평균 \(Formatters.compactPercent(avg1))")
                    }
                }
                .font(.caption2)
                .foregroundColor(Palette.secondary)
            }

            // RAM
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    SymbolLabel(title: "RAM", symbol: "🧩")
                    Badge(text: model.snapshot.memory.pressure.label, tint: pressureColor(for: model.snapshot.memory.pressure.label))
                    Spacer()
                    Text("\(Formatters.memoryGB(model.snapshot.memory.usedBytes)) / \(Formatters.memoryGB(model.snapshot.memory.totalBytes))")
                        .font(.system(size: 12, weight: .semibold))
                }
                MetricBar(ratio: model.snapshot.memory.usedPercent / 100.0, tint: usageColor(for: model.snapshot.memory.usedPercent))
                HStack {
                    Text("앱 \(Formatters.memoryGB(model.snapshot.memory.appBytes)) · 압축 \(Formatters.memoryGB(model.snapshot.memory.compressedBytes))")
                        .foregroundColor(Palette.secondary)
                    Spacer()
                    Text("페이지 파일 \(Formatters.memoryGB(model.snapshot.memory.swapUsedBytes))")
                        .foregroundColor(model.snapshot.memory.swapUsedBytes > 2_000_000_000 ? Color.orange : Palette.secondary)
                }
                .font(.caption2)
            }

            // Disk
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    SymbolLabel(title: "디스크 (\(model.snapshot.disk.mountPath))", symbol: "💽")
                    Spacer()
                    Text("남음 \(Formatters.bytes(model.snapshot.disk.availableBytes))")
                        .font(.system(size: 12, weight: .semibold))
                }
                MetricBar(ratio: model.snapshot.disk.usedPercent / 100.0, tint: usageColor(for: model.snapshot.disk.usedPercent))
                HStack {
                    Text("사용 \(Formatters.bytes(model.snapshot.disk.usedBytes)) / \(Formatters.bytes(model.snapshot.disk.totalBytes))")
                    Spacer()
                }
                .font(.caption2)
                .foregroundColor(Palette.secondary)
            }
        }
    }

    private var topProcessesSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("부하 상위 프로세스")
                    .font(.caption.weight(.semibold))
                    .foregroundColor(Palette.secondary)
                Spacer()
                Button("전체 보기") {
                    onOpenDashboard(.processes)
                }
                .buttonStyle(.borderless)
            }

            if model.topProcessesForPopover.isEmpty {
                Text("프로세스 정보를 불러오는 중…")
                    .font(.caption2)
                    .foregroundColor(Palette.secondary)
            } else {
                ForEach(model.topProcessesForPopover) { proc in
                    HStack(spacing: 6) {
                        Text(proc.displayName)
                            .font(.caption)
                            .lineLimit(1)
                        if let tag = proc.tag {
                            Badge(text: tag.rawValue, tint: Palette.secondary)
                        }
                        Spacer(minLength: 4)
                        Text(Formatters.percent(proc.cpuPercent))
                            .font(.caption)
                            .foregroundColor(proc.cpuPercent >= 50 ? Color.orange : Palette.primary)
                            .frame(width: 46, alignment: .trailing)
                        Text(Formatters.bytes(proc.memoryBytes))
                            .font(.caption2)
                            .foregroundColor(Palette.secondary)
                            .frame(width: 56, alignment: .trailing)
                        Button(proc.isProtected ? "🔒" : "✕") {
                            model.popoverPendingTerminate = proc
                        }
                        .buttonStyle(.borderless)
                        .disabled(proc.isProtected)
                        .help(proc.isProtected ? "시스템 보호 프로세스" : "종료 요청 (창 닫기)")
                    }
                }
            }
        }
    }

    private var quickDiskSection: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                if model.isScanning {
                    Text(model.scanPhase.isEmpty ? "스캔 중…" : model.scanPhase)
                        .font(.caption)
                        .lineLimit(1)
                } else if model.lastScanDate != nil {
                    Text("정리 후보 \(model.cleanupItems.count)개 · 최대 \(Formatters.bytes(model.totalReclaimableBytes))")
                        .font(.caption.weight(.medium))
                } else {
                    Text("디스크 캐시·AI 모델·node_modules 스캔")
                        .font(.caption)
                        .foregroundColor(Palette.secondary)
                }
            }
            Spacer()
            Button(model.lastScanDate == nil ? "스캔" : "최적화") {
                if model.lastScanDate == nil {
                    model.startCleanupScan()
                }
                onOpenDashboard(.cleanup)
            }
        }
    }

    private var footerSection: some View {
        HStack {
            Button("대시보드 열기") {
                onOpenDashboard(.overview)
            }
            Spacer()
            Button("설정") {
                onOpenDashboard(.settings)
            }
            .buttonStyle(.borderless)
            Button("종료") {
                model.quitApp()
            }
            .buttonStyle(.borderless)
        }
    }
}
#endif
