# MacCare

맥북이 AI 에이전트·개발 도구로 버벅일 때 상단 메뉴바에서 **CPU · RAM(압력/스왑) · 디스크**를 확인하고, **과점유 프로세스 안전 종료**와 **디스크 용량 최적화(휴지통 이동 기본)**를 한 창에서 처리하는 초경량 macOS 네이티브 앱입니다.

- **외부 의존성 0개**: 순수 Swift 5.9 + SwiftUI + Darwin API (`host_statistics64`, `sysctl`, `proc`)
- **지원 OS**: macOS 13 (Ventura) 이상 (Apple Silicon / Intel)
- **저부하 설계**: 외부 `top` 호출 없이 Mach 커널 통계 직접 조회, 팝오버/대시보드 열 때만 `ps` 실행
- **안전 우선**: 모든 파일 정리는 Dry-Run 스캔 후 사용자가 직접 체크하여 **휴지통 이동(`trashItem`)**으로 처리. 시스템 보호 프로세스 및 `~/.ssh`, `~/Documents`, `.git` 등 보호 경로 자동 차단.

## 주요 기능

1. **상단 메뉴바 팝오버**
   - CPU · RAM(메모리 압력·앱·압축·스왑) · 디스크 실시간 게이지 및 스파크라인
   - 부하 상위 TOP 5 프로세스 즉시 확인 및 안전 종료(`SIGTERM`)
   - 원클릭 **RAM 정리** · 디스크 스캔 버튼 및 메뉴바 표시 형식 전환 (`CPU + RAM` / `CPU만` / `RAM만` / `아이콘만`)

2. **통합 대시보드 (단일 창 4탭)**
   - **현황**: CPU 사용자/시스템/Load Average, RAM/스왑 추이, APFS 제거 가능 공간, **MacCare 자가 CPU 실측 배지(`getrusage`)**, **우선순위(`P1`/`P2`/`P3`) 자동 감지 정리 제안 카드**, **자동 최적화 현황(메모리·프로세스 자동 최적화 · 앱 종료 캐시 감시 · 최근 활동 기록)**, 버벅임 경고 힌트
   - **프로세스**: CPU 순 / RAM 순 정렬, 검색, 태그 필터(`AI` / `DEV` / `WEB` / `SYS`), **유휴 메모리·프로세스 즉시 최적화**, 확인 후 `SIGTERM` (2차 확인 시 `SIGKILL`)
   - **디스크 최적화**:
     - 앱 삭제 잔여물 (삭제된 앱의 `Application Support`, `Caches`, `Preferences`, `Logs`, `Saved Application State`, `WebKit`, `HTTPStorages`, `Containers`, `Group Containers`, `LaunchAgents`, `Application Scripts` — 리버스 도메인 기준 보수적 탐지, 수동 확인 후 선택)
     - 시스템 · 앱 캐시 (`~/Library/Caches`, `~/Library/Logs`)
     - 개발자 캐시 (Homebrew, npm, pnpm, Yarn, pip, uv, Xcode `DerivedData`, iOS 시뮬레이터, CocoaPods, SwiftPM, Cargo, Go)
     - 오래된 `node_modules` (기본 30일 이상 미수정, 탐색 폴더 커스터마이즈 가능)
     - 로컬 AI 모델 캐시 (HuggingFace, Ollama, LM Studio, PyTorch — 절대 자동 선택 안 함)
     - 다운로드(설치 파일 `.dmg`/`.pkg`/`.xip`/`.mpkg` · 대용량 · 오래된 파일) · 휴지통 비우기(복구 불가 별도 확인)
     - Docker 미사용 빌드 캐시 / 이미지 조회 및 정리(별도 확인)
   - **설정**:
     - 메뉴바 표시, 갱신 주기(1초/2초/5초), 로그인 시 자동 실행(`SMAppService`)
     - **저부하 자동 감지** (10~60분 주기 · QoS `.background` · CPU 45%+ 건너뜀 · 작업 중 도구 및 24시간 내 수정 보호 · 승인 전 삭제 금지 · 알림/보류)
     - **메모리 · 프로세스 자동 최적화** (3분 주기 · RAM 임계치/압력 기준 · 연속 유휴 시간 · 전면 활성 앱 트리/시스템/사용자 제외 보호 · 유휴 무상태 워커 안전 종료 `SIGTERM` · 일반 백그라운드 앱 비파괴 `nice +10` + 종료 제안)
     - **프로그램 종료 시 캐시 자동 정리** (`didTerminateApplicationNotification` 이벤트 기반 유휴 CPU 0% · 종료 2초 후 재실행 여부 재검증 · 재생성 가능한 캐시 전용 폴더만 휴지통 이동 또는 승인 후 이동 · 앱별 제외 목록)
     - 오래된 항목 기준 일수, 대용량 다운로드 기준 MB, `node_modules` 탐색 폴더 관리

## 맥북에서 1-Step 설치 및 실행

Command Line Tools가 없다면 먼저 설치하세요.

```zsh
xcode-select --install
```

저장소를 받은 폴더 위치와 상관없이 아래 명령 한 줄로 빌드, `/Applications/MacCare.app` 설치, `~/Desktop/MacCare.app` 바로가기 생성 및 자동 실행이 완료됩니다.

```zsh
bash "$HOME/Projects/MacCare/scripts/install-mac.sh"
```

최신 코드로 업데이트하고 다시 빌드할 때는 아래 명령을 실행하세요.

```zsh
bash "$HOME/Projects/MacCare/scripts/install-mac.sh" --update
```

> 실제 저장소 경로가 다르다면 `$HOME/Projects/MacCare` 부분만 바꿔주세요.

## Windows 버전

같은 Swift 코드(`MacCareCore` 공유)와 같은 화면 구성으로 만든 Windows 판은 [`windows/`](windows/README.md) 폴더에 있습니다. 트레이 아이콘 + 빠른 보기 창 + 대시보드 4탭.

## 테스트 및 정적 점검

맥북(macOS):

```zsh
swift test
```

비-macOS 환경(정적 검증):

```bash
python3 scripts/verify_static.py
bash -n scripts/build-app.sh
bash -n scripts/install-mac.sh
```

## 현재 검증 상태

- Linux 원격 개발 환경에서 작성되었으며, **macOS `swift build` / `swift test` / 실제 런타임 동작은 아직 미검증**입니다.
- 저장소 푸시 후 GitHub Actions(`macos-15` runner) 또는 맥북에서 첫 빌드·테스트를 실행해 확인하세요.
