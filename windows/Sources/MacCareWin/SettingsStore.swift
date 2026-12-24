#if os(Windows)
import Foundation
import MacCareWinCore

/// 맥 UserDefaults 대신 %APPDATA%\MacCare 폴더에 JSON으로 저장한다.
enum SettingsStore {
    static var directory: String {
        let base = Win32.environment("APPDATA") ?? WinPath.join(Win32.userFoldersHome, "AppData\\Roaming")
        return WinPath.join(base, "MacCare")
    }

    static func read(_ name: String) -> Data? {
        FileManager.default.contents(atPath: WinPath.join(directory, name))
    }

    static func write(_ name: String, data: Data) {
        let dir = directory
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let path = WinPath.join(dir, name)
        let temp = path + ".tmp"
        if FileManager.default.createFile(atPath: temp, contents: data) {
            _ = try? FileManager.default.removeItem(atPath: path)
            _ = try? FileManager.default.moveItem(atPath: temp, toPath: path)
        }
    }
}
#endif
