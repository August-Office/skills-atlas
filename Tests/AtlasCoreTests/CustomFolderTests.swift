import Foundation
import Testing
@testable import AtlasCore

struct CustomFolderTests {
    private func library(_ fixture: TestHome, registry: AgentRegistry = AgentRegistry()) -> Library {
        Library(home: fixture.home, stateDirectory: fixture.home.appending(path: "atlas-state"), environment: [:],
                registry: registry, applications: .none)
    }

    private func settingsFile(_ fixture: TestHome) -> URL { fixture.home.appending(path: "atlas-state/agents.json") }

    @Test func aFolderNamedForAnAgentIsScanned() async throws {
        let fixture = try TestHome()
        defer { fixture.cleanUp() }
        try fixture.makeSkill(at: "Dropbox/skills/shared-review", name: "shared-review")
        let library = library(fixture)
        var settings = AgentSettings()
        try settings.addFolder(fixture.home.appending(path: "Dropbox/skills/").path, readBy: .cursor)
        try await library.updateAgentSettings(settings)
        let location = try #require(await library.scan().skills.only?.locations.only)
        #expect(location.agents == [.cursor])
        #expect(location.scope == .personal)
    }

    @Test func aFolderCalledACustomAgentIsScannedAndListed() async throws {
        let fixture = try TestHome()
        defer { fixture.cleanUp() }
        try fixture.makeSkill(at: "team/skills/deploy", name: "deploy")
        let registry = AgentRegistry()
        let library = library(fixture, registry: registry)
        var settings = AgentSettings()
        try settings.addCustomAgent(named: "Team Bot", folder: fixture.home.appending(path: "team/skills").path)
        try await library.updateAgentSettings(settings)
        let skill = try #require(await library.scan().skills.only)
        #expect(skill.agents.map(\.rawValue) == ["custom-team-bot"])
        #expect(registry.customAgents.map(\.name) == ["Team Bot"])
    }

    @Test func customFolderDepthLimitsTheScan() async throws {
        let fixture = try TestHome()
        defer { fixture.cleanUp() }
        try fixture.makeSkill(at: "shared/group/nested", name: "nested")
        let library = library(fixture)
        var settings = AgentSettings()
        try settings.addFolder(fixture.home.appending(path: "shared").path, readBy: .cursor, depth: 1)
        try await library.updateAgentSettings(settings)
        #expect(await library.scan().skills.isEmpty)
        settings.customDirectories[0].depth = 2
        try await library.updateAgentSettings(settings)
        #expect(await library.scan().skills.count == 1)
    }

    @Test func overlappingPersonalFoldersIncludeEachAgentThatReadsTheCopy() async throws {
        let fixture = try TestHome()
        defer { fixture.cleanUp() }
        try fixture.makeSkill(at: ".agents/skills/team/review", name: "review")
        let library = library(fixture)
        var settings = AgentSettings()
        try settings.addFolder(fixture.home.appending(path: ".agents/skills/team").path, readBy: .claude)
        try await library.updateAgentSettings(settings)

        let location = try #require(await library.scan().skills.only?.locations.only)
        #expect(location.agents.contains(.codex))
        #expect(location.agents.contains(.claude))
        #expect(location.activityName == "review")
    }

    @Test func aCustomFolderDoesNotHidePluginOwnershipOfTheSameCopy() async throws {
        let fixture = try TestHome()
        defer { fixture.cleanUp() }
        let plugin = fixture.home.appending(path: "plugins/tools")
        try fixture.makeSkill(at: "plugins/tools/skills/review", name: "review")
        try fixture.writeJSON([
            "plugins": ["tools@market": [["installPath": plugin.path, "scope": "user"]]]
        ], to: ".claude/plugins/installed_plugins.json")
        let library = library(fixture)
        var settings = AgentSettings()
        try settings.addFolder(plugin.appending(path: "skills").path, readBy: .claude)
        try await library.updateAgentSettings(settings)

        let location = try #require(await library.scan().skills.only?.locations.only)
        #expect(location.scope == .plugin)
        #expect(location.origin == "tools@market")
        #expect(location.activityName == "tools:review")
        #expect(location.removalKind == nil)
    }

