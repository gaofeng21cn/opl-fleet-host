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
        .package(url: "https://github.com/sparkle-project/Sparkle", from: "2.10.1")
    ],
    targets: [
        .executableTarget(
            name: "GeminiCompanion",
            dependencies: [
                .product(name: "Sparkle", package: "Sparkle")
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
