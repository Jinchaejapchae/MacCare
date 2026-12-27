#!/usr/bin/env python3
"""Static sanity checker for MacCare Swift sources when running outside macOS."""
from __future__ import annotations

import pathlib
import plistlib
import re
import sys

ROOT = pathlib.Path(__file__).resolve().parent.parent


def check_balanced_delimiters(path: pathlib.Path, text: str) -> list[str]:
    errors: list[str] = []
    stack: list[tuple[str, int]] = []
    pairs = {"{": "}", "(": ")", "[": "]"}
    closing = {v: k for k, v in pairs.items()}

    i = 0
    line = 1
    n = len(text)
    in_line_comment = False
    in_block_comment = 0
    in_string = False
    in_multiline_string = False

    while i < n:
        ch = text[i]
        nxt = text[i + 1] if i + 1 < n else ""
        tri = text[i : i + 3]

        if ch == "\n":
            line += 1
            in_line_comment = False
            i += 1
            continue

        if in_line_comment:
            i += 1
            continue

        if in_block_comment:
            if ch == "/" and nxt == "*":
                in_block_comment += 1
                i += 2
                continue
            if ch == "*" and nxt == "/":
                in_block_comment -= 1
                i += 2
                continue
            i += 1
            continue

        if in_multiline_string:
            if tri == '"""':
                in_multiline_string = False
                i += 3
                continue
            if ch == "\\" and i + 1 < n:
                if nxt == "\n":
                    line += 1
                i += 2
                continue
            i += 1
            continue

        if in_string:
            if ch == "\\" and i + 1 < n:
                i += 2
                continue
            if ch == '"':
                in_string = False
            i += 1
            continue

        if ch == "/" and nxt == "/":
            in_line_comment = True
            i += 2
            continue
        if ch == "/" and nxt == "*":
            in_block_comment = 1
            i += 2
            continue
        if tri == '"""':
            in_multiline_string = True
            i += 3
            continue
        if ch == '"':
            in_string = True
            i += 1
            continue

        if ch in pairs:
            stack.append((ch, line))
        elif ch in closing:
            if not stack or stack[-1][0] != closing[ch]:
                errors.append(f"{path.relative_to(ROOT)}:{line}: unmatched '{ch}'")
                return errors
            stack.pop()
        i += 1

    if in_string or in_multiline_string:
        errors.append(f"{path.relative_to(ROOT)}: unterminated string literal")
    if in_block_comment:
        errors.append(f"{path.relative_to(ROOT)}: unterminated block comment")
    for opener, open_line in stack:
        errors.append(f"{path.relative_to(ROOT)}:{open_line}: unclosed '{opener}'")
    return errors


def main() -> int:
    errors: list[str] = []
    swift_files = sorted(ROOT.rglob("*.swift"))
    if not swift_files:
        print("FAIL: no Swift files found")
        return 1

    banned_symbols = {
        "gauge.with.dots.needle.33percent": "macOS 14+ SF Symbol; use 'speedometer' for macOS 13+",
    }

    for path in swift_files:
        text = path.read_text(encoding="utf-8")
        errors.extend(check_balanced_delimiters(path, text))
        code_only = re.sub(r"//.*", "", text)
        # windows/는 SwiftUI가 아닌 SwiftCrossUI를 쓰며, 그쪽 @State는 매크로가 아닌 일반 property wrapper라 예외
        is_windows = path.relative_to(ROOT).parts[0] == "windows"
        if not is_windows and re.search(r"@State\b", code_only):
            errors.append(f"{path.relative_to(ROOT)}: avoid @State (macOS 27 CommandLineTools lacks SwiftUIMacros plugin); use @Published on ObservableObject")
        for sym, reason in banned_symbols.items():
            if sym in text:
                errors.append(f"{path.relative_to(ROOT)}: forbidden symbol '{sym}' ({reason})")

    # Check MacCareCore stays platform-independent (Foundation only)
    core_dir = ROOT / "Sources" / "MacCareCore"
    for path in sorted(core_dir.glob("*.swift")):
        text = path.read_text(encoding="utf-8")
        imports = re.findall(r"^import\s+(\w+)", text, flags=re.MULTILINE)
        for mod in imports:
            if mod != "Foundation":
                errors.append(f"{path.relative_to(ROOT)}: MacCareCore should only import Foundation (got {mod})")

    # Validate Info.plist
    plist_path = ROOT / "Sources" / "MacCareApp" / "Info.plist"
    try:
        with plist_path.open("rb") as f:
            plist = plistlib.load(f)
        for key in ("CFBundleExecutable", "CFBundleIconFile", "CFBundleIdentifier", "LSMinimumSystemVersion", "LSUIElement"):
            if key not in plist:
                errors.append(f"Info.plist missing required key: {key}")
    except Exception as exc:
        errors.append(f"Info.plist parse error: {exc}")

    # Validate icon assets (macOS .icns, Windows .ico, master PNG)
    icon_checks = [
        (ROOT / "assets" / "AppIcon.icns", b"icns"),
        (ROOT / "assets" / "MacCare.ico", b"\x00\x00\x01\x00"),
        (ROOT / "assets" / "AppIcon-1024.png", b"\x89PNG"),
    ]
    for icon_path, magic in icon_checks:
        if not icon_path.is_file():
            errors.append(f"Missing icon asset: {icon_path.relative_to(ROOT)}")
        else:
            head = icon_path.read_bytes()[: len(magic)]
            if head != magic:
                errors.append(f"Invalid header in {icon_path.relative_to(ROOT)}")

    # Validate Package.swift exists and references expected targets
    pkg_text = (ROOT / "Package.swift").read_text(encoding="utf-8")
    for target in ("MacCareCore", "MacCareApp", "MacCareCoreTests"):
        if target not in pkg_text:
            errors.append(f"Package.swift missing target reference: {target}")

    if errors:
        for err in errors:
            print(f"FAIL: {err}")
        return 1

    print(f"OK: checked {len(swift_files)} Swift files, Info.plist, and Package.swift (static only; not swiftc)")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
