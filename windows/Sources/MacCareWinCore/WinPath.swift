import Foundation

/// Windows 경로 문자열을 다루는 순수 함수 모음. 어느 OS에서나 같은 결과를 내도록
/// Foundation의 경로 API 대신 직접 구현한다 (테스트를 리눅스·맥에서도 돌리기 위해).
public enum WinPath {
    /// 구분자를 `\`로 통일하고, `.`·`..`를 풀고, 끝의 `\`를 지운다.
    /// 드라이브 루트(`C:\`)는 그대로 둔다. UNC(`\\server\share`)는 앞의 `\\`를 유지한다.
    public static func normalize(_ raw: String) -> String {
        var path = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if path.hasPrefix("\"") && path.hasSuffix("\"") && path.count >= 2 {
            path = String(path.dropFirst().dropLast())
        }
        path = path.replacingOccurrences(of: "/", with: "\\")
        // Foundation URL.path가 Windows에서 "/C:/..." 형태로 줄 때가 있어 앞의 구분자를 지운다.
        if path.count >= 3, path.hasPrefix("\\"), !path.hasPrefix("\\\\") {
            let chars = Array(path)
            if chars[1].isLetter && chars[2] == ":" {
                path.removeFirst()
            }
        }
        guard !path.isEmpty else { return "" }

        var prefix = ""
        var rest = Substring(path)
        if path.hasPrefix("\\\\") {
            prefix = "\\\\"
            rest = rest.dropFirst(2)
        } else if path.count >= 2, path[path.index(after: path.startIndex)] == ":" {
            let drive = String(path.prefix(1)).uppercased()
            prefix = drive + ":\\"
            rest = rest.dropFirst(2)
        } else if path.hasPrefix("\\") {
            prefix = "\\"
            rest = rest.dropFirst()
        }

        var parts: [String] = []
        for component in rest.split(separator: "\\", omittingEmptySubsequences: true) {
            let piece = String(component)
            if piece == "." { continue }
            if piece == ".." {
                if !parts.isEmpty { parts.removeLast() }
                continue
            }
            parts.append(piece)
        }
        return prefix + parts.joined(separator: "\\")
    }

    /// 대소문자를 무시하고 비교하기 위한 키.
    public static func key(_ path: String) -> String {
        normalize(path).lowercased()
    }

    public static func join(_ base: String, _ relative: String) -> String {
        let cleanRelative = relative.replacingOccurrences(of: "/", with: "\\")
        if base.hasSuffix("\\") {
            return normalize(base + cleanRelative)
        }
        return normalize(base + "\\" + cleanRelative)
    }

    public static func lastComponent(_ path: String) -> String {
        let normalized = normalize(path)
        if let range = normalized.range(of: "\\", options: .backwards) {
            return String(normalized[range.upperBound...])
        }
        return normalized
    }

    public static func parent(_ path: String) -> String {
        let normalized = normalize(path)
        guard let range = normalized.range(of: "\\", options: .backwards) else {
            return normalized
        }
        let head = String(normalized[..<range.lowerBound])
        if head.count == 2 && head.hasSuffix(":") {
            return head + "\\"
        }
        return head
    }

    public static func fileExtension(_ name: String) -> String {
        let last = lastComponent(name)
        guard let dot = last.range(of: ".", options: .backwards), dot.lowerBound != last.startIndex else {
            return ""
        }
        return String(last[dot.upperBound...]).lowercased()
    }

    /// `child`가 `parent` 아래에 있는지 (같은 경로는 false).
    public static func isStrictlyInside(_ child: String, parent: String) -> Bool {
        let c = key(child)
        var p = key(parent)
        if !p.hasSuffix("\\") { p += "\\" }
        return c.hasPrefix(p) && c.count > p.count
    }

    /// `parent` 기준 상대 경로 구성요소. 바깥이면 nil.
    public static func relativeComponents(of child: String, under parent: String) -> [String]? {
        guard isStrictlyInside(child, parent: parent) else { return nil }
        let normalizedChild = normalize(child)
        var normalizedParent = normalize(parent)
        if !normalizedParent.hasSuffix("\\") { normalizedParent += "\\" }
        let relative = normalizedChild.dropFirst(normalizedParent.count)
        return relative.split(separator: "\\").map(String.init)
    }

    /// 홈 폴더를 `~`로 줄여 보여 준다.
    public static func shortPath(_ path: String, homeDirectory: String) -> String {
        let normalized = normalize(path)
        let home = normalize(homeDirectory)
        if key(normalized) == key(home) {
            return "~"
        }
        if let parts = relativeComponents(of: normalized, under: home) {
            return "~\\" + parts.joined(separator: "\\")
        }
        return normalized
    }
}
