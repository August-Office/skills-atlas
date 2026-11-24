// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "SkillsAtlas",
    platforms: [.macOS(.v14)],
    products: [.executable(name: "SkillsAtlas", targets: ["SkillsAtlas"])],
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
        .testTarget(name: "AtlasCoreTests", dependencies: ["AtlasCore"])
    ]
)
