# MacCare for Windows 1-Step 설치
#  - 배포 폴더(MacCare.exe 옆)에서 실행하면: 그대로 설치
#  - 저장소의 windows\scripts 에서 실행하면: Swift로 빌드한 뒤 설치 (Swift for Windows 필요)
# 설치 위치: %LOCALAPPDATA%\Programs\MacCare  · 시작 메뉴/바탕 화면 바로가기 · 설치 후 바로 실행
param(
    [switch]$Update,
    [switch]$NoDesktop,
    [switch]$NoLaunch
)
$ErrorActionPreference = "Stop"

$Here = $PSScriptRoot
$Source = $Here
if (-not (Test-Path (Join-Path $Here "MacCare.exe"))) {
    $WindowsDir = Split-Path -Parent $Here
    $RepoRoot = Split-Path -Parent $WindowsDir
    if (-not (Get-Command swift -ErrorAction SilentlyContinue)) {
        Write-Host "[안내] Swift for Windows가 필요합니다: https://www.swift.org/install/windows/"
        Write-Host "또는 GitHub Actions의 'MacCare-Windows' 결과물(zip)을 받아 그 안의 install-windows.ps1을 실행하세요."
        exit 1
    }
    if ($Update -and (Test-Path (Join-Path $RepoRoot ".git"))) {
        Write-Host "=== 최신 코드 업데이트 ==="
        git -C $RepoRoot pull --ff-only
    }
    Write-Host "=== 빌드 (release) ==="
    Push-Location $WindowsDir
    try { swift build -c release } finally { Pop-Location }
    & (Join-Path $Here "package-windows.ps1") -Configuration release
    $Source = Join-Path $WindowsDir "dist\MacCare"
}

# Windows App Runtime(WinUI 3) 확인
$runtime = Get-AppxPackage -Name "Microsoft.WindowsAppRuntime.1.5*" -ErrorAction SilentlyContinue
if (-not $runtime) {
    Write-Warning "Windows App Runtime 1.5가 없으면 창이 뜨지 않습니다."
    Write-Host "설치: https://aka.ms/windowsappsdk/1.5/1.5.240205001-preview1/windowsappruntimeinstall-x64.exe"
}

$InstallDir = Join-Path $env:LOCALAPPDATA "Programs\MacCare"
Get-Process -Name "MacCare" -ErrorAction SilentlyContinue | Where-Object { $_.Path -like "$InstallDir*" } | Stop-Process -Force
if (Test-Path $InstallDir) { Remove-Item -Recurse -Force $InstallDir }
New-Item -ItemType Directory -Force -Path $InstallDir | Out-Null
Copy-Item (Join-Path $Source "*") $InstallDir -Recurse -Force
$Exe = Join-Path $InstallDir "MacCare.exe"
Write-Host "설치 완료: $Exe"

$Icon = Join-Path $InstallDir "MacCare.ico"
$shell = New-Object -ComObject WScript.Shell
$startMenu = Join-Path $env:APPDATA "Microsoft\Windows\Start Menu\Programs\MacCare.lnk"
$link = $shell.CreateShortcut($startMenu)
$link.TargetPath = $Exe
$link.WorkingDirectory = $InstallDir
if (Test-Path $Icon) { $link.IconLocation = "$Icon,0" }
$link.Save()
if (-not $NoDesktop) {
    $desktop = Join-Path ([Environment]::GetFolderPath("Desktop")) "MacCare.lnk"
    $link = $shell.CreateShortcut($desktop)
    $link.TargetPath = $Exe
    $link.WorkingDirectory = $InstallDir
    if (Test-Path $Icon) { $link.IconLocation = "$Icon,0" }
    $link.Save()
}

if (-not $NoLaunch) {
    Start-Process -FilePath $Exe -WorkingDirectory $InstallDir
    Write-Host "실행했습니다. 작업 표시줄 오른쪽 알림 영역(^)에서 MacCare 아이콘을 찾으세요."
}
