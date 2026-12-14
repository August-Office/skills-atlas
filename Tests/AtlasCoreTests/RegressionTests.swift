import Foundation
import Testing
@testable import AtlasCore

/// Regressions found by running AtlasCore and the CLI against edge-case fixture homes.
struct ScanRegressionTests {
    @Test func frontmatterDelimitersMayHaveTrailingWhitespace() throws {
        let manifest = try SkillManifest.read(Data("---  \nname: spaced\ndescription: Trailing spaces\n---\t\nBody\n".utf8), fallback: "folder")
        #expect(manifest.name == "spaced")
        #expect(manifest.warning == nil)
        let instructions = try SkillInstructions.read(Data("--- \nname: spaced\n--- \nBody".utf8))
        #expect(instructions.body == "Body")
        // A longer rule is not a delimiter.
        #expect(try SkillManifest.read(Data("----\nname: no\n----\n".utf8), fallback: "folder").name == "folder")
    }

    @Test func unreadableSkillFolderIsReportedNotSilentlyDropped() async throws {
        let fixture = try TestHome()
        let locked = try fixture.makeSkill(at: ".claude/skills/locked")
        try fixture.makeSkill(at: ".claude/skills/open", name: "open")
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: locked.path)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked.path)
            fixture.cleanUp()
        }
        let catalog = await fixture.library.scan()
        #expect(catalog.skills.map(\.id) == ["open"])
        #expect(catalog.issues.contains { $0.kind == .unreadableFolder && $0.path == locked.path })
    }

    /// `contentsOfDirectory(at:)` fails on a link to a folder, so a linked skills folder looked empty.
    @Test func linkedSkillsFolderAndNestedLinksAreScanned() async throws {
        let fixture = try TestHome()
        defer { fixture.cleanUp() }
        try fixture.makeSkill(at: "dotfiles/skills/one", name: "one")
        try fixture.makeSkill(at: "repo/group/two", name: "two")
        let manager = FileManager.default
        try manager.createDirectory(at: fixture.home.appending(path: ".claude"), withIntermediateDirectories: true)
        try manager.createSymbolicLink(at: fixture.home.appending(path: ".claude/skills"),
                                       withDestinationURL: fixture.home.appending(path: "dotfiles/skills"))
        try manager.createDirectory(at: fixture.home.appending(path: ".agents/skills"), withIntermediateDirectories: true)
        try manager.createSymbolicLink(at: fixture.home.appending(path: ".agents/skills/repo"),
                                       withDestinationURL: fixture.home.appending(path: "repo"))
        let catalog = await fixture.library.scan()
        #expect(catalog.skills.map(\.id) == ["one", "two"])
        let two = try #require(catalog.skills.last?.locations.first)
        #expect(two.folder.path == fixture.home.appending(path: ".agents/skills/repo/group/two").path)
        #expect(two.linked)
    }

    @Test func activityIsReadThroughALinkedHistoryFolder() async throws {
        let fixture = try ActivityFixture()
        defer { fixture.cleanUp() }
        try fixture.write(#"{"type":"assistant","timestamp":"2026-04-01T10:00:00Z","message":{"content":[{"type":"tool_use","id":"t1","name":"Skill","input":{"skill":"example"}}]}}"# + "\n" +
                          #"{"type":"user","message":{"content":[{"type":"tool_result","tool_use_id":"t1","content":"ok"}]}}"# + "\n",
                          to: "dotfiles/claude-projects/p/s.jsonl")
        try FileManager.default.createDirectory(at: fixture.url(".claude"), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: fixture.url(".claude/projects"), withDestinationURL: fixture.url("dotfiles/claude-projects"))
        let snapshot = try await fixture.library.refreshActivity(agents: [.claude])
        #expect(snapshot.buckets.map(\.successes) == [1])
    }

    /// Links are followed, so a link to a large tree must not make every scan crawl it.
    @Test func linkToALargeTreeIsWalkedWithinABudget() async throws {
        let fixture = try TestHome()
        defer { fixture.cleanUp() }
        for index in 0..<30 { try fixture.makeSkill(at: "big/group\(index)/s\(index)", name: "s\(index)") }
        let root = fixture.home.appending(path: ".agents/skills")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: root.appending(path: "big"), withDestinationURL: fixture.home.appending(path: "big"))
        let skillRoot = SkillRoot(url: root, agents: [.codex], scope: .personal, depth: 6)
        var issues: [ScanIssue] = []
        let found = await fixture.library.skillFolders(in: skillRoot, issues: &issues, maxFolders: 10)
        #expect(found.count < 10)
        #expect(issues.map(\.kind) == [.tooManyFolders])
        issues = []
        #expect(await fixture.library.skillFolders(in: skillRoot, issues: &issues).count == 30)
        #expect(issues.isEmpty)
    }

    /// Agent settings were read without following links, so a settings.json linked from a dotfiles
    /// repository was ignored and every plugin's state showed as unknown.
    @Test func linkedAgentSettingsAreRead() async throws {
        let fixture = try TestHome()
        defer { fixture.cleanUp() }
        let off = fixture.home.appending(path: "plugins/off")
        try fixture.makeSkill(at: "plugins/off/skills/beta", name: "beta")
        try fixture.writeJSON(["version": 2, "plugins": ["off@market": [["scope": "user", "installPath": off.path]]]],
                              to: ".claude/plugins/installed_plugins.json")
        try fixture.writeJSON(["enabledPlugins": ["off@market": false]], to: "dotfiles/claude/settings.json")
        try FileManager.default.createSymbolicLink(at: fixture.home.appending(path: ".claude/settings.json"),
                                                   withDestinationURL: fixture.home.appending(path: "dotfiles/claude/settings.json"))
        let catalog = await fixture.library.scan()
        #expect(catalog.skills.first { $0.id == "beta" }?.locations.first?.availability == .disabled)
    }
}

