// swift-tools-version: 5.9
import PackageDescription
import Foundation

let packageDirectory = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent()
let privateWallpaperModulesDirectory = packageDirectory
    .appendingPathComponent("Sources/PrivateWallpaperModules")
    .path
let privateFrameworksDirectory = "/System/Library/PrivateFrameworks"
let nativeBridgeFrameworks = ["Wallpaper", "WallpaperTypes"]
let nativeBridgeIsDisabled = ProcessInfo.processInfo.environment["AURAFLOW_DISABLE_NATIVE_BRIDGE"] == "1"
let canBuildNativeBridge = !nativeBridgeIsDisabled && nativeBridgeFrameworks.allSatisfy { framework in
    FileManager.default.fileExists(
        atPath: "\(privateFrameworksDirectory)/\(framework).framework"
    )
}

var products: [Product] = [
    .library(name: "AuraWallpaperEffects", type: .dynamic, targets: ["AuraWallpaperCore"]),
    .executable(name: "WallpaperControlApp", targets: ["WallpaperControlApp"]),
    .executable(name: "AuraWallpaperAgent", targets: ["AuraWallpaperAgent"]),
    .executable(name: "AuraTerminalWallpaperAgent", targets: ["AuraTerminalWallpaperAgent"]),
    .executable(name: "AuraWebWallpaperAgent", targets: ["AuraWebWallpaperAgent"]),
]

var targets: [Target] = [
    .target(
        name: "AuraLockScreenRendering",
        path: "Sources/AuraLockScreenRendering",
        publicHeadersPath: "include",
        linkerSettings: [.linkedFramework("AppKit"), .linkedFramework("Metal"),
                         .linkedFramework("QuartzCore"), .linkedFramework("IOSurface")]
    ),
    .target(name: "AuraWallpaperEngineCore", path: "Sources/AuraWallpaperEngineCore"),
    .executableTarget(
        name: "AuraWebWallpaperAgent",
        dependencies: ["AuraWallpaperEngineCore", "AuraWallpaperCore"],
        path: "Sources/AuraWebWallpaperAgent",
        swiftSettings: canBuildNativeBridge ? [.unsafeFlags(["-I", privateWallpaperModulesDirectory])] : [],
        linkerSettings: canBuildNativeBridge ? [.unsafeFlags([
            "-F\(privateFrameworksDirectory)", "-Xlinker", "-weak_framework", "-Xlinker", "Wallpaper",
            "-Xlinker", "-weak_framework", "-Xlinker", "WallpaperTypes",
        ])] : []
    ),
    .target(
        name: "AuraTerminalPTYKit",
        path: "Sources/AuraTerminalPTYKit",
        publicHeadersPath: "include"
    ),
    .target(
        name: "AuraTerminalWallpaperCore",
        dependencies: ["AuraTerminalPTYKit"],
        path: "Sources/AuraTerminalWallpaperCore"
    ),
    .target(
        name: "AuraWallpaperCore",
        path: "Sources/AuraWallpaperCore"
    ),
    .target(
        name: "AuraTerminalRendering",
        dependencies: ["AuraTerminalWallpaperCore"],
        path: "Sources/AuraTerminalRendering"
    ),
    .executableTarget(
        name: "AuraWallpaperAgent",
        dependencies: ["AuraWallpaperCore"],
        path: "Sources/AuraWallpaperAgent"
    ),
    .executableTarget(
        name: "AuraTerminalWallpaperAgent",
        dependencies: ["AuraTerminalWallpaperCore", "AuraTerminalRendering", "AuraWallpaperCore"],
        path: "Sources/AuraTerminalWallpaperAgent",
        swiftSettings: canBuildNativeBridge ? [.unsafeFlags(["-I", privateWallpaperModulesDirectory])] : [],
        linkerSettings: canBuildNativeBridge ? [.unsafeFlags([
            "-F\(privateFrameworksDirectory)",
            "-Xlinker", "-weak_framework", "-Xlinker", "Wallpaper",
            "-Xlinker", "-weak_framework", "-Xlinker", "WallpaperTypes",
        ])] : []
    ),
    .executableTarget(
        name: "WallpaperControlApp",
        dependencies: [
            .product(name: "SwiftSoup", package: "SwiftSoup"),
            "AuraWallpaperEngineCore",
            "AuraWallpaperCore",
            "AuraTerminalWallpaperCore",
            "AuraTerminalRendering",
        ],
        exclude: ["WallpaperControlApp.entitlements"],
        resources: [
            .process("Resources")
        ]
    ),
    .testTarget(
        name: "WallpaperControlAppTests",
        dependencies: [
            "AuraWallpaperEngineCore",
            "AuraWallpaperCore",
            "AuraTerminalWallpaperCore",
            "WallpaperControlApp",
            "AuraWallpaperAgent",
            "AuraTerminalWallpaperAgent",
            "AuraTerminalRendering",
            "AuraLockScreenRendering",
        ],
        path: "Tests/WallpaperControlAppTests",
        resources: [
            .process("Fixtures")
        ],
        // The Terminal agent imports the private Wallpaper module; tests that
        // import the agent need the same module search path.
        swiftSettings: canBuildNativeBridge ? [.unsafeFlags(["-I", privateWallpaperModulesDirectory])] : []
    ),
]

if canBuildNativeBridge {
    targets.append(.testTarget(
        name: "AuraWallpaperNativeBridgeTests",
        dependencies: ["AuraWallpaperNativeBridge", "AuraWallpaperCore"],
        path: "Tests/AuraWallpaperNativeBridgeTests",
        swiftSettings: [.unsafeFlags(["-I\(privateWallpaperModulesDirectory)"])],
        linkerSettings: [.unsafeFlags([
            "-F\(privateFrameworksDirectory)",
            "-framework", "Wallpaper", "-framework", "WallpaperTypes",
        ])]
    ))
    products.append(
        .executable(
            name: "AuraWallpaperNativeBridge",
            targets: ["AuraWallpaperNativeBridge"]
        )
    )
    targets.append(
        .executableTarget(
            name: "AuraWallpaperNativeBridge",
            dependencies: ["AuraWallpaperCore"],
            path: "Sources/AuraWallpaperNativeBridge",
            swiftSettings: [
                .unsafeFlags([
                    "-I",
                    privateWallpaperModulesDirectory,
                ]),
            ],
            linkerSettings: [
                .unsafeFlags([
                    "-F\(privateFrameworksDirectory)",
                    "-framework",
                    "Wallpaper",
                    "-framework",
                    "WallpaperTypes",
                ]),
            ]
        )
    )
}

let package = Package(
    name: "WallpaperControlApp",
    platforms: [
        .macOS(.v13),
    ],
    products: products,
    dependencies: [
        .package(url: "https://github.com/scinfu/SwiftSoup.git", exact: "2.14.3"),
    ],
    targets: targets
)
