// swift-tools-version: 6.0

import PackageDescription

let package = Package(
    name: "GeminiCompanion",
    platforms: [
        .macOS(.v13)
    ],
    products: [
        .executable(name: "GeminiCompanion", targets: ["GeminiCompanion"])
    ],
    dependencies: [
        .package(url: "https://github.com/sparkle-project/Sparkle", from: "2.10.1"),
        .package(url: "https://github.com/gaofeng21cn/opl-menubar-kit", from: "0.8.2")
    ],
    targets: [
        .executableTarget(
            name: "GeminiCompanion",
            dependencies: [
                .product(name: "Sparkle", package: "Sparkle"),
                .product(name: "OPLMacMenuBarKit", package: "opl-menubar-kit"),
                .product(name: "OPLFleetBridgeKit", package: "opl-menubar-kit")
            ],
            linkerSettings: [
                .unsafeFlags([
                    "-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks",
                ])
            ]
        ),
        .testTarget(
            name: "GeminiCompanionTests",
            dependencies: ["GeminiCompanion"]
        ),
    ]
)
