import Foundation

/// 프로세스별 연속 유휴 시간을 PID 재사용에 안전하게 추적한다.
public struct ProcessIdleTracker: Equatable, Sendable {
    public struct Entry: Equatable, Sendable {
        public let command: String
        public let idleSince: Date

        public init(command: String, idleSince: Date) {
            self.command = command
            self.idleSince = idleSince
        }
    }

    public private(set) var entries: [Int32: Entry]

    public init(entries: [Int32: Entry] = [:]) {
        self.entries = entries
    }

    /// 현재 프로세스 스냅샷을 반영해 연속 유휴 상태(`cpuPercent < idleCPUThreshold`)를 갱신한다.
    public mutating func update(
        processes: [ProcessItem],
        now: Date,
        idleCPUThreshold: Double = 1.0
    ) {
        var next: [Int32: Entry] = [:]
        next.reserveCapacity(processes.count)

        for proc in processes {
            if proc.cpuPercent < idleCPUThreshold {
                if let existing = entries[proc.pid], existing.command == proc.command {
                    next[proc.pid] = existing
                } else {
                    next[proc.pid] = Entry(command: proc.command, idleSince: now)
                }
            }
        }
        entries = next
    }

    public func idleMinutes(for pid: Int32, command: String, now: Date) -> Int {
        guard let entry = entries[pid], entry.command == command else { return 0 }
        let seconds = max(0, now.timeIntervalSince(entry.idleSince))
        return Int(seconds / 60.0)
    }

    public mutating func remove(pid: Int32) {
        entries.removeValue(forKey: pid)
    }
}

public enum ProcessMemoryOptimizer {
    /// 장시간 완전 유휴 상태일 때 `SIGTERM`으로 안전하게 종료해도 작업 손실이 없고
    /// 필요 시 에디터·도구가 자동 재시작하는 무상태 백그라운드 워커/언어 서버 목록.
    public static let statelessWorkerNames: Set<String> = [
        "sourcekit-lsp",
        "clangd",
        "gopls",
        "rust-analyzer",
        "pyright-langserver",
        "eslint_d",
        "typescript-language-server",
        "tsserver",
        "ollama_llama_server",
        "llama-server",
        "mlx_lm.server"
    ]

    /// 명령 줄 패턴으로 식별되는 무상태 워커 (예: `node .../tsserver.js`, `python ... mlx_lm.server`).
    public static let statelessCommandTokens: [String] = [
        "tsserver.js",
        "pyright-langserver",
        "eslint_d",
        "sourcekit-lsp",
        "ollama_llama_server",
        "mlx_lm.server",
        "llama-server"
    ]

    public static func isStatelessRestartableWorker(_ proc: ProcessItem) -> Bool {
        let lowerName = proc.displayName.lowercased()
        if statelessWorkerNames.contains(lowerName) {
            return true
        }
        let firstToken = proc.command.split(separator: " ", maxSplits: 1).first.map(String.init) ?? proc.command
        let base = (firstToken as NSString).lastPathComponent.lowercased()
        if statelessWorkerNames.contains(base) {
            return true
        }
        let lowerCmd = proc.command.lowercased()
        return statelessCommandTokens.contains(where: { lowerCmd.contains($0) })
    }

    public static func isUserExcluded(_ proc: ProcessItem, excludedNames: [String]) -> Bool {
        guard !excludedNames.isEmpty else { return false }
        let lowerName = proc.displayName.lowercased()
        let lowerCmd = proc.command.lowercased()
        for raw in excludedNames {
            let needle = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard !needle.isEmpty else { continue }
            if lowerName == needle || lowerName.contains(needle) || lowerCmd.contains(needle) {
                return true
            }
        }
        return false
    }

    public static func shouldTriggerOptimization(
        memory: MemorySnapshot,
        settings: AppSettings,
        forceManual: Bool
    ) -> Bool {
        if forceManual { return true }
        guard settings.autoMemoryOptimizeEnabled else { return false }
        if memory.pressure != .normal { return true }
        return memory.usedPercent >= settings.autoMemoryTriggerRAMPercent
    }

