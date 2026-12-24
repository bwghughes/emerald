// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Emerald",
    platforms: [
        .macOS(.v15),
        .iOS(.v18)
    ],
    products: [
        // Reusable cross-platform libraries (macOS 15+ & iOS 18+)
        .library(name: "EmeraldMCP", targets: ["EmeraldMCP"]),
        .library(name: "EmeraldLLM", targets: ["EmeraldLLM"]),
        .library(name: "EmeraldUI", targets: ["EmeraldUI"]),
        .library(name: "EmeraldScheduler", targets: ["EmeraldScheduler"]),
        .library(name: "EmeraldSync", targets: ["EmeraldSync"]),
        .library(name: "EmeraldAgent", targets: ["EmeraldAgent"]),
        .library(name: "StarlingPotEngine", targets: ["StarlingPotEngine"]),
        .library(name: "GmailEngine", targets: ["GmailEngine"]),
        // App orchestration layer & executables
        .library(name: "EmeraldCore", targets: ["EmeraldCore"]),
        .executable(name: "Emerald", targets: ["Emerald"]),
        .executable(name: "StarlingMCPServer", targets: ["StarlingMCPServer"]),
        .executable(name: "GmailMCPServer", targets: ["GmailMCPServer"])
    ],
    dependencies: [
        .package(url: "https://github.com/modelcontextprotocol/swift-sdk.git", from: "1.0.0")
    ],
    targets: [
        .target(
            name: "EmeraldMCP",
            path: "Sources/EmeraldMCP",
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        ),
        .target(
            name: "EmeraldLLM",
            dependencies: ["EmeraldMCP"],
            path: "Sources/EmeraldLLM",
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        ),
        .target(
            name: "EmeraldUI",
            path: "Sources/EmeraldUI",
            exclude: [
                "Shaders/EmeraldShaders.metal"
            ],
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        ),
        .target(
            name: "EmeraldScheduler",
            path: "Sources/EmeraldScheduler",
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        ),
        .target(
            name: "EmeraldSync",
            path: "Sources/EmeraldSync",
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        ),
        .target(
            name: "EmeraldAgent",
            dependencies: [
                "EmeraldLLM",
                "EmeraldMCP"
            ],
            path: "Sources/EmeraldAgent",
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
        .target(
            name: "GmailEngine",
            path: "Sources/GmailEngine",
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        ),
        .target(
            name: "EmeraldCore",
            dependencies: [
                "EmeraldMCP",
                "EmeraldLLM",
                "EmeraldUI",
                "EmeraldScheduler",
                "EmeraldSync",
                "EmeraldAgent",
                "GmailEngine"
            ],
            path: "Sources/EmeraldCore",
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
            name: "GmailMCPServer",
            dependencies: [
                "GmailEngine",
                .product(name: "MCP", package: "swift-sdk")
            ],
            path: "Sources/GmailMCPServer",
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        ),
        .executableTarget(
            name: "Emerald",
            dependencies: [
                "EmeraldCore",
                "EmeraldUI"
            ],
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
                "EmeraldMCP",
                "EmeraldLLM",
                "EmeraldUI",
                "EmeraldScheduler",
                "EmeraldSync",
                "EmeraldAgent",
                "EmeraldCore",
                "StarlingPotEngine",
                "GmailEngine"
            ],
            path: "Tests/EmeraldTests",
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        )
    ]
)
