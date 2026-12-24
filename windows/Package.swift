// swift-tools-version: 5.10
// MacCare for Windows — 맥 앱과 같은 MacCareCore를 공유하고, 화면은 SwiftCrossUI(WinUI 3)로 그린다.
import PackageDescription

let package = Package(
    name: "MacCareWindows",
    platforms: [
        .macOS(.v13)
    ],
    products: [
        .library(name: "MacCareWinCore", targets: ["MacCareWinCore"]),
        .executable(name: "MacCare", targets: ["MacCareWin"])
    ],
    dependencies: [
        .package(name: "MacCare", path: ".."),
        .package(url: "https://github.com/moreSwift/swift-cross-ui", .upToNextMinor(from: "0.11.0"))
    ],
    targets: [
        // 플랫폼 독립 로직 (Windows 경로 안전 검사, 정리 카탈로그, 메모리·CPU 계산). 어느 OS에서나 테스트 가능.
        .target(
            name: "MacCareWinCore",
            dependencies: [
                .product(name: "MacCareCore", package: "MacCare")
            ],
            path: "Sources/MacCareWinCore"
        ),
        .executableTarget(
            name: "MacCareWin",
            dependencies: [
                "MacCareWinCore",
                .product(name: "MacCareCore", package: "MacCare"),
                .product(name: "SwiftCrossUI", package: "swift-cross-ui"),
                .product(name: "DefaultBackend", package: "swift-cross-ui")
            ],
            path: "Sources/MacCareWin",
            linkerSettings: [
                .linkedLibrary("user32", .when(platforms: [.windows])),
                .linkedLibrary("gdi32", .when(platforms: [.windows])),
                .linkedLibrary("shell32", .when(platforms: [.windows])),
                .linkedLibrary("advapi32", .when(platforms: [.windows])),
                .linkedLibrary("ole32", .when(platforms: [.windows])),
                .linkedLibrary("psapi", .when(platforms: [.windows])),
                // 콘솔 창 없이 GUI 앱으로 실행
                .unsafeFlags(["-Xlinker", "/SUBSYSTEM:WINDOWS", "-Xlinker", "/ENTRY:mainCRTStartup"], .when(platforms: [.windows]))
            ]
        ),
        .testTarget(
            name: "MacCareWinCoreTests",
            dependencies: ["MacCareWinCore"],
            path: "Tests/MacCareWinCoreTests"
        )
    ]
)
