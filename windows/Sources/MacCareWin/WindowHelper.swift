#if os(Windows)
import Foundation
import WinSDK
import WinSDK.User
import MacCareWinCore

/// SwiftCrossUI가 만든 창(HWND)을 찾아, 맥 팝오버처럼 동작하게 다듬는다.
/// - 작업 표시줄에 안 보이게, 항상 위에, 다른 곳을 누르면 숨김, 닫기 버튼은 숨김으로
nonisolated(unsafe) private var mcPopoverOriginalProc: Int = 0
nonisolated(unsafe) private var mcPopoverHiddenAt: UInt64 = 0

private let WM_MC_HIDE_POPOVER: UINT = UINT(WM_APP) + 2

private let mcPopoverWindowProc: WNDPROC = { hwnd, message, wParam, lParam in
    if message == UINT(WM_ACTIVATE) && (UInt64(wParam) & 0xFFFF) == UInt64(WA_INACTIVE) {
        // 포커스를 잃으면 맥 팝오버처럼 닫는다 (메시지 처리 뒤에 숨기도록 한 번 미룸).
        _ = PostMessageW(hwnd, WM_MC_HIDE_POPOVER, 0, 0)
    } else if message == WM_MC_HIDE_POPOVER {
        _ = ShowWindow(hwnd, SW_HIDE)
        mcPopoverHiddenAt = GetTickCount64()
        return 0
    } else if message == UINT(WM_CLOSE) {
        // 닫으면 앱이 끝나지 않도록 숨기기만 한다 (맥 메뉴바 앱처럼 계속 상주).
        _ = ShowWindow(hwnd, SW_HIDE)
        mcPopoverHiddenAt = GetTickCount64()
        return 0
    }
    let original = unsafeBitCast(mcPopoverOriginalProc, to: WNDPROC.self)
    return CallWindowProcW(original, hwnd, message, wParam, lParam)
}

@MainActor
enum WindowHelper {
    static let popoverTitle = "MacCare 빠른 보기"
    static let dashboardTitle = "MacCare"

    private static var popoverHWND: HWND?

    /// 이 프로세스의 최상위 창 중 제목이 같은 것.
    static func findOwnWindow(title: String) -> HWND? {
        final class Search {
            let title: String
            let pid: DWORD
            var found: HWND?
            init(title: String, pid: DWORD) {
                self.title = title
                self.pid = pid
            }
        }
        let search = Search(title: title, pid: GetCurrentProcessId())
        let pointer = Unmanaged.passUnretained(search).toOpaque()
        _ = EnumWindows({ hwnd, lParam in
            guard let hwnd, let raw = UnsafeMutableRawPointer(bitPattern: Int(lParam)) else { return true }
            let search = Unmanaged<Search>.fromOpaque(raw).takeUnretainedValue()
            var owner: DWORD = 0
            _ = GetWindowThreadProcessId(hwnd, &owner)
            guard owner == search.pid else { return true }
            var buffer = [WCHAR](repeating: 0, count: 256)
            let length = GetWindowTextW(hwnd, &buffer, Int32(buffer.count))
            if length > 0 && Win32.string(from: buffer) == search.title {
                search.found = hwnd
                return false
            }
            return true
        }, LPARAM(Int(bitPattern: pointer)))
        withExtendedLifetime(search) {}
        return search.found
    }

    /// 빠른 보기 창을 팝오버처럼 바꾼다. 처음 한 번만.
    @discardableResult
    static func preparePopover() -> Bool {
        if popoverHWND != nil { return true }
        guard let hwnd = findOwnWindow(title: popoverTitle) else { return false }
        popoverHWND = hwnd

        let GWL_EXSTYLE_INDEX: Int32 = -20
        let GWLP_WNDPROC_INDEX: Int32 = -4
        var exStyle = GetWindowLongPtrW(hwnd, GWL_EXSTYLE_INDEX)
        exStyle |= LONG_PTR(WS_EX_TOOLWINDOW)
        exStyle &= ~LONG_PTR(WS_EX_APPWINDOW)
        _ = SetWindowLongPtrW(hwnd, GWL_EXSTYLE_INDEX, exStyle)

        let newProc = unsafeBitCast(mcPopoverWindowProc, to: Int.self)
        let old = SetWindowLongPtrW(hwnd, GWLP_WNDPROC_INDEX, LONG_PTR(newProc))
        mcPopoverOriginalProc = Int(old)
        _ = ShowWindow(hwnd, SW_HIDE)
        return true
    }

