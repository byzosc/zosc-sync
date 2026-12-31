// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "OscSync",
    platforms: [.macOS("14.4")],
    targets: [
        .target(name: "OscSyncShared"),
        .target(name: "OscSyncHost", dependencies: ["OscSyncShared"]),
        .target(name: "OscSyncPanel", dependencies: ["OscSyncHost", "OscSyncShared"], exclude: ["gen/Colors.xcassets", "gen/AppIcon.appiconset", "gen/mac"]),
        .executableTarget(name: "OscSync", dependencies: ["OscSyncPanel", "OscSyncHost", "OscSyncShared"]),
        // The system tap excludes the main app's output but can capture this separate player.
        .executableTarget(name: "OscSyncVideo"),
        // 只在开发时用：对着假 HomePod、假音箱静音测，不进安装包
        .executableTarget(name: "oscsync-probe", dependencies: ["OscSyncPanel", "OscSyncHost", "OscSyncShared"], path: "Sources/Probe"),
        .testTarget(name: "OscSyncTests", dependencies: ["OscSyncPanel", "OscSyncHost", "OscSyncShared"]),
    ],
    swiftLanguageModes: [.v5]
)
