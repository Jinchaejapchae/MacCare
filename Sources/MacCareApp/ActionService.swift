import Foundation
import AppKit
import Darwin
import MacCareCore

final class ActionService: @unchecked Sendable {
    private let fileManager = FileManager.default

    func terminateProcess(_ item: ProcessItem, force: Bool = false) -> (Bool, String) {
        if CleanupSafety.isProtectedProcess(
            pid: item.pid,
            displayName: item.displayName,
            command: item.command,
            selfPID: getpid()
        ) {
            return (false, "보호된 시스템 프로세스(\(item.displayName))는 종료할 수 없습니다.")
        }

        let signal: Int32 = force ? SIGKILL : SIGTERM
        let status = Darwin.kill(item.pid, signal)
        if status == 0 {
            let label = force ? "강제 종료" : "정상 종료 요청"
            return (true, "\(item.displayName) (PID \(item.pid)) \(label) 완료")
        }

        let err = String(cString: strerror(errno))
        return (false, "종료 실패 (PID \(item.pid)): \(err)")
    }

    /// 비파괴 최적화: 사용자 소유 유휴 백그라운드 프로세스의 CPU 스케줄링 우선순위를 낮춘다 (nice +10).
    func deprioritizeProcess(_ item: ProcessItem, niceValue: Int32 = 10) -> (Bool, String) {
        if item.pid <= 1 || CleanupSafety.isProtectedProcess(
            pid: item.pid,
            displayName: item.displayName,
            command: item.command,
            selfPID: getpid()
        ) {
            return (false, "보호된 프로세스(\(item.displayName))는 변경할 수 없습니다.")
        }

        let clampedNice = min(20, max(1, niceValue))
        let status = Darwin.setpriority(PRIO_PROCESS, id_t(item.pid), clampedNice)
        if status == 0 {
            return (true, "\(item.displayName) (PID \(item.pid)) 우선순위 하향 (nice +\(clampedNice))")
        }

        let err = String(cString: strerror(errno))
        return (false, "우선순위 변경 실패 (PID \(item.pid)): \(err)")
    }

    func executeCleanup(items: [CleanupItem], homeDirectory: String = NSHomeDirectory()) -> [CleanupResult] {
        items.map { executeSingle($0, homeDirectory: homeDirectory) }
    }

    private func executeSingle(_ item: CleanupItem, homeDirectory: String) -> CleanupResult {
        switch item.action {
        case .trashPath:
            return trashItem(item, homeDirectory: homeDirectory)
        case .emptyTrash:
            return emptyTrash(item)
        case .dockerPruneBuilder:
            return runDockerPrune(item, arguments: ["builder", "prune", "-f"])
        case .dockerPruneImages:
            return runDockerPrune(item, arguments: ["image", "prune", "-a", "-f"])
        case .revealOnly:
            return CleanupResult(item: item, succeeded: true, freedBytes: 0, message: "Finder에서 확인하세요.")
        }
    }

    private func trashItem(_ item: CleanupItem, homeDirectory: String) -> CleanupResult {
        let url = URL(fileURLWithPath: item.path)
        let resolved = url.resolvingSymlinksInPath().path

        let validation = CleanupSafety.validateTrashTarget(
            path: item.path,
            homeDirectory: homeDirectory,
            resolvedPath: resolved
        )
        guard validation.isAllowed else {
            return CleanupResult(
                item: item,
                succeeded: false,
                freedBytes: 0,
                message: "안전 차단: \(validation.reason)"
            )
        }

        guard fileManager.fileExists(atPath: item.path) else {
            return CleanupResult(
                item: item,
                succeeded: false,
                freedBytes: 0,
                message: "이미 삭제되었거나 존재하지 않습니다."
            )
        }

        do {
            try fileManager.trashItem(at: url, resultingItemURL: nil)
            return CleanupResult(
                item: item,
                succeeded: true,
                freedBytes: item.sizeBytes,
                message: "휴지통으로 이동됨"
            )
        } catch {
            return CleanupResult(
                item: item,
                succeeded: false,
                freedBytes: 0,
                message: "이동 실패: \(error.localizedDescription)"
            )
        }
    }

    private func emptyTrash(_ item: CleanupItem) -> CleanupResult {
        guard let result = ProcessRunner.run(
            executable: "/usr/bin/osascript",
            arguments: ["-e", "tell application \"Finder\" to empty trash"],
            timeoutSeconds: 30.0
        ) else {
            return CleanupResult(item: item, succeeded: false, freedBytes: 0, message: "osascript 실행 불가")
        }
        if result.timedOut {
            return CleanupResult(item: item, succeeded: false, freedBytes: 0, message: "휴지통 비우기 시간 초과 (Finder 권한 확인 필요)")
        }
        if result.exitCode == 0 {
            return CleanupResult(
                item: item,
                succeeded: true,
                freedBytes: item.sizeBytes,
                message: "휴지통을 비웠습니다."
            )
        }
        let msg = result.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
        return CleanupResult(
            item: item,
            succeeded: false,
            freedBytes: 0,
            message: "휴지통 비우기 실패: \(msg.isEmpty ? "권한 거부 또는 오류" : msg)"
        )
    }

    private func runDockerPrune(_ item: CleanupItem, arguments: [String]) -> CleanupResult {
        guard let dockerPath = ProcessRunner.findDockerExecutable() else {
            return CleanupResult(item: item, succeeded: false, freedBytes: 0, message: "Docker CLI를 찾을 수 없습니다.")
        }
        guard let result = ProcessRunner.run(
            executable: dockerPath,
            arguments: arguments,
            timeoutSeconds: 120.0
        ) else {
            return CleanupResult(item: item, succeeded: false, freedBytes: 0, message: "Docker 실행 실패")
        }
        if result.timedOut {
            return CleanupResult(item: item, succeeded: false, freedBytes: 0, message: "Docker 정리 시간 초과")
        }
        if result.exitCode == 0 {
            return CleanupResult(
                item: item,
                succeeded: true,
                freedBytes: item.sizeBytes,
                message: "Docker 정리 완료"
            )
        }
        let msg = result.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
        return CleanupResult(
            item: item,
            succeeded: false,
            freedBytes: 0,
            message: msg.isEmpty ? "Docker 오류" : msg
        )
    }

    func revealInFinder(path: String) {
        let url = URL(fileURLWithPath: path)
        guard fileManager.fileExists(atPath: path) else { return }
        DispatchQueue.main.async {
            NSWorkspace.shared.activateFileViewerSelecting([url])
        }
    }
}