struct YAMLRegressionTests {
    /// Yams force-unwraps mapping keys as strings, so these used to crash the app during a scan.
    static let nonTextKeys = [
        "---\n[a]: b\nname: keyed\ndescription: Has a list key\n---\nBody\n",
        "---\nname: keyed\ndescription: Has a map key\nmetadata:\n  {a: b}: c\n  version: \"2\"\n---\nBody\n",
        "---\nname: keyed\ndescription: Has a set\nx: !!set {[a]: null}\n---\nBody\n",
    ]

    @Test(arguments: nonTextKeys) func nonTextMappingKeysAreSkipped(_ text: String) throws {
        let fixture = try TestHome()
        defer { fixture.cleanUp() }
        let manifest = try SkillManifest.read(Data(text.utf8), fallback: "folder")
        #expect(manifest.name == "keyed")
        _ = ManifestValidator.validate(Data(text.utf8), folderName: "keyed", paths: [])
        _ = fixture.library.validate(text: text, folderName: "keyed")
        #expect(SkillTemplate.yamlScalar("{[a]: b}") != "")
    }

    @Test func aliasExpansionIsBounded() throws {
        var lines = ["a0: &a0 [x, x, x, x, x, x, x, x, x, x]"]
        for level in 1...8 {
            lines.append("a\(level): &a\(level) [" + Array(repeating: "*a\(level - 1)", count: 10).joined(separator: ", ") + "]")
        }
        let yaml = lines.joined(separator: "\n")
        let text = "---\nname: laughs\ndescription: Many aliases\n\(yaml)\nhooks:\n  h: *a8\n---\nBody\n"
        let clock = ContinuousClock()
        let elapsed = try clock.measure {
            let manifest = try SkillManifest.read(Data(text.utf8), fallback: "folder")
            // Over budget: the fields can't be trusted, so the folder name stands in.
            #expect(manifest.name == "folder")
            _ = ManifestValidator.validate(Data(text.utf8), folderName: "laughs", paths: [])
        }
        #expect(elapsed < .seconds(5))
    }

    @Test func deepNestingDoesNotOverflowTheStack() throws {
        let depth = 5_000
        let text = "---\nname: deep\ndescription: Nested\nx: " + String(repeating: "[", count: depth) + String(repeating: "]", count: depth) + "\n---\n"
        _ = try? SkillManifest.read(Data(text.utf8), fallback: "folder")
        _ = ManifestValidator.validate(Data(text.utf8), folderName: "deep", paths: [])
    }
}

struct ProjectScanRegressionTests {
    /// Each nested scope used to rescan the whole personal library, which took about 20 s for a
    /// 2,000-skill library and a 20-package monorepo. The personal skill is recorded in the history
    /// only when its root is scanned, so the history shows whether it was walked.
    @Test func lockfileScansOnlyProjectRoots() async throws {
        let fixture = try TestHome()
        defer { fixture.cleanUp() }
        let personal = try fixture.makeSkill(at: ".claude/skills/personal", name: "personal")
        let project = fixture.home.appending(path: "mono")
        for index in 1...3 {
            try fixture.makeSkill(at: "mono/packages/p\(index)/.claude/skills/s\(index)", name: "s\(index)")
        }
        let lockfile = try await fixture.library.generateLockfile(project: project)
        #expect(lockfile.skills.map(\.name) == ["s1", "s2", "s3"])
        let history = try String(contentsOf: fixture.home.appending(path: "atlas-state/catalog.json"), encoding: .utf8)
        #expect(!history.contains(personal.lastPathComponent + "\\/SKILL.md"))
        #expect(history.contains("s1\\/SKILL.md"))

        // A full scan still finds both, and scan(projects:) still tags each project copy.
        let saved = try await fixture.library.addProject(folder: project)
        let catalog = await fixture.library.scan(projects: [saved])
        #expect(catalog.catalog.skills.map(\.id) == ["personal", "s1", "s2", "s3"])
        #expect(catalog.catalog.skills.filter { $0.id != "personal" }.allSatisfy { $0.locations.first?.projectID == saved.id })
    }
}

