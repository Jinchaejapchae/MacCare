#if os(Windows)
import Foundation
import WinSDK
import WinSDK.User
import WinSDK.WinGDI
import WinSDK.ShellAPI
import MacCareCore

/// 맥 메뉴바 항목(MenuBarExtra)의 Windows 판: 작업 표시줄 알림 영역(트레이) 아이콘.
/// - 왼쪽 클릭: 맥 팝오버처럼 작은 "빠른 보기" 창을 트레이 위에 띄운다
/// - 오른쪽 클릭: 빠른 보기 · 대시보드 · 설정 · 종료 메뉴
/// - 아이콘: 맥 메뉴바 표시 형식(CPU + RAM / CPU만 / RAM만 / 아이콘만)에 맞춰 직접 그린다
enum TrayCommand: Int {
    case quickView = 1
    case dashboard = 2
    case settings = 3
    case quit = 4
}

let MC_WM_TRAY: UINT = UINT(WM_APP) + 1
nonisolated(unsafe) private var mcTaskbarCreatedMessage: UINT = 0
nonisolated(unsafe) private var mcTrayHandlers = TrayHandlers()

struct TrayHandlers {
    var onLeftClick: (@MainActor () -> Void)?
    var onCommand: (@MainActor (TrayCommand) -> Void)?
    var onTaskbarRestart: (@MainActor () -> Void)?
}

private func mcLowWord(_ value: LPARAM) -> UInt32 {
    UInt32(truncatingIfNeeded: Int64(value) & 0xFFFF)
}

private let mcTrayWindowProc: WNDPROC = { hwnd, message, wParam, lParam in
    if message == MC_WM_TRAY {
        let event = mcLowWord(lParam)
        if event == UInt32(WM_LBUTTONUP) {
            let handler = mcTrayHandlers.onLeftClick
            Task { @MainActor in handler?() }
        } else if event == UInt32(WM_RBUTTONUP) || event == UInt32(WM_CONTEXTMENU) {
            TrayMenu.show(owner: hwnd)
        }
        return 0
    }
    if message == UINT(WM_COMMAND) {
        // 메뉴에서 고른 항목 번호는 wParam 아래 16비트에 온다.
        let id = Int(UInt64(wParam) & 0xFFFF)
        if let command = TrayCommand(rawValue: id) {
            let handler = mcTrayHandlers.onCommand
            Task { @MainActor in handler?(command) }
        }
        return 0
    }
    if mcTaskbarCreatedMessage != 0 && message == mcTaskbarCreatedMessage {
        let handler = mcTrayHandlers.onTaskbarRestart
        Task { @MainActor in handler?() }
        return 0
    }
    return DefWindowProcW(hwnd, message, wParam, lParam)
}

enum TrayMenu {
    static func show(owner: HWND?) {
        guard let menu = CreatePopupMenu() else { return }
        defer { _ = DestroyMenu(menu) }
        let entries: [(TrayCommand?, String)] = [
            (.quickView, "빠른 보기"),
            (.dashboard, "대시보드 열기"),
            (.settings, "설정"),
            (nil, ""),
            (.quit, "MacCare 종료")
        ]
        for (command, title) in entries {
            if let command {
                _ = AppendMenuW(menu, UINT(MF_STRING), UINT_PTR(command.rawValue), Win32.wide(title))
            } else {
                _ = AppendMenuW(menu, UINT(MF_SEPARATOR), 0, nil)
            }
        }
        var point = POINT()
        _ = GetCursorPos(&point)
        // 메뉴 밖을 누르면 닫히도록 먼저 창을 앞으로 가져온다 (Windows 알림 영역 메뉴 관례).
        _ = SetForegroundWindow(owner)
        // 고른 항목은 WM_COMMAND로 owner 창에 온다 (TrackPopupMenu 반환값은 Swift에서 Bool이라 번호를 못 받음).
        let flags = UINT(TPM_RIGHTBUTTON) | UINT(TPM_BOTTOMALIGN)
        _ = TrackPopupMenu(menu, flags, point.x, point.y, 0, owner, nil)
        _ = PostMessageW(owner, UINT(WM_NULL), 0, 0)
    }
}

@MainActor
final class TrayController {
    static let shared = TrayController()

    private var hwnd: HWND?
    private var currentIcon: HICON?
    private var added = false
    private var lastIconKey = ""
    private let iconID: UINT = 1

    func install(
        onLeftClick: @escaping @MainActor () -> Void,
        onCommand: @escaping @MainActor (TrayCommand) -> Void
    ) {
        guard hwnd == nil else { return }
        mcTrayHandlers.onLeftClick = onLeftClick
        mcTrayHandlers.onCommand = onCommand
        mcTrayHandlers.onTaskbarRestart = { TrayController.shared.readdAfterExplorerRestart() }
        mcTaskbarCreatedMessage = RegisterWindowMessageW(Win32.wide("TaskbarCreated"))

        let className = Win32.wide("MacCareTrayWindow")
        let instance = GetModuleHandleW(nil)
        className.withUnsafeBufferPointer { classPtr in
            var wc = WNDCLASSEXW()
            wc.cbSize = UINT(MemoryLayout<WNDCLASSEXW>.size)
            wc.lpfnWndProc = mcTrayWindowProc
            wc.hInstance = instance
            wc.lpszClassName = classPtr.baseAddress
            _ = RegisterClassExW(&wc)
            hwnd = CreateWindowExW(
                0,
                classPtr.baseAddress,
                Win32.wide("MacCare Tray"),
                0,
                0, 0, 0, 0,
                nil, nil, instance, nil
            )
        }
        addIcon()
    }