    @Test func removingAFolderStopsTheScan() async throws {
        let fixture = try TestHome()
        defer { fixture.cleanUp() }
        try fixture.makeSkill(at: "shared/one", name: "one")
        let library = library(fixture)
        var settings = AgentSettings()
        try settings.addFolder(fixture.home.appending(path: "shared").path, readBy: .claude)
        try await library.updateAgentSettings(settings)
        #expect(await library.scan().skills.count == 1)
        settings.removeFolder(settings.customDirectories[0].path)
        try await library.updateAgentSettings(settings)
        #expect(await library.scan().skills.isEmpty)
        #expect(try await library.agentSettings().customDirectories.isEmpty)
    }

    @Test func removingACustomAgentAlsoDropsItFromFolders() throws {
        var settings = AgentSettings()
        try settings.addCustomAgent(named: "Team Bot", folder: "/tmp/team")
        try settings.addFolder("/tmp/shared", readBy: .claude)
        settings.customDirectories[0].agents.append("custom-team-bot")
        settings.removeCustomAgent("custom-team-bot")
        #expect(settings.customAgents.isEmpty)
        #expect(settings.customDirectories[0].agents == ["claude"])
    }

    @Test func settingsSurviveARestart() async throws {
        let fixture = try TestHome()
        defer { fixture.cleanUp() }
        let first = library(fixture)
        var settings = AgentSettings()
        try settings.addFolder("/tmp/shared", readBy: .gemini, depth: 3)
        try settings.addCustomAgent(named: "Team Bot", folder: "~/team/skills")
        try await first.updateAgentSettings(settings)

        let registry = AgentRegistry()
        let second = library(fixture, registry: registry)
        #expect(await second.loadAgentSettings() == nil)
        #expect(try await second.agentSettings() == settings)
        #expect(registry.customAgents.map(\.name) == ["Team Bot"])
        #expect(registry.customDirectories.first?.depth == 3)
    }

    @Test func aFileWithoutAVersionStillLoads() async throws {
        let fixture = try TestHome()
        defer { fixture.cleanUp() }
        try fixture.write("""
            {"customAgents":[{"id":"custom-old","name":"Old","globalDirectories":["/tmp/old"],"projectDirectories":[]}],
             "customDirectories":[{"path":"/tmp/shared","agents":["claude"],"depth":2}]}
            """, to: settingsFile(fixture))
        let settings = try await library(fixture).agentSettings()
        #expect(settings.version == 1)
        #expect(settings.customAgents.map(\.name) == ["Old"])
        #expect(settings.customDirectories.first?.depth == 2)
    }

    @Test func aDamagedFileIsReportedAndNeverOverwritten() async throws {
        let fixture = try TestHome()
        defer { fixture.cleanUp() }
        let damaged = "{ not json at all"
        try fixture.write(damaged, to: settingsFile(fixture))
        let registry = AgentRegistry()
        let library = library(fixture, registry: registry)

        let problem = await library.loadAgentSettings()
        #expect(problem?.localizedDescription.contains("damaged") == true)
        #expect(problem?.localizedDescription.contains("left the file alone") == true)
        #expect(registry.customAgents.isEmpty)
        await #expect(throws: AtlasError.self) { try await library.agentSettings() }

        var settings = AgentSettings()
        try settings.addFolder("/tmp/shared", readBy: .claude)
        await #expect(throws: AtlasError.self) { try await library.updateAgentSettings(settings) }
        #expect(try String(contentsOf: settingsFile(fixture), encoding: .utf8) == damaged)
        // The scan still works with the built-in agents.
        try fixture.makeSkill(at: ".claude/skills/still-here", name: "still-here")
        #expect(await library.scan().skills.count == 1)
    }

    @Test func aNewerFileIsLeftAlone() async throws {
        let fixture = try TestHome()
        defer { fixture.cleanUp() }
        let newer = #"{"version":2,"customAgents":[],"customDirectories":[]}"#
        try fixture.write(newer, to: settingsFile(fixture))
        let library = library(fixture)
        await #expect(throws: AtlasError.self) { try await library.updateAgentSettings(AgentSettings()) }
        #expect(try String(contentsOf: settingsFile(fixture), encoding: .utf8) == newer)
    }

