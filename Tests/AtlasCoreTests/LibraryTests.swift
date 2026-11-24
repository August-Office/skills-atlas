import Foundation
import Testing
@testable import AtlasCore

struct LibraryTests {
    @Test func discoversSharedLinkedAndAccountSkillsWithoutCountingTrash() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let skill = try fixture.makeSkill(at: ".agents/skills/example")
        let linked = fixture.home.appending(path: ".claude/skills/example")
        try FileManager.default.createDirectory(at: linked.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: linked, withDestinationURL: skill)
        try fixture.makeSkill(at: ".claude/skills/synced/cloud-skill", name: "cloud-skill")
        try fixture.makeSkill(at: ".claude/skills/.trash/old-skill", name: "old-skill")
        let result = await fixture.library.scan()

        #expect(result.issues.isEmpty)
        #expect(Set(result.skills.map(\.id)) == ["example", "cloud-skill"])
        let example = try #require(result.skills.first { $0.id == "example" })
        #expect(example.locations.count == 2)
        #expect(Set(example.agents) == Set(Agent.allCases))
        #expect(example.locations.contains { $0.linked })
        #expect(!example.hasDifferentInstructions)
        #expect(example.locations.allSatisfy { $0.installedAt == nil && !$0.canRemove })
        let synced = try #require(result.skills.first { $0.id == "cloud-skill" }?.locations.first)
        #expect(synced.scope == .account)
        #expect(synced.activityName == "anthropic-skills:cloud-skill")
    }

    @Test func pluginCacheIsScannedOnlyOnDemand() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        try fixture.makeSkill(at: ".agents/skills/example")
        try fixture.makeSkill(at: ".codex/plugins/cache/market/plugin/1.0/skills/cached", name: "cached")

        let startup = await fixture.library.scan()
        #expect(startup.skills.map(\.id) == ["example"])

        let expanded = await fixture.library.scan(includePluginCache: true)
        let cached = try #require(expanded.skills.first { $0.id == "cached" })
        #expect(cached.locations.first?.scope == .cache)
        #expect(expanded.skills.count == 2)
    }

    @Test func readsMetadataAndShowsDifferentFilesAcrossScopes() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        try fixture.makeSkill(at: ".agents/skills/example")
        let project = fixture.home.appending(path: "project")
        let folder = try fixture.makeSkill(
            at: "project/.cursor/skills/category/example",
            contents: """
                ---
                name: example
                description: >-
                  A description with
                  a second line.
                license: MIT
                metadata:
                  author: Example
                  version: "2.0"
                ---

                # Project instructions
                """.replacingOccurrences(of: "\n", with: "\r\n")
        )

        let result = await fixture.library.scan(project: project)
        let skill = try #require(result.skills.first)
        #expect(skill.hasDifferentInstructions)
        let location = try #require(skill.locations.first { $0.scope == .project })
        #expect(location.folder.path == folder.path)
        #expect(location.manifest.description == "A description with a second line.")
        #expect(location.manifest.version == "2.0")
        #expect(location.manifest.metadata["author"] == "Example")
        let instructions = try await fixture.library.instructions(for: location.file)
        #expect(instructions.body == "# Project instructions")
        #expect(instructions.frontmatter.hasPrefix("name: example"))
        #expect(location.agents == [.cursor])
        let rescanned = await fixture.library.scan(project: project)
        #expect(rescanned.skills.first?.firstSeen == skill.firstSeen)
    }

    @Test func copiesPackageAndKeepsReceiptWithoutReplacingDestination() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let folder = try fixture.makeSkill(at: "source/example")
        try fixture.write("Support file", to: folder.appending(path: "references/guide.md"))
        let started = Date()
        #expect(try await fixture.library.install(folder: folder, agent: .claude, project: nil) == "example")
        let reopened = Library(home: fixture.home, stateDirectory: fixture.state, environment: [:])
        let result = await reopened.scan()
        let location = try #require(result.skills.first?.locations.first)
        #expect(location.canRemove)
        let installed = try #require(location.installedAt)
        #expect(installed >= started)
        #expect(location.firstSeen == installed)
        #expect(location.origin == folder.path)
        let contents = await reopened.contents(folder: location.folder)
        #expect(Set(contents.files.map(\.path)) == ["SKILL.md", "references/guide.md"])

        await #expect(throws: AtlasError.self) {
            try await reopened.install(folder: folder, agent: .claude, project: nil)
        }
        #expect(try String(contentsOf: location.folder.appending(path: "references/guide.md"), encoding: .utf8) == "Support file")
        #expect(FileManager.default.fileExists(atPath: folder.path))
    }

    @Test func rejectsSymlinkedPackageEntriesWithoutPublishingPartialCopies() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let folder = try fixture.makeSkill(at: "source/example")
        try FileManager.default.createSymbolicLink(at: folder.appending(path: ".hidden-link"), withDestinationURL: fixture.home)
        await #expect(throws: AtlasError.self) {
            try await fixture.library.install(folder: folder, agent: .gemini, project: nil)
        }
        let result = await fixture.library.scan()
        #expect(result.skills.isEmpty)
    }

    @Test func refusesToTrashAnExternallyReplacedFolder() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let folder = try fixture.makeSkill(at: "source/example")
        _ = try await fixture.library.install(folder: folder, agent: .claude, project: nil)
        let before = await fixture.library.scan()
        let location = try #require(before.skills.first?.locations.first)
        try FileManager.default.moveItem(at: location.folder, to: fixture.home.appending(path: "previous"))
        try fixture.makeSkill(at: ".claude/skills/example")

        await #expect(throws: AtlasError.self) { try await fixture.library.moveToTrash(location) }
        let after = await fixture.library.scan()
        #expect(after.skills.first?.locations.first?.installedAt == nil)
        #expect(after.skills.first?.locations.first?.canRemove == false)
    }

    @Test func readsOnlySuccessfulClaudeCallsAndDeduplicatesRepeatedLogs() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        try fixture.makeSkill(at: ".claude/skills/example")
        let log = """
            {"type":"assistant","timestamp":"2026-04-01T10:00:00.000Z","message":{"model":"claude-sonnet","content":[{"type":"tool_use","id":"good","name":"Skill","input":{"skill":"example"}},{"type":"tool_use","id":"bad","name":"Skill","input":{"skill":"example"}},{"type":"tool_use","id":"unanswered","name":"Skill","input":{"skill":"example"}}]}}
            {"type":"user","message":{"content":[{"type":"tool_result","tool_use_id":"good"},{"type":"tool_result","tool_use_id":"bad","is_error":true}]}}
            {"type":"assistant","timestamp":"2026-04-02T10:00:00Z","message":{"model":"claude-opus","content":[{"type":"tool_use","id":"other","name":"Skill","input":{"skill":"example"}}]}}
            {"type":"user","message":{"content":[{"type":"tool_result","tool_use_id":"other"}]}}
            """
        try fixture.write(log, to: fixture.home.appending(path: ".claude/projects/project/history.jsonl"))
        try fixture.write(log, to: fixture.home.appending(path: ".claude/projects/project/fork.jsonl"))
        let report = try await fixture.library.readActivity(source: .claude)
        let scan = await fixture.library.scan()
        let skill = try #require(scan.skills.first)
        let models = report.activity(for: skill)
        #expect(report.scanned == 2)
        #expect(models.map(\.model) == ["claude-opus", "claude-sonnet"])
        #expect(models.map(\.count) == [1, 1])
    }

    @Test func readsGeminiCallsWithModelAndIgnoresRewoundOrFailedCalls() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        try fixture.makeSkill(at: ".gemini/skills/example")
        let log = """
            {"id":"one","type":"gemini","timestamp":"2026-04-01T10:00:00Z","model":"gemini-flash","toolCalls":[{"name":"activate_skill","id":"ok","status":"success","args":{"name":"example"}},{"name":"activate_skill","id":"failed","status":"error","args":{"name":"example"}}]}
            {"id":"two","type":"gemini","timestamp":"2026-04-01T11:00:00Z","model":"gemini-pro","toolCalls":[{"name":"activate_skill","id":"removed","status":"success","args":{"name":"example"}}]}
            {"$rewindTo":"one"}
            """
        try fixture.write(log, to: fixture.home.appending(path: ".gemini/tmp/project/chats/session-1.jsonl"))
        let legacy = """
            {"messages":[{"id":"legacy","type":"gemini","timestamp":"2026-04-01T10:00:00Z","model":"gemini-flash","toolCalls":[{"name":"activate_skill","id":"legacy","status":"success","args":{"name":"example"}}]}]}
            """
        try fixture.write(legacy, to: fixture.home.appending(path: ".gemini/tmp/project/chats/session-2.json"))
        let report = try await fixture.library.readActivity(source: .gemini)
        let scan = await fixture.library.scan()
        let skill = try #require(scan.skills.first)
        let models = report.activity(for: skill)
        #expect(report.scanned == 2)
        #expect(models.map(\.agent) == [.gemini])
        #expect(models.map(\.model) == ["gemini-flash"])
        #expect(models.map(\.count) == [2])
    }

    private struct Fixture {
        let home: URL
        var state: URL { home.appending(path: "atlas-state") }
        let library: Library

        init() throws {
            home = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
                .appending(path: "skills-atlas-tests-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
            library = Library(home: home, stateDirectory: home.appending(path: "atlas-state"), environment: [:])
        }

        @discardableResult
        func makeSkill(at relative: String, name: String = "example", contents: String? = nil) throws -> URL {
            let folder = home.appending(path: relative)
            let manifest = contents ?? "---\nname: \(name)\ndescription: Test instructions\n---\n# Instructions\n"
            try write(manifest, to: folder.appending(path: "SKILL.md"))
            return folder
        }

        func write(_ content: String, to url: URL) throws {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try content.write(to: url, atomically: true, encoding: .utf8)
        }

        func cleanUp() { try? FileManager.default.removeItem(at: home) }
    }
}
