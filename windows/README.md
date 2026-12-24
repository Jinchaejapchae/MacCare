# MacCare for Windows

맥 MacCare와 **같은 Swift 코드, 같은 화면 구성**으로 만든 Windows 판입니다.
CPU · RAM · 디스크를 작업 표시줄 알림 영역(트레이)에서 보고, 과점유 프로세스 종료와 디스크 정리(휴지통 이동 기본)를 한 창에서 합니다.

- **언어**: Swift 6.1 (맥 앱과 같은 언어)
- **화면**: [SwiftCrossUI](https://github.com/moreSwift/swift-cross-ui) 0.11 · WinUI 3 백엔드 (SwiftUI와 거의 같은 문법)
- **시스템 정보·정리**: Win32 API 직접 호출 (`GetSystemTimes`, `GlobalMemoryStatusEx`, Toolhelp, `SHFileOperation` 등) · 외부 명령 없음
- **공유 코드**: 맥과 같은 `MacCareCore`(모델 · 우선순위 · 자동 감지 정책 · 숫자 표시)를 그대로 씀. Windows 전용 규칙은 `MacCareWinCore`
- **지원 OS**: Windows 10 1809 이상 / Windows 11 (x64)

## 맥 화면과 같은 구성

| 맥 | Windows |
| --- | --- |
| 상단 메뉴바 아이콘 + 팝오버 | 알림 영역(트레이) 아이콘 + "빠른 보기" 창 (왼쪽 클릭) |
| 메뉴바 표시 형식 `CPU + RAM` / `CPU만` / `RAM만` / `아이콘만` | 트레이 아이콘: 두 막대 / CPU 숫자 / RAM 숫자 / 속도계 |
| 대시보드 4탭 (현황 · 프로세스 · 디스크 최적화 · 설정) | 같은 4탭, 같은 카드 · 배지(P1/P2/P3, 안전/확인 필요/복구 불가) · 문구 |
| 저부하 자동 감지 → 승인 후 휴지통 | 같은 정책(작업 중 도구·24시간 내 수정 보호 · CPU 45%+ 건너뜀 · 승인 전 삭제 금지) |
| 로그인 시 자동 실행 (`SMAppService`) | Windows 로그인 시 자동 실행 (사용자 `Run` 레지스트리) |

### 어쩔 수 없이 달라진 부분

- **SF Symbols 아이콘** → Windows 글꼴의 기호(🧠 🧩 💽 ⟳ 🔒 등). SwiftCrossUI의 WinUI 백엔드는 아이콘 이미지를 아직 지원하지 않습니다.
- **Load Average** → Windows에 없음. 같은 칸에 1분/5분/15분 **평균 CPU %**를 보여 줍니다.
- **스왑** → "페이지 파일". 커밋된 메모리 중 RAM을 넘는 부분으로 **추정**한 값입니다.
- **와이어드 메모리** → "커널 고정"(커널 비페이징 풀), **압축** → "Memory Compression" 프로세스 크기.
- **SIGTERM / SIGKILL** → "정상 종료(창 닫기 요청)" / "강제 종료(TerminateProcess)". 창이 없는 백그라운드 프로세스는 강제 종료만 됩니다.
- **세그먼트 선택 · Stepper** → 칩 버튼 · [−][+] 버튼 (WinUI 백엔드에 없는 컨트롤).
- **확인 창 메시지** → 제목 아래 줄에 함께 표시 (WinUI 대화상자는 제목만 받음).
- **APFS 제거 가능 공간** → 해당 없음 (표시 안 함).
- **앱 삭제 잔여물** → `AppData\Local`, `AppData\Roaming`의 앱 폴더 중 설치 목록(제어판 "프로그램 제거"·Program Files)과 실행 중 프로그램 어디에도 이름이 안 걸리는 것만. 맥처럼 기본 미선택입니다.

## 정리 대상 (Windows 경로)

- 개발자 캐시: `%LOCALAPPDATA%\npm-cache\_cacache`, `pnpm\store`, `Yarn\Cache`, `pip\Cache`, `uv\cache`, `NuGet\v3-cache`, `go-build`, `~\.cargo\registry\cache`, `~\.nuget\packages`(기본 미선택), `~\.gradle\caches`(기본 미선택)
- 시스템·앱 캐시(기본 미선택): `%LOCALAPPDATA%\Temp` 하위, `CrashDumps`, `D3DSCache`, 오류 보고서, Chrome·Edge·VS Code 캐시
- 로컬 AI 모델(절대 자동 선택 안 함): HuggingFace, Ollama, LM Studio, PyTorch
- 다운로드: 설치 파일(`.exe/.msi/.msix/.appx/.iso`) · 대용량 · 오래된 파일, 휴지통 비우기(복구 불가 별도 확인)
- 오래된 `node_modules` (기본 30일, 탐색 폴더: `~\Projects`, `~\source\repos`, `~\Documents`, `~\Desktop`)
- Docker 미사용 빌드 캐시 / 이미지 (별도 확인)

안전 장치: 홈 폴더 밖, `C:\Windows`·`Program Files`·`ProgramData`, `Documents`·`Downloads` 같은 상위 폴더 자체, `AppData\Local`·`Temp` 루트, `.ssh`·자격 증명 폴더, `.git`은 막습니다. 휴지통에 못 넣는(너무 큰) 항목은 Windows가 영구 삭제 경고를 띄웁니다.

## 설치

### 빌드된 파일로 (Swift 없이)

1. GitHub Actions의 **Windows Build & Test** 실행 결과에서 `MacCare-Windows` 결과물(zip)을 받아 풉니다.
2. 처음 한 번 [Windows App Runtime 1.5](https://aka.ms/windowsappsdk/1.5/1.5.240205001-preview1/windowsappruntimeinstall-x64.exe)가 필요합니다 (WinUI 3 실행용).
3. 폴더 안 `Install-MacCare.cmd`를 더블클릭 → `%LOCALAPPDATA%\Programs\MacCare`에 설치하고 시작 메뉴·바탕 화면 바로가기를 만든 뒤 실행합니다.

### 소스에서 (맥 `install-mac.sh`와 같은 1-Step)

[Swift for Windows](https://www.swift.org/install/windows/)를 설치한 뒤 PowerShell에서:

```powershell
powershell -ExecutionPolicy Bypass -File "$HOME\Projects\MacCare\windows\scripts\install-windows.ps1"
```

최신 코드로 업데이트하고 다시 빌드하려면 `-Update`를 붙입니다.

## 테스트

```powershell
cd windows
swift test --filter MacCareWinCoreTests
```

`MacCareWinCore`는 플랫폼에 묶이지 않아 맥·리눅스에서도 같은 테스트가 돕니다.

## 현재 검증 상태

- Linux 원격 환경에서 작성했고, 빌드·테스트는 GitHub Actions `windows-latest` 러너에서 확인합니다.
- **실제 Windows PC에서 창·트레이 동작은 아직 사람이 확인하지 않았습니다.**
