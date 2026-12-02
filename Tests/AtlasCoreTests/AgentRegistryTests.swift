import Foundation
import Testing
@testable import AtlasCore

/// Checks the registry against docs/research/agent-directories.md. Each expectation below is a
/// directory the research verified for that agent.
struct AgentRegistryTests {
    private static func path(_ location: RootLocation) -> String {
        switch location {
        case .home(let path): path
        case .environment(_, let fallback, let path): [fallback, path].filter { !$0.isEmpty }.joined(separator: "/")
        case .absolute(let path): path
        }
    }

    private static func paths(_ rules: [RootRule]) -> Set<String> { Set(rules.map { path($0.location) }) }

    private func definition(_ agent: Agent) throws -> AgentDefinition {
        try #require(AgentRegistry().definition(agent.rawValue))
    }

    // MARK: Registry contents

    /// Personal and project folders per agent, from the research doc's summary table.
    static let verifiedFolders: [(agent: Agent, global: Set<String>, project: Set<String>)] = [
        (.codex, [".agents/skills", ".codex/skills", ".codex/skills/.system"], [".agents/skills", ".codex/skills"]),
        (.claude, [".claude/skills", ".claude/skills/synced"], [".claude/skills"]),
        (.cursor, [".cursor/skills", ".agents/skills", ".claude/skills", ".codex/skills", ".cursor/skills-cursor"],
         [".cursor/skills", ".agents/skills", ".claude/skills", ".codex/skills"]),
        (.gemini, [".gemini/skills", ".agents/skills"], [".gemini/skills", ".agents/skills"]),
        (.openCode, [".config/opencode/skills", ".claude/skills", ".agents/skills"], [".opencode/skills", ".claude/skills", ".agents/skills"]),
        (.copilot, [".copilot/skills", ".agents/skills", ".claude/skills"], [".github/skills", ".agents/skills", ".claude/skills"]),
        (.devin, [".config/devin/skills", ".agents/skills", ".codeium/windsurf/skills"], [".devin/skills", ".agents/skills", ".windsurf/skills"]),
        (.cline, [".cline/skills", ".agents/skills"], [".clinerules/skills", ".cline/skills", ".claude/skills", ".agents/skills"]),
        (.roo, [".roo/skills", ".agents/skills"], [".roo/skills", ".agents/skills"]),
        (.continueDev, [".continue/skills"], [".continue/skills", ".claude/skills"]),
        (.amp, [".config/agents/skills", ".agents/skills", ".config/amp/skills", ".claude/skills"], [".agents/skills", ".claude/skills"]),
        (.kiro, [".kiro/skills"], [".kiro/skills"]),
        (.factory, [".factory/skills", ".agents/skills", ".agent/skills"], [".factory/skills", ".agents/skills", ".agent/skills"]),
        (.goose, [".agents/skills", ".config/goose/skills", ".claude/skills", ".config/agents/skills"],
         [".agents/skills", ".goose/skills", ".claude/skills"]),
        (.trae, [".trae/skills"], [".trae/skills"]),
        (.qwen, [".qwen/skills", ".agents/skills"], [".qwen/skills", ".agents/skills"]),
        (.augment, [".augment/skills", ".claude/skills", ".agents/skills"], [".augment/skills", ".claude/skills", ".agents/skills"]),
        (.antigravity, [".gemini/config/skills", ".gemini/antigravity-cli/skills", ".gemini/skills", ".gemini/antigravity/skills"],
         [".agents/skills", ".agent/skills"]),
        (.pi, [".pi/agent/skills", ".agents/skills"], [".pi/skills", ".agents/skills"]),
        (.openHands, [".agents/skills", ".openhands/skills"], [".agents/skills", ".openhands/skills"]),
        (.zed, [".agents/skills"], [".agents/skills"]),
        (.grokCLI, [".grok/skills", ".grok/bundled/skills", ".agents/skills", ".claude/skills", ".cursor/skills"],
         [".grok/skills", ".agents/skills", ".claude/skills", ".cursor/skills"]),
        (.openClaw, [".openclaw/skills", ".agents/skills"], [".agents/skills"]),
        (.warp, [".agents/skills", ".warp/skills", ".claude/skills", ".codex/skills", ".cursor/skills", ".gemini/skills", ".copilot/skills",
                 ".factory/skills", ".github/skills", ".opencode/skills"],
         [".agents/skills", ".warp/skills", ".claude/skills", ".codex/skills", ".cursor/skills", ".gemini/skills", ".copilot/skills",
          ".factory/skills", ".github/skills", ".opencode/skills"]),
        (.crush, [".config/crush/skills", ".config/agents/skills", ".agents/skills", ".claude/skills"],
         [".agents/skills", ".crush/skills", ".claude/skills", ".cursor/skills"]),
        (.kilo, [".kilo/skills", ".agents/skills"], [".kilo/skills", ".agents/skills"]),
        (.junie, [".junie/skills", ".agents/skills"], [".junie/skills", ".agents/skills"])
    ]

