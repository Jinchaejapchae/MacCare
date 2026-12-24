#if os(Windows)
import Foundation
import WinSDK
import WinSDK.User
import WinSDK.Shell
import WinSDK.ShellAPI
import MacCareCore
import MacCareWinCore

/// 맥 `ActionService`의 Windows 판.
/// - 정상 종료: 그 프로세스의 창에 닫기(WM_CLOSE) 요청 → 앱이 저장 여부를 물을 수 있다 (맥 SIGTERM에 해당)
/// - 강제 종료: TerminateProcess (맥 SIGKILL에 해당)
/// - 정리: 휴지통 이동(SHFileOperation + 되돌리기 허용), 휴지통 비우기는 별도 확인 후 SHEmptyRecycleBin
final class ActionService: @unchecked Sendable {
    private let fileManager = FileManager.default

    func terminateProcess(_ item: ProcessItem, force: Bool = false) -> (Bool, String) {
        let pid = UInt32(bitPattern: item.pid)
        if WinCleanupSafety.isProtectedProcess(pid: pid, exeName: item.displayName, selfPID: GetCurrentProcessId()) {
            return (false, "보호된 시스템 프로세스(\(item.displayName))는 종료할 수 없습니다.")
        }

        if force {
            guard let handle = OpenProcess(DWORD(PROCESS_TERMINATE), false, pid) else {
                return (false, "종료 실패 (PID \(item.pid)): 권한이 없습니다. 관리자 권한 프로세스일 수 있습니다.")
            }
            defer { _ = CloseHandle(handle) }
            if TerminateProcess(handle, 1) {
                return (true, "\(item.displayName) (PID \(item.pid)) 강제 종료 완료")
            }
            return (false, "종료 실패 (PID \(item.pid)): 오류 코드 \(GetLastError())")
        }

        let closed = WindowCloser.requestClose(processID: pid)
        if closed > 0 {
            return (true, "\(item.displayName) (PID \(item.pid)) 정상 종료 요청 완료 (창 \(closed)개)")
        }
        return (false, "\(item.displayName)는 닫을 창이 없는 백그라운드 프로세스입니다. 필요하면 강제 종료를 사용하세요.")
    }

    func executeCleanup(items: [CleanupItem], homeDirectory: String) -> [CleanupResult] {
        items.map { executeSingle($0, homeDirectory: homeDirectory) }
    }

    private func executeSingle(_ item: CleanupItem, homeDirectory: String) -> CleanupResult {
        switch item.action {
        case .trashPath:
            return trashItem(item, homeDirectory: homeDirectory)
        case .emptyTrash:
            return emptyRecycleBin(item)
        case .dockerPruneBuilder:
            return runDockerPrune(item, arguments: ["builder", "prune", "-f"])
        case .dockerPruneImages:
            return runDockerPrune(item, arguments: ["image", "prune", "-a", "-f"])
        case .revealOnly:
            return CleanupResult(item: item, succeeded: true, freedBytes: 0, message: "탐색기에서 확인하세요.")
        }
    }

    private func trashItem(_ item: CleanupItem, homeDirectory: String) -> CleanupResult {
        let resolved = URL(fileURLWithPath: item.path).resolvingSymlinksInPath().path
        let validation = WinCleanupSafety.validateTrashTarget(
            path: item.path,
            homeDirectory: homeDirectory,
            resolvedPath: resolved.isEmpty ? nil : resolved
        )
        guard validation.isAllowed else {
            return CleanupResult(item: item, succeeded: false, freedBytes: 0, message: "안전 차단: \(validation.reason)")
        }

        let path = WinPath.normalize(item.path)
        guard fileManager.fileExists(atPath: path) else {
            return CleanupResult(item: item, succeeded: false, freedBytes: 0, message: "이미 삭제되었거나 존재하지 않습니다.")
        }

        // SHFileOperation은 두 번 0으로 끝나는 경로 목록을 받는다.
        var from = Array(path.utf16) + [0, 0]
        let flags = UInt16(FOF_ALLOWUNDO) | UInt16(FOF_NOCONFIRMATION) | UInt16(FOF_WANTNUKEWARNING) | UInt16(FOF_SILENT)
        let result: Int32 = from.withUnsafeMutableBufferPointer { buffer in
            var operation = SHFILEOPSTRUCTW()
            operation.hwnd = nil
            operation.wFunc = UINT(FO_DELETE)
            operation.pFrom = UnsafePointer(buffer.baseAddress)
            operation.pTo = nil
            operation.fFlags = FILEOP_FLAGS(flags)
            let code = SHFileOperationW(&operation)
            if code == 0 && mcIsTrue(operation.fAnyOperationsAborted) {
                return -1
            }
            return code
        }

        if result == 0 {
            if fileManager.fileExists(atPath: path) {
                return CleanupResult(item: item, succeeded: false, freedBytes: 0, message: "일부 파일이 사용 중이라 남았습니다.")
            }
            return CleanupResult(item: item, succeeded: true, freedBytes: item.sizeBytes, message: "휴지통으로 이동됨")
        }
        if result == -1 {
            return CleanupResult(item: item, succeeded: false, freedBytes: 0, message: "취소됨 (휴지통에 넣을 수 없어 영구 삭제 경고가 떴습니다)")
        }
        return CleanupResult(item: item, succeeded: false, freedBytes: 0, message: "이동 실패: 오류 코드 \(result) (사용 중인 파일일 수 있습니다)")
    }