    private func readdAfterExplorerRestart() {
        added = false
        lastIconKey = ""
        addIcon()
    }

    private func baseData() -> NOTIFYICONDATAW {
        var data = NOTIFYICONDATAW()
        data.cbSize = DWORD(MemoryLayout<NOTIFYICONDATAW>.size)
        data.hWnd = hwnd
        data.uID = iconID
        return data
    }

    private func addIcon() {
        guard hwnd != nil, !added else { return }
        var data = baseData()
        data.uFlags = UINT(NIF_MESSAGE) | UINT(NIF_ICON) | UINT(NIF_TIP)
        data.uCallbackMessage = MC_WM_TRAY
        if currentIcon == nil {
            currentIcon = TrayIconRenderer.render(style: .iconOnly, cpu: 0, ram: 0, alert: false)
        }
        data.hIcon = currentIcon
        Win32.copy("MacCare", into: &data.szTip)
        added = Shell_NotifyIconW(DWORD(NIM_ADD), &data)
    }

    /// 맥 메뉴바 라벨처럼 아이콘과 툴팁을 갱신한다.
    func update(style: MenuBarDisplayStyle, cpu: Double, ram: Double, alert: Bool, tooltip: String) {
        guard hwnd != nil else { return }
        if !added { addIcon() }
        let key = "\(style.rawValue)|\(Int(cpu.rounded()))|\(Int(ram.rounded()))|\(alert)"
        var data = baseData()
        data.uFlags = UINT(NIF_TIP)
        if key != lastIconKey, let icon = TrayIconRenderer.render(style: style, cpu: cpu, ram: ram, alert: alert) {
            let old = currentIcon
            currentIcon = icon
            lastIconKey = key
            data.uFlags |= UINT(NIF_ICON)
            data.hIcon = icon
            Win32.copy(tooltip, into: &data.szTip)
            _ = Shell_NotifyIconW(DWORD(NIM_MODIFY), &data)
            if let old { _ = DestroyIcon(old) }
            return
        }
        Win32.copy(tooltip, into: &data.szTip)
        _ = Shell_NotifyIconW(DWORD(NIM_MODIFY), &data)
    }

    /// 맥 알림(UNUserNotification)에 해당하는 트레이 풍선 알림.
    func notify(title: String, body: String) {
        guard hwnd != nil, added else { return }
        var data = baseData()
        data.uFlags = UINT(NIF_INFO)
        data.dwInfoFlags = DWORD(NIIF_INFO)
        Win32.copy(title, into: &data.szInfoTitle)
        Win32.copy(body, into: &data.szInfo)
        _ = Shell_NotifyIconW(DWORD(NIM_MODIFY), &data)
    }

    func remove() {
        guard added else { return }
        var data = baseData()
        _ = Shell_NotifyIconW(DWORD(NIM_DELETE), &data)
        added = false
    }
}

/// 16~32px 트레이 아이콘을 픽셀로 직접 그린다 (GDI 글꼴 없이 3×5 숫자 글꼴 사용).
enum TrayIconRenderer {
    private struct Canvas {
        let size: Int
        var pixels: [UInt32]

        init(size: Int) {
            self.size = size
            pixels = Array(repeating: 0, count: size * size)
        }

        mutating func fill(x: Int, y: Int, width: Int, height: Int, color: UInt32) {
            guard width > 0, height > 0 else { return }
            for row in max(0, y)..<min(size, y + height) {
                for col in max(0, x)..<min(size, x + width) {
                    pixels[row * size + col] = color
                }
            }
        }
    }

    // ARGB (Windows 32bpp 아이콘은 BGRA 메모리 순서 = 0xAARRGGBB 정수)
    private static let green: UInt32 = 0xFF34C759
    private static let orange: UInt32 = 0xFFFF9500
    private static let red: UInt32 = 0xFFFF3B30
    private static let track: UInt32 = 0x66FFFFFF
    private static let frame: UInt32 = 0xFFD0D0D0

    private static func color(for percent: Double) -> UInt32 {
        if percent >= 85 { return red }
        if percent >= 65 { return orange }
        return green
    }

    private static let digits: [[UInt8]] = [
        [0b111, 0b101, 0b101, 0b101, 0b111],
        [0b010, 0b110, 0b010, 0b010, 0b111],
        [0b111, 0b001, 0b111, 0b100, 0b111],
        [0b111, 0b001, 0b111, 0b001, 0b111],
        [0b101, 0b101, 0b111, 0b001, 0b001],
        [0b111, 0b100, 0b111, 0b001, 0b111],
        [0b111, 0b100, 0b111, 0b101, 0b111],
        [0b111, 0b001, 0b010, 0b010, 0b010],
        [0b111, 0b101, 0b111, 0b101, 0b111],
        [0b111, 0b101, 0b111, 0b001, 0b111]
    ]