struct SpecialFileRegressionTests {
    /// The Skills CLI hash read every non-folder entry, so a FIFO blocked the Library actor forever.
    @Test(.timeLimit(.minutes(1))) func computedHashSkipsSpecialFiles() throws {
        let fixture = try TestHome()
        defer { fixture.cleanUp() }
        let folder = try fixture.makeSkill(at: "skill")
        let before = try SkillsCLILock.computedHash(of: folder)
        #expect(mkfifo(folder.appending(path: "pipe").path, 0o600) == 0)
        #expect(try SkillsCLILock.computedHash(of: folder) == before)
    }
}

struct HealthRegressionTests {
    /// Unfingerprinted packages were identified by the last 12 characters of their path, which is
    /// `/skills/many` for every agent's copy, so two different copies got the same item ID.
    @Test func oversizedCopiesGetDistinctItemIDs() async throws {
        let fixture = try TestHome()
        defer { fixture.cleanUp() }
        for root in [".claude", ".cursor"] {
            let folder = try fixture.makeSkill(at: "\(root)/skills/many", name: "many", body: "See [notes](missing.md) from \(root).")
            let files = folder.appending(path: "files")
            try FileManager.default.createDirectory(at: files, withIntermediateDirectories: true)
            for index in 0...PackageLimits.maxEntries {
                FileManager.default.createFile(atPath: files.appending(path: "\(index)").path, contents: nil)
            }
        }
        let catalog = await fixture.library.scan()
        #expect(catalog.skills.first?.locations.allSatisfy { $0.fingerprint == nil } == true)
        let report = try await fixture.library.health(for: catalog)
        let ids = report.items.map(\.id)
        #expect(ids.count == Set(ids).count)
        #expect(report.items.filter { $0.kind == .missingReferencedFile }.count == 2)
    }
}

struct EditorRegressionTests {
    /// Lines of a CRLF file end in "\r", so the frontmatter wasn't recognised and duplicating failed
    /// with "Atlas couldn’t rename the skill in its frontmatter".
    @Test func duplicatesCRLFSkills() async throws {
        let fixture = try TestHome()
        defer { fixture.cleanUp() }
        try fixture.write("---\r\nname: crlf\r\ndescription: Windows line endings\r\n---\r\n# Body\r\n",
                          to: fixture.home.appending(path: ".claude/skills/crlf/SKILL.md"))
        let location = try #require(await fixture.library.scan().skills.first?.locations.first)
        let copy = try await fixture.library.duplicate(location, as: "crlf-copy", agent: .claude, project: nil)
        let text = try String(contentsOf: copy.appending(path: "SKILL.md"), encoding: .utf8)
        #expect(text == "---\r\nname: crlf-copy\r\ndescription: Windows line endings\r\n---\r\n# Body\r\n")
        #expect(Library.replacingName(in: "\u{FEFF}---\nname: a\n---\n", with: "b") == "\u{FEFF}---\nname: b\n---\n")
    }

    @Test(arguments: ["\n", "\r\n", "\r"])
    func previewShowsOnlyTheMarkdownAndPreservesIndentation(_ newline: String) {
        let body = "    example code" + newline + newline
        let text = ["\u{FEFF}---", "name: example", "---  ", body].joined(separator: newline)
        #expect(SkillInstructions.markdownBody(in: text) == body)
        #expect(SkillInstructions.markdownBody(in: body) == body)
        #expect(SkillInstructions.markdownBody(in: "---" + newline + "unfinished") == "---" + newline + "unfinished")
    }

    @Test func editorExplainsUnclosedFrontmatter() throws {
        let fixture = try TestHome()
        defer { fixture.cleanUp() }
        let text = "---\r\nname: example\r\ndescription: An example\r\n"
        let problems = fixture.library.validate(text: text, folderName: "example")
        #expect(problems.count == 1)
        #expect(problems.first?.message.contains("closing") == true)
    }

    /// The editor rejected delimiters the scan accepts, and never saw YAML errors in CRLF text.
    @Test func editorReadsFrontmatterLikeTheScan() throws {
        let fixture = try TestHome()
        defer { fixture.cleanUp() }
        #expect(fixture.library.validate(text: "--- \nname: sp\ndescription: Trailing spaces\n---\nBody\n", folderName: "sp").isEmpty)
        let broken = fixture.library.validate(text: "---\r\nname: crlf\r\ndescription: Fine\r\nlist: [unclosed\r\n---\r\nBody\r\n",
                                              folderName: "crlf")
        #expect(broken.contains { $0.message.contains("isn’t valid YAML") })
        #expect(!fixture.library.validate(text: "# No frontmatter\n", folderName: "x").isEmpty)
        #expect(!fixture.library.validate(text: "---", folderName: "x").isEmpty)
    }
}