    private func emptyRecycleBin(_ item: CleanupItem) -> CleanupResult {
        let flags = DWORD(SHERB_NOCONFIRMATION) | DWORD(SHERB_NOPROGRESSUI) | DWORD(SHERB_NOSOUND)
        let hr = SHEmptyRecycleBinW(nil, nil, flags)
        if hr == S_OK {
            return CleanupResult(item: item, succeeded: true, freedBytes: item.sizeBytes, message: "휴지통을 비웠습니다.")
        }
        return CleanupResult(item: item, succeeded: false, freedBytes: 0, message: "휴지통 비우기 실패 (HRESULT \(String(UInt32(bitPattern: hr), radix: 16)))")
    }

    private func runDockerPrune(_ item: CleanupItem, arguments: [String]) -> CleanupResult {
        guard let dockerPath = ProcessRunner.findDockerExecutable() else {
            return CleanupResult(item: item, succeeded: false, freedBytes: 0, message: "Docker CLI를 찾을 수 없습니다.")
        }
        guard let result = ProcessRunner.run(executable: dockerPath, arguments: arguments, timeoutSeconds: 120.0) else {
            return CleanupResult(item: item, succeeded: false, freedBytes: 0, message: "Docker 실행 실패")
        }
        if result.timedOut {
            return CleanupResult(item: item, succeeded: false, freedBytes: 0, message: "Docker 정리 시간 초과")
        }
        if result.exitCode == 0 {
            return CleanupResult(item: item, succeeded: true, freedBytes: item.sizeBytes, message: "Docker 정리 완료")
        }
        let msg = result.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
        return CleanupResult(item: item, succeeded: false, freedBytes: 0, message: msg.isEmpty ? "Docker 오류" : msg)
    }

    /// 탐색기에서 해당 항목을 선택한 채로 연다 (맥 "Finder에서 열기").
    func revealInExplorer(path: String) {
        let normalized = WinPath.normalize(path)
        guard fileManager.fileExists(atPath: normalized) else { return }
        let explorer = WinPath.join(Win32.systemRoot, "explorer.exe")
        let arguments = Win32.wide("/select,\"\(normalized)\"")
        _ = ShellExecuteW(nil, Win32.wide("open"), Win32.wide(explorer), arguments, nil, Int32(SW_SHOWNORMAL))
    }

    /// 휴지통(모든 드라이브) 크기.
    static func recycleBinSize() -> UInt64 {
        var info = SHQUERYRBINFO()
        info.cbSize = DWORD(MemoryLayout<SHQUERYRBINFO>.size)
        guard SHQueryRecycleBinW(nil, &info) == S_OK else { return 0 }
        return UInt64(max(0, info.i64Size))
    }
}

/// 특정 프로세스의 보이는 최상위 창에 WM_CLOSE를 보낸다.
enum WindowCloser {
    private final class State {
        let processID: DWORD
        var windows: [HWND] = []
        init(processID: DWORD) { self.processID = processID }
    }

    static func requestClose(processID: DWORD) -> Int {
        let state = State(processID: processID)
        let pointer = Unmanaged.passUnretained(state).toOpaque()
        _ = EnumWindows({ hwnd, lParam in
            guard let hwnd, let raw = UnsafeMutableRawPointer(bitPattern: Int(lParam)) else { return true }
            let state = Unmanaged<State>.fromOpaque(raw).takeUnretainedValue()
            var owner: DWORD = 0
            _ = GetWindowThreadProcessId(hwnd, &owner)
            if owner == state.processID && IsWindowVisible(hwnd) && GetWindow(hwnd, UINT(GW_OWNER)) == nil {
                state.windows.append(hwnd)
            }
            return true
        }, LPARAM(Int(bitPattern: pointer)))

        for hwnd in state.windows {
            _ = PostMessageW(hwnd, UINT(WM_CLOSE), 0, 0)
        }
        withExtendedLifetime(state) {}
        return state.windows.count
    }
}
#endif