    private static func drawNumber(_ value: Int, on canvas: inout Canvas, color: UInt32) {
        let clamped = min(99, max(0, value))
        let text = clamped < 10 ? [clamped] : [clamped / 10, clamped % 10]
        let scale = max(1, canvas.size / 8)
        let glyphWidth = 3 * scale
        let gap = scale
        let totalWidth = text.count * glyphWidth + (text.count - 1) * gap
        var x = (canvas.size - totalWidth) / 2
        let y = (canvas.size - 5 * scale) / 2
        for digit in text {
            for (row, bits) in digits[digit].enumerated() {
                for col in 0..<3 where bits & (0b100 >> UInt8(col)) != 0 {
                    canvas.fill(x: x + col * scale, y: y + row * scale, width: scale, height: scale, color: color)
                }
            }
            x += glyphWidth + gap
        }
    }

    static func render(style: MenuBarDisplayStyle, cpu: Double, ram: Double, alert: Bool) -> HICON? {
        let size = max(16, Int(GetSystemMetrics(SM_CXSMICON)))
        var canvas = Canvas(size: size)
        let inset = max(1, size / 16)

        switch style {
        case .both:
            // 맥 "C 23% · R 61%"를 두 막대로: 왼쪽 CPU, 오른쪽 RAM
            let barWidth = (size - inset * 3) / 2
            let height = size - inset * 2
            for (index, value) in [cpu, ram].enumerated() {
                let x = inset + index * (barWidth + inset)
                canvas.fill(x: x, y: inset, width: barWidth, height: height, color: track)
                let filled = Int((Double(height) * min(100, max(0, value)) / 100).rounded())
                canvas.fill(x: x, y: inset + height - max(1, filled), width: barWidth, height: max(1, filled), color: color(for: value))
            }
        case .cpuOnly:
            drawNumber(Int(cpu.rounded()), on: &canvas, color: color(for: cpu))
        case .ramOnly:
            drawNumber(Int(ram.rounded()), on: &canvas, color: color(for: ram))
        case .iconOnly:
            // 속도계 모양: 테두리 + 사용률 바늘
            let tint = alert ? red : frame
            canvas.fill(x: inset, y: size / 2, width: size - inset * 2, height: inset, color: tint)
            canvas.fill(x: inset, y: inset * 3, width: inset, height: size / 2 - inset * 2, color: tint)
            canvas.fill(x: size - inset * 2, y: inset * 3, width: inset, height: size / 2 - inset * 2, color: tint)
            canvas.fill(x: inset * 3, y: inset * 2, width: size - inset * 6, height: inset, color: tint)
            let needle = Int(Double(size - inset * 6) * min(100, max(0, cpu)) / 100)
            canvas.fill(x: inset * 3, y: size / 2 - inset * 3, width: max(inset, needle), height: inset * 2, color: color(for: cpu))
        }

        if alert && style != .iconOnly {
            canvas.fill(x: size - inset * 4, y: 0, width: inset * 4, height: inset * 4, color: red)
        }
        return makeIcon(canvas)
    }

    private static func makeIcon(_ canvas: Canvas) -> HICON? {
        var info = BITMAPINFO()
        info.bmiHeader.biSize = DWORD(MemoryLayout<BITMAPINFOHEADER>.size)
        info.bmiHeader.biWidth = LONG(canvas.size)
        info.bmiHeader.biHeight = -LONG(canvas.size)
        info.bmiHeader.biPlanes = 1
        info.bmiHeader.biBitCount = 32
        info.bmiHeader.biCompression = DWORD(BI_RGB)

        var bits: UnsafeMutableRawPointer? = nil
        let screen = GetDC(nil)
        let colorBitmap = CreateDIBSection(screen, &info, UINT(DIB_RGB_COLORS), &bits, nil, 0)
        _ = ReleaseDC(nil, screen)
        guard let colorBitmap, let bits else { return nil }

        canvas.pixels.withUnsafeBytes { source in
            bits.copyMemory(from: source.baseAddress!, byteCount: source.count)
        }

        let maskBytes = [UInt8](repeating: 0, count: ((canvas.size + 15) / 16) * 2 * canvas.size)
        let maskBitmap = maskBytes.withUnsafeBytes { raw in
            CreateBitmap(Int32(canvas.size), Int32(canvas.size), 1, 1, raw.baseAddress)
        }

        var iconInfo = ICONINFO()
        iconInfo.fIcon = true
        iconInfo.hbmColor = colorBitmap
        iconInfo.hbmMask = maskBitmap
        let icon = CreateIconIndirect(&iconInfo)

        _ = DeleteObject(UnsafeMutableRawPointer(colorBitmap))
        if let maskBitmap { _ = DeleteObject(UnsafeMutableRawPointer(maskBitmap)) }
        return icon
    }
}
#endif
