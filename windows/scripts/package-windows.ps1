# MacCare for Windows 배포 폴더 만들기
# swift build -c release 로 만든 실행 파일과 필요한 DLL(Swift 런타임 · WinUI 부트스트래퍼)을 한 폴더에 모은다.
param(
    [string]$Configuration = "release",
    [string]$Output = ""
)
$ErrorActionPreference = "Stop"

$WindowsDir = Split-Path -Parent $PSScriptRoot
if ($Output -eq "") { $Output = Join-Path $WindowsDir "dist\MacCare" }
$BuildDir = Join-Path $WindowsDir ".build\$Configuration"
$Exe = Join-Path $BuildDir "MacCare.exe"
if (-not (Test-Path $Exe)) {
    throw "빌드 결과가 없습니다: $Exe  (먼저 windows 폴더에서 'swift build -c $Configuration' 실행)"
}

if (Test-Path $Output) { Remove-Item -Recurse -Force $Output }
New-Item -ItemType Directory -Force -Path $Output | Out-Null

Copy-Item $Exe $Output
Get-ChildItem $BuildDir -Filter *.dll -File | Copy-Item -Destination $Output
Get-ChildItem $BuildDir -Filter *.pri -File -ErrorAction SilentlyContinue | Copy-Item -Destination $Output
Get-ChildItem $BuildDir -Directory -Filter *.resources -ErrorAction SilentlyContinue | ForEach-Object {
    Copy-Item $_.FullName -Destination $Output -Recurse
}

# WinUI(Windows App SDK) 부트스트래퍼 DLL이 빌드 폴더 밖에 있으면 찾아서 넣는다.
$bootstrap = Join-Path $Output "Microsoft.WindowsAppRuntime.Bootstrap.dll"
if (-not (Test-Path $bootstrap)) {
    $found = Get-ChildItem (Join-Path $WindowsDir ".build") -Recurse -Filter "Microsoft.WindowsAppRuntime.Bootstrap.dll" -ErrorAction SilentlyContinue |
        Where-Object { $_.FullName -match "x64" -or $_.FullName -notmatch "arm64|x86" } |
        Select-Object -First 1
    if ($found) { Copy-Item $found.FullName $Output }
}

# Swift 런타임 DLL (swiftCore.dll과 같은 폴더의 DLL 전부)
$swiftCore = (& where.exe swiftCore.dll 2>$null | Select-Object -First 1)
if ($swiftCore) {
    $runtimeDir = Split-Path -Parent $swiftCore
    Get-ChildItem $runtimeDir -Filter *.dll -File | ForEach-Object {
        $target = Join-Path $Output $_.Name
        if (-not (Test-Path $target)) { Copy-Item $_.FullName $target }
    }
    Write-Host "Swift 런타임 포함: $runtimeDir"
} else {
    Write-Warning "swiftCore.dll을 PATH에서 찾지 못했습니다. Swift가 없는 PC에서는 실행되지 않을 수 있습니다."
}

$RepoRoot = Split-Path -Parent $WindowsDir
$IconFile = Join-Path $RepoRoot "assets\MacCare.ico"
if (Test-Path $IconFile) {
    Copy-Item $IconFile (Join-Path $Output "MacCare.ico")
}

Copy-Item (Join-Path $PSScriptRoot "install-windows.ps1") $Output
Copy-Item (Join-Path $PSScriptRoot "Install-MacCare.cmd") $Output -ErrorAction SilentlyContinue
Write-Host "배포 폴더 완성: $Output"
