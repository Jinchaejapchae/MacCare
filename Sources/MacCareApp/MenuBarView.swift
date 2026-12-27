import SwiftUI
import AppKit
import MacCareCore

struct MenuBarView: View {
    @ObservedObject var model: AppModel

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
        .onAppear {
            model.refreshNow(includeProcesses: true)
        }
        .confirmationDialog(
            "프로세스를 종료할까요?",
            isPresented: Binding(
                get: { model.popoverPendingTerminate != nil },
                set: { if !$0 { model.popoverPendingTerminate = nil } }
            ),
            titleVisibility: .visible
        ) {
            if let item = model.popoverPendingTerminate {
                Button("정상 종료 (SIGTERM)", role: .destructive) {
                    model.terminate(item, force: false)
                    model.popoverPendingTerminate = nil
                }
                Button("취소", role: .cancel) {
                    model.popoverPendingTerminate = nil
                }
            }
        } message: {
            if let item = model.popoverPendingTerminate {
                Text("\(item.displayName) (PID \(item.pid))\nCPU \(Formatters.percent(item.cpuPercent)) · RAM \(Formatters.bytes(item.memoryBytes))")
            }
        }
    }

    private var headerSection: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 2) {
                Text("MacCare")
                    .font(.system(size: 14, weight: .semibold))
                Text("가동 \(Formatters.uptime(model.snapshot.uptimeSeconds)) · \(model.hardware.logicalCores)코어")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button {
                model.refreshNow(includeProcesses: true)
            } label: {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 12))
            }
            .buttonStyle(.borderless)
            .help("지금 새로고침")
        }
    }

    private var metricsSection: some View {
        VStack(spacing: 10) {
            // CPU row
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Label("CPU", systemImage: "cpu")
                        .font(.caption.weight(.medium))
                    Spacer()
                    Text(Formatters.percent(model.snapshot.cpu.totalPercent))
                        .font(.system(size: 12, weight: .semibold).monospacedDigit())
                        .foregroundStyle(usageColor(for: model.snapshot.cpu.totalPercent))
                }
                SparklineView(
                    values: model.cpuHistory,
                    tint: usageColor(for: model.snapshot.cpu.totalPercent)
                )
                .frame(height: 26)
                HStack {
                    Text("사용자 \(Formatters.compactPercent(model.snapshot.cpu.userPercent)) · 시스템 \(Formatters.compactPercent(model.snapshot.cpu.systemPercent))")
                    Spacer()
                    if let load1 = model.snapshot.cpu.loadAverage.first {
                        Text(String(format: "Load %.2f", load1))
                    }
                }
                .font(.caption2.monospacedDigit())
                .foregroundStyle(.secondary)
            }

            // RAM row
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Label("RAM", systemImage: "memorychip")
                        .font(.caption.weight(.medium))
                    Text(model.snapshot.memory.pressure.label)
                        .font(.caption2.weight(.medium))
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(pressureColor(for: model.snapshot.memory.pressure.label).opacity(0.16))
                        .foregroundStyle(pressureColor(for: model.snapshot.memory.pressure.label))
                        .clipShape(Capsule())
                    Spacer()
                    Text("\(Formatters.memoryGB(model.snapshot.memory.usedBytes)) / \(Formatters.memoryGB(model.snapshot.memory.totalBytes))")
                        .font(.system(size: 12, weight: .semibold).monospacedDigit())
                }
                MetricBar(
                    ratio: model.snapshot.memory.usedPercent / 100.0,
                    tint: usageColor(for: model.snapshot.memory.usedPercent)
                )
                HStack {
                    Text("앱 \(Formatters.memoryGB(model.snapshot.memory.appBytes)) · 압축 \(Formatters.memoryGB(model.snapshot.memory.compressedBytes))")
                    Spacer()
                    Text("스왑 \(Formatters.memoryGB(model.snapshot.memory.swapUsedBytes))")
                        .foregroundStyle(model.snapshot.memory.swapUsedBytes > 2_000_000_000 ? .orange : .secondary)
                }
                .font(.caption2.monospacedDigit())
                .foregroundStyle(.secondary)
            }

            // Disk row
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Label("디스크", systemImage: "internaldrive")
                        .font(.caption.weight(.medium))
                    Spacer()
                    Text("남음 \(Formatters.bytes(model.snapshot.disk.availableBytes))")
                        .font(.system(size: 12, weight: .semibold).monospacedDigit())
                }
                MetricBar(
                    ratio: model.snapshot.disk.usedPercent / 100.0,
                    tint: usageColor(for: model.snapshot.disk.usedPercent)
                )
                HStack {
                    Text("사용 \(Formatters.bytes(model.snapshot.disk.usedBytes)) / \(Formatters.bytes(model.snapshot.disk.totalBytes))")
                    Spacer()
                    if model.snapshot.disk.purgeableBytes > 100_000_000 {
                        Text("자동 확보 가능 \(Formatters.bytes(model.snapshot.disk.purgeableBytes))")
                    }
                }
                .font(.caption2.monospacedDigit())
                .foregroundStyle(.secondary)
            }
        }
    }

    private var topProcessesSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("부하 상위 프로세스")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Button("전체 보기") {
                    openDashboard(tab: .processes)
                }
                .font(.caption2)
                .buttonStyle(.borderless)
            }

            if model.topProcessesForPopover.isEmpty {
                Text("프로세스 정보를 불러오는 중…")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(model.topProcessesForPopover) { proc in
                    HStack(spacing: 6) {
                        Text(proc.displayName)
                            .font(.caption)
                            .lineLimit(1)
                            .truncationMode(.tail)
                        if let tag = proc.tag {
                            Text(tag.rawValue)
                                .font(.system(size: 9, weight: .semibold))
                                .padding(.horizontal, 4)
                                .padding(.vertical, 1)
                                .background(Color.secondary.opacity(0.14))
                                .clipShape(RoundedRectangle(cornerRadius: 3))
                        }
                        Spacer(minLength: 4)
                        Text(Formatters.percent(proc.cpuPercent))
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(proc.cpuPercent >= 50 ? .orange : .primary)
                            .frame(width: 46, alignment: .trailing)
                        Text(Formatters.bytes(proc.memoryBytes))
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .frame(width: 56, alignment: .trailing)
                        Button {
                            model.popoverPendingTerminate = proc
                        } label: {
                            Image(systemName: proc.isProtected ? "lock.fill" : "xmark.circle")
                                .font(.system(size: 11))
                                .foregroundStyle(proc.isProtected ? Color.secondary.opacity(0.5) : Color.secondary)
                        }
                        .buttonStyle(.borderless)
                        .disabled(proc.isProtected)
                        .help(proc.isProtected ? "시스템 보호 프로세스" : "종료 요청 (SIGTERM)")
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
                        .foregroundStyle(.secondary)
                }
            }
            Spacer()
            Button(model.isOptimizingMemory ? "정리 중" : "RAM 정리") {
                model.optimizeMemoryAndProcesses(manual: true)
            }
            .controlSize(.small)
            .disabled(model.isOptimizingMemory)
            .help("유휴 메모리·백그라운드 프로세스 즉시 최적화")

            Button(model.lastScanDate == nil ? "스캔" : "디스크") {
                if model.lastScanDate == nil {
                    model.startCleanupScan()
                }
                openDashboard(tab: .cleanup)
            }
            .controlSize(.small)
        }
    }

    private var footerSection: some View {
        HStack {
            Button("대시보드 열기") {
                openDashboard(tab: .overview)
            }
            .keyboardShortcut(.defaultAction)
            .controlSize(.small)

            Spacer()

            Button("설정") {
                openDashboard(tab: .settings)
            }
            .buttonStyle(.borderless)
            .font(.caption)

            Button("종료") {
                NSApp.terminate(nil)
            }
            .buttonStyle(.borderless)
            .font(.caption)
            .foregroundStyle(.secondary)
        }
    }

    private func openDashboard(tab: DashboardTab) {
        model.openDashboard(tab: tab)
    }
}