    /// 트레이 아이콘 위(작업 영역 오른쪽 아래)에 빠른 보기 창을 띄우거나 숨긴다.
    static func togglePopover() {
        if popoverHWND == nil { _ = preparePopover() }
        guard let hwnd = popoverHWND else { return }

        if IsWindowVisible(hwnd) {
            _ = ShowWindow(hwnd, SW_HIDE)
            return
        }
        // 트레이를 누르는 순간 포커스를 잃어 막 숨겨진 경우엔 다시 띄우지 않는다 (토글 동작).
        if GetTickCount64() - mcPopoverHiddenAt < 300 {
            return
        }
        showPopover(hwnd)
    }

    static func showPopoverIfReady() {
        if popoverHWND == nil { _ = preparePopover() }
        guard let hwnd = popoverHWND else { return }
        showPopover(hwnd)
    }

    private static func showPopover(_ hwnd: HWND) {
        var rect = RECT()
        _ = GetWindowRect(hwnd, &rect)
        let width = rect.right - rect.left
        let height = rect.bottom - rect.top

        var work = RECT()
        _ = SystemParametersInfoW(UINT(SPI_GETWORKAREA), 0, &work, 0)
        var cursor = POINT()
        _ = GetCursorPos(&cursor)

        let margin: Int32 = 12
        var x = min(cursor.x - width / 2, work.right - width - margin)
        x = max(work.left + margin, x)
        let y: Int32
        if cursor.y > (work.top + work.bottom) / 2 {
            y = work.bottom - height - margin   // 작업 표시줄이 아래 (기본)
        } else {
            y = work.top + margin                // 작업 표시줄이 위
        }

        let flags = UINT(SWP_NOSIZE) | UINT(SWP_SHOWWINDOW)
        _ = SetWindowPos(hwnd, MC_HWND_TOPMOST, x, y, 0, 0, flags)
        _ = SetForegroundWindow(hwnd)
    }

    static func bringToFront(title: String) {
        guard let hwnd = findOwnWindow(title: title) else { return }
        if IsIconic(hwnd) { _ = ShowWindow(hwnd, SW_RESTORE) }
        _ = ShowWindow(hwnd, SW_SHOW)
        _ = SetForegroundWindow(hwnd)
    }

    static func isVisible(title: String) -> Bool {
        guard let hwnd = findOwnWindow(title: title) else { return false }
        return IsWindowVisible(hwnd) && !IsIconic(hwnd)
    }

    static var popoverIsVisible: Bool {
        guard let hwnd = popoverHWND else { return false }
        return IsWindowVisible(hwnd)
    }
}

/// 맥 "로그인 시 자동 실행"(SMAppService)의 Windows 판: 사용자 Run 레지스트리 값.
enum LaunchAtLogin {
    private static let runKey = "Software\\Microsoft\\Windows\\CurrentVersion\\Run"
    private static let valueName = "MacCare"

    static var executablePath: String {
        var buffer = [WCHAR](repeating: 0, count: 2_048)
        let length = GetModuleFileNameW(nil, &buffer, DWORD(buffer.count))
        guard length > 0 else { return "" }
        return Win32.string(from: buffer)
    }

    static var isEnabled: Bool {
        guard let value = WinRegistry.readString(root: MC_HKEY_CURRENT_USER, subKey: runKey, value: valueName) else {
            return false
        }
        return WinPath.key(value) == WinPath.key(executablePath)
    }

    static func set(_ enabled: Bool) -> Bool {
        if enabled {
            let path = executablePath
            guard !path.isEmpty else { return false }
            return WinRegistry.writeString(root: MC_HKEY_CURRENT_USER, subKey: runKey, value: valueName, data: "\"\(path)\"")
        }
        return WinRegistry.deleteValue(root: MC_HKEY_CURRENT_USER, subKey: runKey, value: valueName)
    }
}
#endif
