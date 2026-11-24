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
        .package(url: "https://github.com/sparkle-project/Sparkle", from: "2.6.0")
    ],
    targets: [
        .target(name: "AtlasCore", dependencies: ["Yams"]),
        .executableTarget(
            name: "SkillsAtlas",
            dependencies: ["AtlasCore", .product(name: "Sparkle", package: "Sparkle")],
            resources: [.copy("Fonts"), .copy("AgentLogos")]
        ),
        // Command-line front end. The logic lives in AtlasCLI so tests can import it.
        .target(name: "AtlasCLI", dependencies: ["AtlasCore"]),
        .executableTarget(name: "atlas", dependencies: ["AtlasCLI"]),
        .testTarget(name: "AtlasCoreTests", dependencies: ["AtlasCore"]),
        .testTarget(name: "AtlasCLITests", dependencies: ["AtlasCLI", "AtlasCore"])
    ]
)
