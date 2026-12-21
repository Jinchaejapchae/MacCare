import SwiftUI
import AppKit

@main
struct MacCareApp: App {
    @StateObject private var model = AppModel()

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

        Window("MacCare", id: "dashboard") {
            DashboardView(model: model)
        }
        .defaultSize(width: 860, height: 600)
        .windowResizability(.contentMinSize)
    }

    private var menuBarSymbolName: String {
        if model.snapshot.cpu.totalPercent >= 85 || model.snapshot.memory.pressure == .critical {
            return "exclamationmark.triangle.fill"
        }
        return "speedometer"
    }
}
