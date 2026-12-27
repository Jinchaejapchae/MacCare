#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"

INSTALL_APP=1
CREATE_DESKTOP_SHORTCUT=1
LAUNCH_AFTER_INSTALL=1

while [ $# -gt 0 ]; do
  case "$1" in
    --no-install) INSTALL_APP=0; CREATE_DESKTOP_SHORTCUT=0; LAUNCH_AFTER_INSTALL=0; shift ;;
    --skip-desktop) CREATE_DESKTOP_SHORTCUT=0; shift ;;
    --skip-launch) LAUNCH_AFTER_INSTALL=0; shift ;;
    -h|--help)
      echo "Usage: $0 [--no-install] [--skip-desktop] [--skip-launch]"
      exit 0
      ;;
    *) echo "Unknown option: $1" >&2; exit 1 ;;
  esac
done

if [ "$(uname -s)" != "Darwin" ]; then
  echo "[오류] build-app.sh는 macOS에서만 실행할 수 있습니다." >&2
  exit 1
fi

if ! command -v swift >/dev/null 2>&1; then
  echo "[오류] Swift 도구가 없습니다. Xcode Command Line Tools를 먼저 설치하세요:" >&2
  echo "  xcode-select --install" >&2
  exit 1
fi

echo "=== 1/4. MacCare Release 빌드 ==="
swift build --package-path "$REPO_ROOT" -c release

BIN_PATH="$(swift build --package-path "$REPO_ROOT" -c release --show-bin-path)/MacCare"
if [ ! -x "$BIN_PATH" ]; then
  echo "[오류] 빌드된 실행 파일을 찾을 수 없습니다: $BIN_PATH" >&2
  exit 1
fi

echo "=== 2/4. MacCare.app 번들 생성 ==="
DIST_DIR="$REPO_ROOT/dist"
APP_BUNDLE="$DIST_DIR/MacCare.app"
rm -rf "$APP_BUNDLE"
mkdir -p "$APP_BUNDLE/Contents/MacOS" "$APP_BUNDLE/Contents/Resources"

cp "$BIN_PATH" "$APP_BUNDLE/Contents/MacOS/MacCare"
chmod +x "$APP_BUNDLE/Contents/MacOS/MacCare"
cp "$REPO_ROOT/Sources/MacCareApp/Info.plist" "$APP_BUNDLE/Contents/Info.plist"
if [ -f "$REPO_ROOT/assets/AppIcon.icns" ]; then
  cp "$REPO_ROOT/assets/AppIcon.icns" "$APP_BUNDLE/Contents/Resources/AppIcon.icns"
fi

if command -v codesign >/dev/null 2>&1; then
  codesign --force --deep --sign - "$APP_BUNDLE"
fi

echo "빌드 완료: $APP_BUNDLE"

if [ "$INSTALL_APP" -eq 0 ]; then
  exit 0
fi

echo "=== 3/4. 응용 프로그램 폴더 설치 ==="
DEST_DIR="/Applications"
if [ ! -w "$DEST_DIR" ]; then
  DEST_DIR="$HOME/Applications"
  mkdir -p "$DEST_DIR"
fi
DEST_APP="$DEST_DIR/MacCare.app"

if pgrep -x MacCare >/dev/null 2>&1; then
  pkill -x MacCare || true
  sleep 0.6
fi

rm -rf "$DEST_APP"
cp -R "$APP_BUNDLE" "$DEST_APP"
touch "$DEST_APP"
echo "설치 완료: $DEST_APP"

if [ "$CREATE_DESKTOP_SHORTCUT" -eq 1 ]; then
  DESKTOP_LINK="$HOME/Desktop/MacCare.app"
  if [ -L "$DESKTOP_LINK" ]; then
    rm -f "$DESKTOP_LINK"
    ln -s "$DEST_APP" "$DESKTOP_LINK"
    echo "바탕화면 바로가기 갱신: $DESKTOP_LINK"
  elif [ ! -e "$DESKTOP_LINK" ]; then
    ln -s "$DEST_APP" "$DESKTOP_LINK"
    echo "바탕화면 바로가기 생성: $DESKTOP_LINK"
  else
    echo "[안내] $DESKTOP_LINK 경로에 이미 다른 항목이 있어 덮어쓰지 않았습니다."
  fi
fi

if [ "$LAUNCH_AFTER_INSTALL" -eq 1 ]; then
  echo "=== 4/4. MacCare 실행 ==="
  open "$DEST_APP"
  echo "완료! 상단 메뉴바에서 MacCare 아이콘을 확인하세요."
fi
