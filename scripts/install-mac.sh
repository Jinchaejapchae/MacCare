#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"

DO_UPDATE=0
PASS_ARGS=()

while [ $# -gt 0 ]; do
  case "$1" in
    --update) DO_UPDATE=1; shift ;;
    --no-install|--skip-desktop|--skip-launch) PASS_ARGS+=("$1"); shift ;;
    -h|--help)
      echo "Usage: $0 [--update] [--no-install] [--skip-desktop] [--skip-launch]"
      exit 0
      ;;
    *) echo "Unknown option: $1" >&2; exit 1 ;;
  esac
done

if [ "$(uname -s)" != "Darwin" ]; then
  echo "[오류] install-mac.sh는 macOS 전용입니다." >&2
  exit 1
fi

if ! xcode-select -p >/dev/null 2>&1; then
  echo "[안내] Xcode Command Line Tools가 필요합니다."
  echo "실행 명령: xcode-select --install"
  exit 1
fi

if [ "$DO_UPDATE" -eq 1 ] && [ -d "$REPO_ROOT/.git" ]; then
  echo "=== 최신 코드 업데이트 ==="
  git -C "$REPO_ROOT" pull --ff-only
fi

if [ "${#PASS_ARGS[@]}" -gt 0 ]; then
  exec bash "$SCRIPT_DIR/build-app.sh" "${PASS_ARGS[@]}"
else
  exec bash "$SCRIPT_DIR/build-app.sh"
fi