    @Test(arguments: verifiedFolders)
    func foldersMatchTheResearch(_ entry: (agent: Agent, global: Set<String>, project: Set<String>)) throws {
        let definition = try definition(entry.agent)
        #expect(Self.paths(definition.globalRoots) == entry.global)
        #expect(Self.paths(definition.projectRoots) == entry.project)
    }

    @Test func registryHoldsEveryAgentOnce() {
        let all = AgentRegistry().all
        #expect(all.count == 27)
        #expect(Set(all.map(\.id)).count == 27)
        #expect(all.allSatisfy { !$0.name.isEmpty && !$0.symbol.isEmpty && !$0.globalRoots.isEmpty })
        #expect(Agent.allCases.count == 27)
    }

    @Test func everyDefinitionNamesItsMakerLogoAndInstallFolders() throws {
        for definition in AgentRegistry().all where definition.agent != .pi {
            #expect(definition.maker?.contains(" · ") == true, "\(definition.name) has no maker label")
        }
        for definition in AgentRegistry().all {
            #expect(definition.logo == definition.agent.rawValue)
            #expect(!definition.projectInstall.isEmpty && !definition.projectInstall.hasPrefix("/"))
            // The folder Atlas installs to is one the agent reads.
            #expect(Self.paths(definition.globalRoots).contains(Self.path(definition.personalInstall)), "\(definition.name) personal install")
            #expect(Self.paths(definition.projectRoots).contains(definition.projectInstall), "\(definition.name) project install")
        }
        #expect(Agent.claude.definition?.maker == "Anthropic · CLI")
    }

    @Test func everyAgentHasDetectionEvidence() {
        for definition in AgentRegistry().all {
            let detection = definition.detection
            #expect(!(detection.paths.isEmpty && detection.bundleIDs.isEmpty && detection.commands.isEmpty), "\(definition.name)")
        }
        let cursor = AgentRegistry().definition("cursor")?.detection
        #expect(cursor?.bundleIDs == ["com.todesktop.230313mzl4w4u92"])
        #expect(AgentRegistry().definition("windsurf")?.detection.bundleIDs == ["com.exafunction.windsurf"])
        #expect(AgentRegistry().definition("factory")?.detection.commands == ["droid"])
    }

    @Test func pluginSourcesAreDeclaredByTheAgentsThatHaveThem() {
        let registry = AgentRegistry()
        #expect(registry.definition("claude")?.plugins == [.claudeInstalledPlugins])
        #expect(registry.definition("claude")?.plugins.first?.enabledState == .claudeSettings)
        #expect(registry.definition("gemini")?.plugins.first?.enabledState == .geminiEnablement)
        #expect(registry.definition("codex")?.plugins.first?.enabledState == .codexConfig)
        let others = registry.all.filter { !["claude", "gemini", "codex"].contains($0.id) }
        #expect(others.allSatisfy { $0.plugins.isEmpty })
    }

