// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "MacCare",
    platforms: [
        .macOS(.v13)
    ],
    products: [
        .library(name: "MacCareCore", targets: ["MacCareCore"]),
        .executable(name: "MacCare", targets: ["MacCareApp"])
    ],
    targets: [
        .target(
            name: "MacCareCore",
            path: "Sources/MacCareCore"
        ),
        .executableTarget(
            name: "MacCareApp",
            dependencies: ["MacCareCore"],
            path: "Sources/MacCareApp",
            exclude: ["Info.plist"]
        ),
        .testTarget(
            name: "MacCareCoreTests",
            dependencies: ["MacCareCore"],
            path: "Tests/MacCareCoreTests"
        )
    ]
)
