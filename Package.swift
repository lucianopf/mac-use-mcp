// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "mac-use-mcp",
    platforms: [
        .macOS(.v14),
    ],
    products: [
        .executable(name: "mac-use-mcp", targets: ["mac-use-mcp"]),
        .library(name: "MacUseCore", targets: ["MacUseCore"]),
        .library(name: "MacUseSystem", targets: ["MacUseSystem"]),
    ],
    targets: [
        .target(
            name: "MacUseCore",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .target(
            name: "MacUseSystem",
            dependencies: ["MacUseCore"],
            swiftSettings: [.swiftLanguageMode(.v5)],
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("ApplicationServices"),
                .linkedFramework("CoreGraphics"),
                .linkedFramework("CoreText"),
                .linkedFramework("ImageIO"),
                .linkedFramework("QuartzCore"),
                .linkedFramework("ScreenCaptureKit"),
            ]
        ),
        .executableTarget(
            name: "mac-use-mcp",
            dependencies: ["MacUseCore", "MacUseSystem"],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .testTarget(
            name: "MacUseCoreTests",
            dependencies: ["MacUseCore"],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
    ]
)