    @Test func parentWalkFollowsTheResearch() throws {
        func walks(_ agent: Agent) throws -> Set<String> {
            Set(try definition(agent).projectRoots.filter(\.walksParents).map { Self.path($0.location) })
        }
        #expect(try walks(.claude) == [".claude/skills"])
        #expect(try walks(.codex) == [".agents/skills"])
        #expect(try walks(.openCode) == [".opencode/skills", ".claude/skills", ".agents/skills"])
        #expect(try walks(.copilot) == [".github/skills", ".agents/skills", ".claude/skills"])
        #expect(try walks(.amp) == [".agents/skills", ".claude/skills"])
        // Gemini reads the workspace root only, and Cline and Goose read the working folder only.
        for agent in [Agent.gemini, .cline, .goose, .zed] { #expect(try walks(agent).isEmpty) }
        #expect(try definition(.claude).globalRoots.allSatisfy { !$0.walksParents })
    }

    @Test func grokCLIKeepsItsOwnAndBundledSkillsApart() async throws {
        let fixture = try TestHome()
        defer { fixture.cleanUp() }
        try fixture.makeSkill(at: ".grok/skills/team/mine", name: "mine")
        try fixture.makeSkill(at: ".grok/bundled/skills/help", name: "help")
        let catalog = await fixture.library.scan()
        // The desktop app doesn't read ~/.grok, and the terminal app's bundled skills aren't personal ones.
        let mine = try #require(catalog.skills.first { $0.id == "mine" }?.locations.only)
        #expect(mine.agents == [.grokCLI] && mine.scope == .personal)
        let help = try #require(catalog.skills.first { $0.id == "help" }?.locations.only)
        #expect(help.agents == [.grokCLI] && help.scope == .builtIn && !help.canRemove)
        #expect(help.attribution?.installer == .agent(.grokCLI))
    }

    @Test func onlyAgentsOnThisMacLoseACopyFromAnotherAgentsFolder() async throws {
        let fixture = try TestHome()
        defer { fixture.cleanUp() }
        try fixture.makeSkill(at: ".cursor/skills/own", name: "own")
        try fixture.makeSkill(at: ".agents/skills/shared", name: "shared")
        try fixture.makeSkill(at: ".config/agents/skills/config", name: "config")
        let skills = await fixture.library.scan().skills
        let own = try #require(skills.first { $0.id == "own" }?.locations.only)
        let shared = try #require(skills.first { $0.id == "shared" }?.locations.only)
        #expect(own.otherReaders(than: .cursor, installed: [.cursor]).isEmpty)
        #expect(own.otherReaders(than: .cursor, installed: [.cursor, .warp]) == [.warp])
        #expect(own.otherReaders(than: .cursor, installed: []) == [.grokCLI, .warp])
        #expect(shared.otherReaders(than: .cursor, installed: [.cursor]).contains(.codex))
        let config = try #require(skills.first { $0.id == "config" }?.locations.only)
        #expect(config.otherReaders(than: .crush, installed: [.crush]).contains(.goose))
    }

    // MARK: Depth rules

    @Test func depthsMatchTheResearch() throws {
        func depths(_ agent: Agent) throws -> Set<Int> { Set(try definition(agent).globalRoots.filter { $0.scope == nil }.map(\.depth)) }
        #expect(try depths(.codex) == [6])
        #expect(try depths(.claude) == [1])
        #expect(try depths(.openCode) == [6])
        #expect(try depths(.amp) == [5])
        #expect(try depths(.gemini) == [1])
        #expect(try definition(.gemini).globalRoots.allSatisfy(\.readsRootManifest))
        #expect(try definition(.gemini).projectRoots.allSatisfy(\.readsRootManifest))
    }

    @Test func codexReadsSixLevelsAndSkipsHiddenFolders() async throws {
        let fixture = try TestHome()
        defer { fixture.cleanUp() }
        try fixture.makeSkill(at: ".agents/skills/a/b/c/d/e/six", name: "six")
        try fixture.makeSkill(at: ".agents/skills/a/b/c/d/e/f/seven", name: "seven")
        try fixture.makeSkill(at: ".agents/skills/.hidden/secret", name: "secret")
        try fixture.makeSkill(at: ".agents/skills/visible/.cache/inner", name: "inner")
        let catalog = await fixture.library.scan()
        #expect(catalog.skills.first { $0.id == "six" }?.agents.contains(.codex) == true)
        #expect(catalog.skills.first { $0.id == "seven" }?.agents.contains(.codex) != true)
        #expect(catalog.skills.first { $0.id == "secret" } == nil)
        #expect(catalog.skills.first { $0.id == "inner" } == nil)
    }

    @Test func openCodeReadsSixLevelsAndAmpFive() async throws {
        let fixture = try TestHome()
        defer { fixture.cleanUp() }
        try fixture.makeSkill(at: ".agents/skills/a/b/c/d/five", name: "five")
        try fixture.makeSkill(at: ".agents/skills/a/b/c/d/e/six", name: "six")
        let catalog = await fixture.library.scan()
        let five = try #require(catalog.skills.first { $0.id == "five" }?.agents)
        let six = try #require(catalog.skills.first { $0.id == "six" }?.agents)
        #expect(five.contains(.amp) && five.contains(.openCode))
        #expect(!six.contains(.amp) && six.contains(.openCode) && six.contains(.codex))
    }

    @Test func claudeReadsOnlyNameSlashSkillAndGeminiOnlyTheRootAndChildren() async throws {
        let fixture = try TestHome()
        defer { fixture.cleanUp() }
        try fixture.makeSkill(at: ".gemini/skills", name: "at-root")
        try fixture.makeSkill(at: ".gemini/skills/child", name: "child")
        try fixture.makeSkill(at: ".gemini/skills/group/grandchild", name: "grandchild")
        try fixture.makeSkill(at: ".claude/skills/direct", name: "direct")
        try fixture.makeSkill(at: ".claude/skills/group/nested", name: "nested")
        let catalog = await fixture.library.scan()
        #expect(catalog.skills.first { $0.id == "at-root" }?.agents.contains(.gemini) == true)
        #expect(catalog.skills.first { $0.id == "child" }?.agents.contains(.gemini) == true)
        #expect(catalog.skills.first { $0.id == "grandchild" }?.agents.contains(.gemini) != true)
        #expect(catalog.skills.first { $0.id == "direct" }?.agents.contains(.claude) == true)
        #expect(catalog.skills.first { $0.id == "nested" }?.agents.contains(.claude) != true)
    }

    // MARK: Root coverage

    @Test func sharedAgentsFolderIsReadByTheDocumentedAgentsOnly() async throws {
        let fixture = try TestHome()
        defer { fixture.cleanUp() }
        try fixture.makeSkill(at: ".agents/skills/shared", name: "shared")
        let agents = try #require(await fixture.library.scan().skills.only?.agents)
        for agent in [Agent.gemini, .codex, .copilot, .openCode, .qwen, .zed, .roo] { #expect(agents.contains(agent), "\(agent.name)") }
        // Claude Code doesn't document reading it, and neither do Kiro, Trae or Antigravity (global).
        for agent in [Agent.claude, .kiro, .trae, .antigravity, .continueDev] { #expect(!agents.contains(agent), "\(agent.name)") }
    }

    @Test func copilotReadsItsOwnPersonalAndProjectFolders() async throws {
        let fixture = try TestHome()
        defer { fixture.cleanUp() }
        try fixture.makeSkill(at: ".copilot/skills/personal", name: "personal")
        try fixture.makeSkill(at: "repo/.github/skills/shared-with-team", name: "shared-with-team")
        let catalog = await fixture.library.scan(project: fixture.home.appending(path: "repo"))
        #expect(catalog.skills.first { $0.id == "personal" }?.agents == [.copilot, .warp])
        let project = try #require(catalog.skills.first { $0.id == "shared-with-team" }?.locations.only)
        #expect(project.agents == [.copilot, .warp] && project.scope == .project)
    }

    @Test func geminiAndAntigravityShareTheGeminiSkillsFolder() async throws {
        let fixture = try TestHome()
        defer { fixture.cleanUp() }
        try fixture.makeSkill(at: ".gemini/skills/shared", name: "shared")
        let agents = try #require(await fixture.library.scan().skills.only?.agents)
        #expect(agents == [.gemini, .antigravity, .warp])
    }

    @Test func antigravityReadsProjectAgentsFolderButNotTheGlobalOne() async throws {
        let fixture = try TestHome()
        defer { fixture.cleanUp() }
        try fixture.makeSkill(at: ".agents/skills/global", name: "global")
        try fixture.makeSkill(at: "repo/.agents/skills/local", name: "local")
        let catalog = await fixture.library.scan(project: fixture.home.appending(path: "repo"))
        #expect(catalog.skills.first { $0.id == "global" }?.agents.contains(.antigravity) == false)
        #expect(catalog.skills.first { $0.id == "local" }?.agents.contains(.antigravity) == true)
    }
}
