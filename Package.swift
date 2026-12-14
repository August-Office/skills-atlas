// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "SkillsAtlas",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "SkillsAtlas", targets: ["SkillsAtlas"]),
        .executable(name: "atlas", targets: ["atlas"])
    ],
    dependencies: [
        .package(url: "https://github.com/jpsim/Yams.git", from: "6.0.0"),
        // App target only: automatic updates. AtlasCore stays free of UI and network-update code.
        .package(url: "https://github.com/sparkle-project/Sparkle", from: "2.6.0"),
        // App target only: avatars cached on disk and Open at Login. KeyboardShortcuts and Highlightr
        // are vendored below; see their VENDORED.md for why.
        .package(url: "https://github.com/kean/Nuke", from: "12.8.0"),
        .package(url: "https://github.com/sindresorhus/LaunchAtLogin-Modern", from: "1.1.0"),
        // Command-line tool only.
        .package(url: "https://github.com/apple/swift-argument-parser", from: "1.5.0"),
        // Command-line tool only: `atlas mcp`, the Model Context Protocol server agents connect to.
        .package(url: "https://github.com/modelcontextprotocol/swift-sdk.git", from: "0.12.1")
    ],
    targets: [
        .target(name: "AtlasCore", dependencies: ["Yams"]),
        .target(name: "AtlasCoordination", dependencies: ["AtlasCore"]),
        .executableTarget(
            name: "SkillsAtlas",
            dependencies: [
                "AtlasCore", "AtlasCoordination",
                .product(name: "Sparkle", package: "Sparkle"),
                .product(name: "Nuke", package: "Nuke"),
                .product(name: "LaunchAtLogin", package: "LaunchAtLogin-Modern"),
                "KeyboardShortcuts",
                "Highlightr"
            ],
            resources: [.copy("Fonts"), .copy("AgentLogos"), .copy("Highlightr")]
        ),
        // Vendored, with no SwiftPM resources: their bundle lookup fails in a signed app on another Mac.
        // Swift 5 mode, as upstream builds them.
        .target(name: "KeyboardShortcuts", exclude: ["LICENSE", "VENDORED.md"], swiftSettings: [.swiftLanguageMode(.v5)]),
        .target(name: "Highlightr", exclude: ["LICENSE", "VENDORED.md"], swiftSettings: [.swiftLanguageMode(.v5)]),
        // Command-line front end. The logic lives in AtlasCLI so tests can import it.
        .target(name: "AtlasCLI", dependencies: [
            "AtlasCore",
            .product(name: "ArgumentParser", package: "swift-argument-parser"),
            .product(name: "MCP", package: "swift-sdk")
        ]),
        .executableTarget(name: "atlas", dependencies: ["AtlasCLI"]),
        .testTarget(name: "AtlasCoreTests", dependencies: ["AtlasCore", "AtlasCoordination"]),
        .testTarget(name: "AtlasCLITests", dependencies: ["AtlasCLI", "AtlasCore", .product(name: "MCP", package: "swift-sdk")])
    ]
)
