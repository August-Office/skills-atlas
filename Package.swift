// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "SkillsAtlas",
    platforms: [.macOS(.v14)],
    products: [.executable(name: "SkillsAtlas", targets: ["SkillsAtlas"])],
    dependencies: [.package(url: "https://github.com/jpsim/Yams.git", from: "6.0.0")],
    targets: [
        .target(name: "AtlasCore", dependencies: ["Yams"]),
        .executableTarget(name: "SkillsAtlas", dependencies: ["AtlasCore"], resources: [.copy("Fonts"), .copy("AgentLogos")]),
        .testTarget(name: "AtlasCoreTests", dependencies: ["AtlasCore"])
    ]
)
