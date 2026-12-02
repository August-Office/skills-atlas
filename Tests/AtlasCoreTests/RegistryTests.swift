import Foundation
import Testing
@testable import AtlasCore

struct RegistryTests {
    @Test func depthRulesFollowEachAgentsDocumentation() async throws {
        let fixture = try TestHome()
        defer { fixture.cleanUp() }
        // Nested two levels inside the shared folder.
        try fixture.makeSkill(at: ".agents/skills/group/nested", name: "nested")
        try fixture.makeSkill(at: ".agents/skills/direct", name: "direct")
        let catalog = await fixture.library.scan()
        let nested = try #require(catalog.skills.first { $0.id == "nested" }?.locations.only)
        let direct = try #require(catalog.skills.first { $0.id == "direct" }?.locations.only)
        // Codex, Cursor, OpenCode, Amp and Pi recurse. Gemini and Roo read direct children only.
        #expect(nested.agents.contains(.codex) && nested.agents.contains(.cursor) && nested.agents.contains(.pi))
        #expect(!nested.agents.contains(.gemini) && !nested.agents.contains(.roo))
        #expect(direct.agents.contains(.gemini) && direct.agents.contains(.roo))
        #expect(!direct.agents.contains(.claude))
    }

    @Test func claudeReadsOnlyDirectChildren() async throws {
        let fixture = try TestHome()
        defer { fixture.cleanUp() }
        try fixture.makeSkill(at: ".claude/skills/team/deep", name: "deep")
        let location = try #require(await fixture.library.scan().skills.only?.locations.only)
        #expect(!location.agents.contains(.claude))
        #expect(location.agents.contains(.cursor))
    }

    @Test func newAgentsHaveTheirOwnFoldersAndProjectRoots() async throws {
        let fixture = try TestHome()
        defer { fixture.cleanUp() }
        try fixture.makeSkill(at: ".kiro/skills/kiro-only", name: "kiro-only")
        let project = fixture.home.appending(path: "repo")
        try fixture.makeSkill(at: "repo/.github/skills/copilot-skill", name: "copilot-skill")
        let catalog = await fixture.library.scan(project: project)
        #expect(catalog.skills.first { $0.id == "kiro-only" }?.agents == [.kiro])
        let copilot = try #require(catalog.skills.first { $0.id == "copilot-skill" }?.locations.only)
        #expect(copilot.agents == [.copilot, .warp])
        #expect(copilot.scope == .project)
        #expect(await fixture.library.destination(for: "x", agent: .copilot, project: project).path
                == project.appending(path: ".github/skills/x").path)
    }

    @Test func environmentOverridesMoveAgentFolders() async throws {
        let fixture = try TestHome()
        defer { fixture.cleanUp() }
        let copilotHome = fixture.home.appending(path: "elsewhere/copilot")
        try fixture.makeSkill(at: "elsewhere/copilot/skills/moved", name: "moved")
        let library = Library(home: fixture.home, stateDirectory: fixture.home.appending(path: "state"),
                              environment: ["COPILOT_HOME": copilotHome.path])
        let location = try #require(await library.scan().skills.only?.locations.only)
        #expect(location.agents == [.copilot])
    }

    @Test func customAgentsAndFoldersComeFromSettings() async throws {
        let fixture = try TestHome()
        defer { fixture.cleanUp() }
        let registry = AgentRegistry()
        let library = Library(home: fixture.home, stateDirectory: fixture.home.appending(path: "state"),
                              environment: [:], registry: registry)
        try fixture.makeSkill(at: ".myagent/skills/mine", name: "mine")
        try fixture.makeSkill(at: "Shared Skills/team", name: "team")
        let custom = CustomAgent(name: "My Agent", globalDirectories: ["~/.myagent/skills"], projectDirectories: [".myagent/skills"])
        try await library.updateAgentSettings(AgentSettings(
            customAgents: [custom],
            customDirectories: [CustomDirectory(path: fixture.home.appending(path: "Shared Skills").path, agents: [.claude])]
        ))
        let catalog = await library.scan()
        #expect(catalog.skills.first { $0.id == "mine" }?.agents.map(\.rawValue) == ["custom-my-agent"])
        #expect(catalog.skills.first { $0.id == "team" }?.agents == [.claude])

        // Settings persist and reload into a fresh registry.
        let reloadedRegistry = AgentRegistry()
        let reopened = Library(home: fixture.home, stateDirectory: fixture.home.appending(path: "state"),
                               environment: [:], registry: reloadedRegistry)
        await reopened.loadAgentSettings()
        #expect(reloadedRegistry.customAgents.map(\.name) == ["My Agent"])
        await #expect(throws: AtlasError.self) {
            try await library.updateAgentSettings(AgentSettings(customDirectories: [CustomDirectory(path: "relative", agents: [.claude])]))
        }
    }

    @Test func detectsInstalledAgentsFromTheirConfigFolders() async throws {
        let fixture = try TestHome()
        defer { fixture.cleanUp() }
        try FileManager.default.createDirectory(at: fixture.home.appending(path: ".qwen"), withIntermediateDirectories: true)
        let statuses = await fixture.library.agentStatuses()
        #expect(statuses.first { $0.id == "qwen" }?.isDetected == true)
        #expect(statuses.first { $0.id == "trae" }?.isDetected == false)
        #expect(statuses.count == AgentRegistry.shared.all.count)
    }
}