    /// 현재 프로세스 목록과 유휴 추적기를 바탕으로 안전한 자동 최적화 액션과 사용자 승인 제안을 생성한다.
    public static func evaluate(
        processes: [ProcessItem],
        memory: MemorySnapshot,
        idleTracker: ProcessIdleTracker,
        now: Date,
        settings: AppSettings,
        frontmostPID: Int32?,
        alreadyDeprioritizedPIDs: Set<Int32> = [],
        forceManual: Bool = false
    ) -> ProcessOptimizationPlan {
        guard shouldTriggerOptimization(memory: memory, settings: settings, forceManual: forceManual) else {
            return .empty
        }

        let minBytes = UInt64(max(50, settings.autoMemoryMinProcessMB)) * 1_000_000
        let suggestMinBytes = max(minBytes, 500_000_000)
        let requiredIdleMinutes = forceManual ? max(1, settings.autoMemoryIdleMinutes / 3) : max(1, settings.autoMemoryIdleMinutes)

        // 전면 활성 앱과 그 하위 프로세스 트리(직속 자식·손자 LSP 등)를 모두 보호한다.
        let parentByPID = Dictionary(processes.map { ($0.pid, $0.ppid) }, uniquingKeysWith: { first, _ in first })
        func isInFrontmostSubtree(_ pid: Int32) -> Bool {
            guard let frontmostPID else { return false }
            var cursor: Int32 = pid
            for _ in 0..<8 {
                if cursor == frontmostPID { return true }
                guard let parent = parentByPID[cursor], parent > 1, parent != cursor else { break }
                cursor = parent
            }
            return false
        }

        var autoActions: [ProcessOptimizationCandidate] = []
        var suggestions: [ProcessOptimizationCandidate] = []

        for proc in processes {
            // 시스템/자신/전면 활성 앱 트리/사용자 제외 목록은 절대 건드리지 않는다.
            if proc.isProtected { continue }
            if proc.tag == .system { continue }
            if isInFrontmostSubtree(proc.pid) { continue }
            if isUserExcluded(proc, excludedNames: settings.excludedProcessNames) { continue }
            guard proc.memoryBytes >= minBytes else { continue }

            let idleMins = idleTracker.idleMinutes(for: proc.pid, command: proc.command, now: now)
            guard idleMins >= requiredIdleMinutes else { continue }

            let isStateless = isStatelessRestartableWorker(proc)
            let priority: CleanupPriority
            if memory.pressure == .critical || proc.memoryBytes >= 1_000_000_000 {
                priority = .p1
            } else if proc.memoryBytes >= 450_000_000 || memory.pressure == .warning {
                priority = .p2
            } else {
                priority = .p3
            }

            if isStateless {
                if settings.autoTerminateStatelessWorkers {
                    autoActions.append(
                        ProcessOptimizationCandidate(
                            process: proc,
                            action: .terminateIdleWorker,
                            priority: priority,
                            idleMinutes: idleMins,
                            reason: "\(idleMins)분 연속 유휴 무상태 워커 · RAM \(Formatters.bytes(proc.memoryBytes)) 회수"
                        )
                    )
                } else {
                    if !alreadyDeprioritizedPIDs.contains(proc.pid) {
                        autoActions.append(
                            ProcessOptimizationCandidate(
                                process: proc,
                                action: .deprioritize,
                                priority: priority,
                                idleMinutes: idleMins,
                                reason: "\(idleMins)분 유휴 백그라운드 워커 · CPU 우선순위 하향"
                            )
                        )
                    }
                    suggestions.append(
                        ProcessOptimizationCandidate(
                            process: proc,
                            action: .suggestTerminate,
                            priority: priority,
                            idleMinutes: idleMins,
                            reason: "\(idleMins)분 유휴 무상태 워커 · 승인 시 안전 종료(\(Formatters.bytes(proc.memoryBytes)))"
                        )
                    )
                }
            } else {
                // 일반 앱·브라우저 헬퍼는 절대 자동 종료하지 않는다 (비파괴 우선순위 하향 + 대용량만 종료 제안)
                if !alreadyDeprioritizedPIDs.contains(proc.pid) {
                    autoActions.append(
                        ProcessOptimizationCandidate(
                            process: proc,
                            action: .deprioritize,
                            priority: priority,
                            idleMinutes: idleMins,
                            reason: "\(idleMins)분 유휴 백그라운드(\(Formatters.bytes(proc.memoryBytes))) · 비파괴 우선순위 하향"
                        )
                    )
                }
                if proc.memoryBytes >= suggestMinBytes {
                    suggestions.append(
                        ProcessOptimizationCandidate(
                            process: proc,
                            action: .suggestTerminate,
                            priority: priority,
                            idleMinutes: idleMins,
                            reason: "\(idleMins)분 유휴 고메모리(\(Formatters.bytes(proc.memoryBytes))) · 직접 확인 후 종료 권장"
                        )
                    )
                }
            }
        }

        let sortCandidates: (ProcessOptimizationCandidate, ProcessOptimizationCandidate) -> Bool = { lhs, rhs in
            if lhs.priority != rhs.priority {
                return lhs.priority < rhs.priority
            }
            return lhs.process.memoryBytes > rhs.process.memoryBytes
        }

        return ProcessOptimizationPlan(
            autoActions: autoActions.sorted(by: sortCandidates),
            suggestions: suggestions.sorted(by: sortCandidates)
        )
    }
}
