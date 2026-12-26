// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Clipster",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(
            name: "ClipsterCore",
            targets: ["ClipsterCore"]
        ),
        .executable(
            name: "Clipster",
            targets: ["ClipsterApp"]
        )
    ],
    targets: [
        .target(
            name: "ClipsterCore",
            linkerSettings: [
                .linkedLibrary("sqlite3"),
                .linkedFramework("Carbon"),
                .linkedFramework("AppKit"),
                .linkedFramework("ApplicationServices")
            ]
        ),
        .executableTarget(
            name: "ClipsterApp",
            dependencies: ["ClipsterCore"],
            exclude: [
                "Resources/Info.plist",
                "Resources/AppIcon.icon"
            ]
        ),
        .testTarget(
            name: "ClipsterCoreTests",
            dependencies: ["ClipsterCore"]
        )
    ]
)
