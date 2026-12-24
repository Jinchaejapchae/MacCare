// swift-tools-version: 5.9
import PackageDescription

// 맥 앱(SwiftUI/AppKit) 타깃은 macOS에서만 넣는다.
// windows/ 패키지가 이 패키지를 path 의존으로 가져와 MacCareCore만 쓰기 때문.
var products: [Product] = [
    .library(name: "MacCareCore", targets: ["MacCareCore"])
]
var targets: [Target] = [
    .target(
        name: "MacCareCore",
        path: "Sources/MacCareCore"
    ),
    .testTarget(
        name: "MacCareCoreTests",
        dependencies: ["MacCareCore"],
        path: "Tests/MacCareCoreTests"
    )
]
#if os(macOS)
products.append(.executable(name: "MacCare", targets: ["MacCareApp"]))
targets.append(
    .executableTarget(
        name: "MacCareApp",
        dependencies: ["MacCareCore"],
        path: "Sources/MacCareApp",
        exclude: ["Info.plist"]
    )
)
#endif

let package = Package(
    name: "MacCare",
    platforms: [
        .macOS(.v13)
    ],
    products: products,
    targets: targets
)
