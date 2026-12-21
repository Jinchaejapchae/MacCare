import SwiftUI
import AppKit

@MainActor
final class DashboardWindowController: NSObject, NSWindowDelegate {
    private let model: AppModel
    private var window: NSWindow?

    init(model: AppModel) {
        self.model = model
        super.init()
    }

    func show() {
        if let existing = window {
            existing.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            model.setDashboardVisible(true)
            return
        }

        let contentView = DashboardView(model: model)
        let hostingController = NSHostingController(rootView: contentView)

        let newWindow = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 880, height: 620),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        newWindow.title = "MacCare"
        newWindow.contentMinSize = NSSize(width: 780, height: 520)
        newWindow.isReleasedWhenClosed = false
        newWindow.contentViewController = hostingController
        newWindow.delegate = self
        newWindow.setFrameAutosaveName("MacCareDashboardWindow")
        if !newWindow.setFrameUsingName("MacCareDashboardWindow") {
            newWindow.center()
        }

        self.window = newWindow
        newWindow.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        model.setDashboardVisible(true)
    }

    func windowWillClose(_ notification: Notification) {
        model.setDashboardVisible(false)
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private lazy var dashboardController = DashboardWindowController(model: AppModel.shared)

    func applicationDidFinishLaunching(_ notification: Notification) {
        let model = AppModel.shared
        model.onOpenDashboard = { [weak self] in
            self?.dashboardController.show()
        }
        // 메뉴바 전용 앱(LSUIElement)이라도 첫 실행 시 창을 열어 노치에 가려져 반응이 없는 것처럼 보이지 않게 한다.
        Task { @MainActor [weak self] in
            self?.dashboardController.show()
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        dashboardController.show()
        return true
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        // 창을 닫아도 상단 메뉴바 모니터링은 계속 유지한다.
        false
    }
}

@main
struct MacCareApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @ObservedObject private var model = AppModel.shared

    var body: some Scene {
        MenuBarExtra {
            MenuBarView(model: model)
        } label: {
            if model.menuBarLabel.isEmpty {
                Image(systemName: menuBarSymbolName)
            } else {
                Label {
                    Text(model.menuBarLabel)
                        .font(.system(size: 11, weight: .medium).monospacedDigit())
                } icon: {
                    Image(systemName: menuBarSymbolName)
                }
                .labelStyle(.titleAndIcon)
            }
        }
        .menuBarExtraStyle(.window)
    }

    private var menuBarSymbolName: String {
        if model.snapshot.cpu.totalPercent >= 85 || model.snapshot.memory.pressure == .critical {
            return "exclamationmark.triangle.fill"
        }
        return "speedometer"
    }
}
