#if os(Windows)
import Foundation
import WinSDK
import WinSDK.PSAPI
import WinSDK.ToolHelp
import WinSDK.WinReg

// Win32 헤더의 캐스트 매크로는 Swift로 들어오지 않아 직접 정의한다.
let MC_INVALID_HANDLE_VALUE = HANDLE(bitPattern: -1)
let MC_HKEY_CURRENT_USER = HKEY(bitPattern: Int(Int32(bitPattern: 0x8000_0001)))
let MC_HKEY_LOCAL_MACHINE = HKEY(bitPattern: Int(Int32(bitPattern: 0x8000_0002)))
let MC_HWND_TOPMOST = HWND(bitPattern: -1)
let MC_KEY_READ: DWORD = 0x0002_0019
let MC_KEY_WOW64_64KEY: DWORD = 0x0100
let MC_KEY_WOW64_32KEY: DWORD = 0x0200
let MC_ERROR_SUCCESS: LSTATUS = 0
let MC_ERROR_FILE_NOT_FOUND: LSTATUS = 2

enum Win32 {
    /// Swift 문자열을 0으로 끝나는 UTF-16 배열로.
    static func wide(_ text: String) -> [WCHAR] {
        Array(text.utf16) + [0]
    }

    /// 0으로 끝나는 UTF-16 버퍼를 Swift 문자열로.
    static func string(from buffer: [WCHAR]) -> String {
        let end = buffer.firstIndex(of: 0) ?? buffer.count
        return String(decoding: buffer[..<end], as: UTF16.self)
    }

    /// 고정 길이 WCHAR 튜플(예: szExeFile)을 문자열로.
    static func string<T>(fromTuple tuple: T) -> String {
        var copy = tuple
        return withUnsafeBytes(of: &copy) { raw in
            let units = raw.bindMemory(to: WCHAR.self)
            let end = units.firstIndex(of: 0) ?? units.count
            return String(decoding: units[..<end], as: UTF16.self)
        }
    }

    /// 문자열을 고정 길이 WCHAR 튜플(예: szTip)에 복사한다. 넘치면 자른다.
    static func copy<T>(_ text: String, into tuple: inout T) {
        withUnsafeMutableBytes(of: &tuple) { raw in
            let units = raw.bindMemory(to: WCHAR.self)
            guard units.count > 0 else { return }
            let source = Array(text.utf16.prefix(units.count - 1))
            for index in 0..<units.count {
                units[index] = index < source.count ? source[index] : 0
            }
        }
    }

    static func environment(_ name: String) -> String? {
        ProcessInfo.processInfo.environment[name].flatMap { $0.isEmpty ? nil : $0 }
    }

    static var userFoldersHome: String {
        environment("USERPROFILE") ?? NSHomeDirectory()
    }

    static var systemRoot: String {
        environment("SystemRoot") ?? "C:\\Windows"
    }

    static func loword(_ value: UInt64) -> UInt32 { UInt32(value & 0xFFFF) }
    static func loword(_ value: Int64) -> UInt32 { UInt32(UInt64(bitPattern: value) & 0xFFFF) }
}

/// 구조체 필드의 BOOL은 WindowsBool, 함수 반환은 Bool로 들어오는 차이를 한곳에서 흡수한다.
func mcIsTrue<T>(_ value: T) -> Bool {
    if let flag = value as? Bool { return flag }
    if let flag = value as? WindowsBool { return flag.boolValue }
    if let number = value as? Int32 { return number != 0 }
    return false
}

enum WinRegistry {
    /// REG_SZ / REG_EXPAND_SZ 값을 읽는다.
    static func readString(root: HKEY?, subKey: String, value: String?) -> String? {
        var size: DWORD = 0
        let flags = DWORD(RRF_RT_REG_SZ) | DWORD(RRF_RT_REG_EXPAND_SZ)
        let wideSub = Win32.wide(subKey)
        let wideValue = value.map(Win32.wide)

        func query(_ buffer: UnsafeMutableRawPointer?, _ size: inout DWORD) -> LSTATUS {
            if let wideValue {
                return RegGetValueW(root, wideSub, wideValue, flags, nil, buffer, &size)
            }
            return RegGetValueW(root, wideSub, nil, flags, nil, buffer, &size)
        }

        guard query(nil, &size) == MC_ERROR_SUCCESS, size > 0 else { return nil }
        var buffer = [WCHAR](repeating: 0, count: Int(size) / MemoryLayout<WCHAR>.size + 1)
        let status = buffer.withUnsafeMutableBytes { raw in
            query(raw.baseAddress, &size)
        }
        guard status == MC_ERROR_SUCCESS else { return nil }
        let text = Win32.string(from: buffer).trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }

    static func writeString(root: HKEY?, subKey: String, value: String, data: String) -> Bool {
        let wideData = Win32.wide(data)
        let byteCount = DWORD(wideData.count * MemoryLayout<WCHAR>.size)
        let status = wideData.withUnsafeBytes { raw in
            RegSetKeyValueW(root, Win32.wide(subKey), Win32.wide(value), DWORD(REG_SZ), raw.baseAddress, byteCount)
        }
        return status == MC_ERROR_SUCCESS
    }

    static func deleteValue(root: HKEY?, subKey: String, value: String) -> Bool {
        let status = RegDeleteKeyValueW(root, Win32.wide(subKey), Win32.wide(value))
        return status == MC_ERROR_SUCCESS || status == MC_ERROR_FILE_NOT_FOUND
    }

    /// 하위 키 이름 목록.
    static func subKeyNames(root: HKEY?, subKey: String, wow64Flag: DWORD = 0) -> [String] {
        var key: HKEY? = nil
        let access = MC_KEY_READ | wow64Flag
        guard RegOpenKeyExW(root, Win32.wide(subKey), 0, access, &key) == MC_ERROR_SUCCESS, let key else {
            return []
        }
        defer { _ = RegCloseKey(key) }

        var names: [String] = []
        var index: DWORD = 0
        while true {
            var buffer = [WCHAR](repeating: 0, count: 512)
            var length = DWORD(buffer.count)
            let status = RegEnumKeyExW(key, index, &buffer, &length, nil, nil, nil, nil)
            if status != MC_ERROR_SUCCESS { break }
            names.append(Win32.string(from: buffer))
            index += 1
            if index > 4_000 { break }
        }
        return names
    }
}
#endif
