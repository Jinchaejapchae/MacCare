#if os(Windows)
import Foundation
import SwiftCrossUI
import DefaultBackend
import MacCareCore

/// 맥 `MacCareApp`(MenuBarExtra + 대시보드 창)의 Windows 판.
/// - 알림 영역(트레이) 아이콘 + 빠른 보기 창 = 맥 메뉴바 팝오버
/// - "MacCare" 창 = 맥 대시보드 (첫 실행 때 맥처럼 바로 연다)
@main
struct MacCareWinApp: App {
    @State var model = AppModel.shared

    var body: some Scene {
        Window(WindowHelper.popoverTitle, id: "popover") {
            PopoverHost(model: model)
        }
        .defaultSize(width: 384, height: 640)
        .windowResizability(.contentSize)
        .defaultLaunchBehavior(.presented)

        Window(WindowHelper.dashboardTitle, id: "dashboard") {
            DashboardView(model: model)
        }
        .defaultSize(width: 880, height: 620)
        .defaultLaunchBehavior(.presented)
    }
}

/// 빠른 보기 창. 앱이 살아 있는 동안 숨겨 두고 다시 보이는 상주 창이라 여기서 트레이를 설치한다.
struct PopoverHost: View {
    var model: AppModel
    @Environment(\.openWindow) var openWindow

    var body: some View {
        PopoverView(model: model, onOpenDashboard: { tab in
            openDashboard(tab)
        })
        .onAppear {
            setUpOnce()
            model.refreshNow(includeProcesses: true)
        }
    }

    private func openDashboard(_ tab: DashboardTab) {
        model.openDashboard(tab: tab)
    }

    private func setUpOnce() {
        guard !model.trayInstalled else { return }
        model.trayInstalled = true

        let open = openWindow
        model.onOpenDashboard = {
            open(id: "dashboard")
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 150_000_000)
                WindowHelper.bringToFront(title: WindowHelper.dashboardTitle)
            }
        }

        TrayController.shared.install(
            onLeftClick: {
                WindowHelper.togglePopover()
                AppModel.shared.refreshNow(includeProcesses: true)
            },
            onCommand: { command in
                let model = AppModel.shared
                switch command {
                case .quickView:
                    WindowHelper.showPopoverIfReady()
                    model.refreshNow(includeProcesses: true)
                case .dashboard:
                    model.openDashboard(tab: .overview)
                case .settings:
                    model.openDashboard(tab: .settings)
                case .quit:
                    model.quitApp()
                }
            }
        )
        model.updateTray()

        // 창이 만들어진 뒤 팝오버 모양(작업 표시줄 숨김·포커스 잃으면 숨김)으로 바꾼다.
        Task { @MainActor in
            for _ in 0..<20 {
                if WindowHelper.preparePopover() { break }
                try? await Task.sleep(nanoseconds: 150_000_000)
            }
        }
    }
}
#endif

#if !os(Windows)
// 이 패키지의 앱은 Windows 전용이다. 다른 OS에서는 MacCareWinCore와 테스트만 빌드한다.
@main
enum MacCareWinUnsupported {
    static func main() {
        print("MacCare for Windows는 Windows에서만 실행됩니다. macOS에서는 저장소 루트의 MacCare 앱을 쓰세요.")
    }
}
#endif
