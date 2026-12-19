// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Emerald",
    platforms: [
        .macOS(.v15)
    ],
    products: [
        .library(name: "EmeraldCore", targets: ["EmeraldCore"]),
        .library(name: "StarlingPotEngine", targets: ["StarlingPotEngine"]),
        .executable(name: "Emerald", targets: ["Emerald"]),
        .executable(name: "StarlingMCPServer", targets: ["StarlingMCPServer"])
    ],
    dependencies: [
        .package(url: "https://github.com/modelcontextprotocol/swift-sdk.git", from: "1.0.0")
    ],
    targets: [
        .target(
            name: "EmeraldCore",
            path: "Sources/EmeraldCore",
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        ),
        .target(
            name: "StarlingPotEngine",
            path: "Sources/StarlingPotEngine",
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        ),
        .executableTarget(
            name: "StarlingMCPServer",
            dependencies: [
                "StarlingPotEngine",
                .product(name: "MCP", package: "swift-sdk")
            ],
            path: "Sources/StarlingMCPServer",
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        ),
        .executableTarget(
            name: "Emerald",
            dependencies: ["EmeraldCore"],
            path: "Sources/Emerald",
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ],
            linkerSettings: [
                .unsafeFlags(["-Xlinker", "-weak_framework", "-Xlinker", "FoundationModels"])
            ]
        ),
        .testTarget(
            name: "EmeraldTests",
            dependencies: [
                "EmeraldCore",
                "StarlingPotEngine"
            ],
            path: "Tests/EmeraldTests",
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        )
    ]
)
