import Foundation
import Testing
@testable import AtlasCore

struct AgentStateTests {
    private func library(_ fixture: TestHome, environment: [String: String] = [:], registry: AgentRegistry = AgentRegistry(),
                         applications: ApplicationLookup = .none) -> Library {
        Library(home: fixture.home, stateDirectory: fixture.home.appending(path: "atlas-state"), environment: environment,
                registry: registry, applications: applications)
    }

    private func makeFolder(_ fixture: TestHome, _ relative: String) throws {
        try FileManager.default.createDirectory(at: fixture.home.appending(path: relative), withIntermediateDirectories: true)
    }

    private func states(_ library: Library) async -> [String: AgentState] {
        Dictionary(uniqueKeysWithValues: await library.agentStatuses().map { ($0.id, $0.state) })
    }

    // Agents with an app in /Applications can be found on the Mac running the tests, so these tests
    // use agents that only have a config folder, and a custom agent for bundle and command checks.

    @Test func configuredInstalledAndSupported() async throws {
        let fixture = try TestHome()
        defer { fixture.cleanUp() }
        try makeFolder(fixture, ".qwen/skills")
        try makeFolder(fixture, ".roo")
        let states = await states(library(fixture))
        #expect(states["qwen"] == .configured)
        #expect(states["roo"] == .installed)
        #expect(states["cline"] == .supported)
        #expect(states["openHands"] == .supported)
    }

    @Test func skillsFolderAloneDoesNotMakeAnAgentDetected() async throws {
        let fixture = try TestHome()
        defer { fixture.cleanUp() }
        // The shared folder exists, but neither agent that reads it is on this Mac.
        try fixture.makeSkill(at: ".agents/skills/shared", name: "shared")
        let statuses = await library(fixture).agentStatuses()
        for id in ["qwen", "roo"] {
            let status = try #require(statuses.first { $0.id == id })
            #expect(status.state == .supported)
            #expect(status.hasSkillFolder)
            #expect(!status.isDetected)
        }
    }

    @Test func customAgentsAreConfiguredOrNotDetected() async throws {
        let fixture = try TestHome()
        defer { fixture.cleanUp() }
        let registry = AgentRegistry()
        let library = library(fixture, registry: registry)
        var settings = AgentSettings()
        try settings.addCustomAgent(named: "Present", folder: fixture.home.appending(path: "present/skills").path)
        try settings.addCustomAgent(named: "Missing", folder: fixture.home.appending(path: "missing/skills").path)
        try await library.updateAgentSettings(settings)
        try makeFolder(fixture, "present/skills")
        let states = await states(library)
        #expect(states["custom-present"] == .configured)
        #expect(states["custom-missing"] == .notDetected)
    }

    private func probe(commands: [String] = [], bundleIDs: [String] = []) -> AgentDefinition {
        AgentDefinition(
            agent: Agent("probe"), name: "Probe", symbol: "questionmark", support: .custom, globalRoots: [.home(".probe/skills")],
            projectRoots: [], personalInstall: .home(".probe/skills"), projectInstall: ".probe/skills",
            detection: AgentDetection(bundleIDs: bundleIDs, commands: commands)
        )
    }

    @Test func foundByACommandOnThePath() async throws {
        let fixture = try TestHome()
        defer { fixture.cleanUp() }
        let bin = fixture.home.appending(path: "bin")
        try fixture.write("#!/bin/sh\n", to: bin.appending(path: "probe-cli"))
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: bin.appending(path: "probe-cli").path)
        // A file that isn't executable and a folder with the right name don't count.
        try fixture.write("", to: bin.appending(path: "plain-file"))
        try makeFolder(fixture, "bin/folder-name")
        let registry = AgentRegistry()
        registry.setCustomAgents([probe(commands: ["probe-cli"])])
        #expect(await states(library(fixture, environment: ["PATH": bin.path], registry: registry))["probe"] == .installed)
        for name in ["plain-file", "folder-name", "missing"] {
            registry.setCustomAgents([probe(commands: [name])])
            #expect(await states(library(fixture, environment: ["PATH": bin.path], registry: registry))["probe"] == .notDetected, "\(name)")
        }
        // Without PATH nothing is searched.
        registry.setCustomAgents([probe(commands: ["probe-cli"])])
        #expect(await states(library(fixture, registry: registry))["probe"] == .notDetected)
    }

    @Test func noPathMeansNoCommandSearch() async throws {
        let fixture = try TestHome()
        defer { fixture.cleanUp() }
        #expect(Discovery(home: fixture.home, environment: [:], registry: AgentRegistry(), applications: .none).commandSearchPath.isEmpty)
        let usual = Discovery(home: fixture.home, environment: ["PATH": "/usr/bin:relative:/usr/bin"], registry: AgentRegistry(),
                              applications: .none).commandSearchPath.map(\.path)
        #expect(usual.first == "/usr/bin" && usual.filter { $0 == "/usr/bin" }.count == 1)
        #expect(usual.contains("/opt/homebrew/bin") && !usual.contains("relative"))
    }

    @Test func foundByBundleIdentifier() async throws {
        let fixture = try TestHome()
        defer { fixture.cleanUp() }
        let registry = AgentRegistry()
        registry.setCustomAgents([probe(bundleIDs: ["test.probe.app"])])
        let lookup = ApplicationLookup { $0 == "test.probe.app" ? URL(fileURLWithPath: "/Volumes/Tools/Probe.app") : nil }
        #expect(await states(library(fixture, registry: registry, applications: lookup))["probe"] == .installed)
        #expect(await states(library(fixture, registry: registry, applications: .none))["probe"] == .notDetected)
    }

    @Test func environmentOverrideMovesDetection() async throws {
        let fixture = try TestHome()
        defer { fixture.cleanUp() }
        try makeFolder(fixture, "elsewhere/copilot/skills")
        let states = await states(library(fixture, environment: ["COPILOT_HOME": fixture.home.appending(path: "elsewhere/copilot").path]))
        #expect(states["copilot"] == .configured)
    }
}