    @Test func invalidFoldersAndNamesAreRefused() throws {
        var settings = AgentSettings()
        #expect(throws: AtlasError.self) { try settings.addFolder("relative/path", readBy: .claude) }
        #expect(throws: AtlasError.self) { try settings.addFolder("/", readBy: .claude) }
        #expect(throws: AtlasError.self) { try settings.addCustomAgent(named: "   ", folder: "/tmp/x") }
        #expect(throws: AtlasError.self) { try settings.addCustomAgent(named: "!!!", folder: "/tmp/x") }
        #expect(throws: AtlasError.self) { try settings.addCustomAgent(named: "Bot", folder: "relative") }
        try settings.addCustomAgent(named: "Team Bot", folder: "/tmp/x")
        #expect(throws: AtlasError.self) { try settings.addCustomAgent(named: "team  bot", folder: "/tmp/y") }
        #expect(settings.customAgents.count == 1 && settings.customDirectories.isEmpty)
    }

    @Test func addingTheSameFolderTwiceJoinsAgentsAndRefusesRepeats() throws {
        var settings = AgentSettings()
        try settings.addFolder("/tmp/shared", readBy: .claude)
        try settings.addFolder("/tmp/shared/", readBy: .gemini)
        #expect(settings.customDirectories.count == 1)
        #expect(settings.customDirectories[0].agents == ["claude", "gemini"])
        #expect(throws: AtlasError.self) { try settings.addFolder("/tmp/shared", readBy: .claude) }
    }

    @Test func libraryRefusesRelativeFolders() async throws {
        let fixture = try TestHome()
        defer { fixture.cleanUp() }
        let library = library(fixture)
        let settings = AgentSettings(customAgents: [CustomAgent(name: "Bad", globalDirectories: ["relative"], projectDirectories: [])])
        await #expect(throws: AtlasError.self) { try await library.updateAgentSettings(settings) }
        #expect(!FileManager.default.fileExists(atPath: settingsFile(fixture).path))
    }

    @Test func theHomeFolderAndItsParentsAreRefused() throws {
        let fixture = try TestHome()
        defer { fixture.cleanUp() }
        let home = fixture.home
        var settings = AgentSettings()
        for path in [home.path, home.path + "/", "~/", "~/.", home.deletingLastPathComponent().path, "~/skills/../.."] {
            #expect(throws: AtlasError.self, "\(path)") { try settings.addFolder(path, readBy: .claude, home: home) }
        }
        #expect(throws: AtlasError.self) { try settings.addCustomAgent(named: "Bot", folder: "~/", home: home) }
        // A link to the home folder is the home folder.
        let link = home.deletingLastPathComponent().appending(path: "link-\(UUID().uuidString)")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: home)
        defer { try? FileManager.default.removeItem(at: link) }
        #expect(throws: AtlasError.self) { try settings.addFolder(link.path, readBy: .claude, home: home) }
        #expect(settings.customDirectories.isEmpty && settings.customAgents.isEmpty)
    }

    @Test func spellingsOfOneFolderAreOneEntry() throws {
        let fixture = try TestHome()
        defer { fixture.cleanUp() }
        let home = fixture.home
        var settings = AgentSettings()
        try settings.addFolder("~/shared/../shared", readBy: .claude, home: home)
        try settings.addFolder(home.appending(path: "shared").path, readBy: .gemini, home: home)
        #expect(settings.customDirectories.count == 1)
        #expect(settings.customDirectories[0].path == "~/shared")
        #expect(settings.customDirectories[0].agents == ["claude", "gemini"])
        #expect(throws: AtlasError.self) { try settings.addFolder("~/shared/", readBy: .claude, home: home) }
    }

    @Test func aHandEditedFileCannotMakeTheScanCrawlTheHomeFolder() async throws {
        let fixture = try TestHome()
        defer { fixture.cleanUp() }
        try fixture.makeSkill(at: "Documents/notes/stray", name: "stray")
        try fixture.write(
            #"{"version":1,"customAgents":[{"id":"custom-bot","name":"Bot","globalDirectories":["~/"],"projectDirectories":[]}],"customDirectories":[{"path":"~/","agents":["claude"],"depth":8}]}"#,
            to: settingsFile(fixture))
        let library = library(fixture)
        #expect(await library.loadAgentSettings() == nil)
        #expect(await library.scan().skills.isEmpty)
        var settings = try await library.agentSettings()
        await #expect(throws: AtlasError.self) { try await library.updateAgentSettings(settings) }
        settings = AgentSettings()
        try await library.updateAgentSettings(settings)
    }
}
