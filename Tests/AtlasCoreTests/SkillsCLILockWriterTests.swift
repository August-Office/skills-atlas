import Foundation
import Testing
@testable import AtlasCore

struct SkillsCLIHashTests {
    /// The files below were installed with `skills add <folder> --copy` in a scratch project, first with
    /// skills@1.9.0 and again with skills@1.10.1 (run from the published package with a temporary HOME).
    /// Both wrote this same `computedHash` to `skills-lock.json`. The folder has a CRLF text file, a binary
    /// file with CRLF inside it (left alone), `metadata.json` (skipped), a script and non-ASCII text.
    @Test func computedHashMatchesAHashWrittenByTheRealCLI() throws {
        let home = try TestHome()
        defer { home.cleanUp() }
        let folder = home.home.appending(path: "demo")
        let files: [(String, Data)] = [
            ("SKILL.md", Data("---\nname: demo\ndescription: A demo skill for hash checks.\n---\n\n# Demo\r\nLine two with CRLF.\r\nUnicode: café ✓\n".utf8)),
            ("refs/a.md", Data("alpha\r\nbeta\n".utf8)),
            ("scripts/run.sh", Data("#!/bin/sh\necho hi\n".utf8)),
            ("refs/blob.bin", Data([0x00, 0x01, 0x0D, 0x0A, 0x02] + Array("binary".utf8))),
            ("metadata.json", Data(#"{"x":1}"#.utf8)),
            ("Zed.txt", Data("zeta".utf8)),
            ("b.txt", Data("bee".utf8)),
        ]
        for (path, data) in files {
            let url = folder.appending(path: path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url)
        }
        #expect(try SkillsCLILock.computedHash(of: folder) == "83fa7943dc1d23f0c609d18cc23b2a07b1541225ced3108c26db154ab64a2167")
    }
}

struct OrderedJSONTests {
    static let cliLock = """
    {
      "version": 3,
      "skills": {
        "pdf": {
          "source": "octo/skills",
          "sourceType": "github",
          "skillPath": "skills/pdf/SKILL.md",
          "note": "caf\\u00e9 \\"quoted\\" \\/ slash",
          "numbers": [
            1,
            2.50,
            -3e2,
            true,
            null
          ],
          "empty": {},
          "none": []
        }
      },
      "dismissed": {},
      "lastSelectedAgents": [
        "codex",
        "pi"
      ]
    }
    """

    @Test(arguments: [true, false])
    func roundTripsTheCLIFormatByteForByte(_ newline: Bool) throws {
        let text = Self.cliLock + (newline ? "\n" : "")
        let json = try OrderedJSON.parse(Data(text.utf8))
        #expect(json.serialized() + (newline ? "\n" : "") == text)
    }

    @Test func editsMembersTheWayJavaScriptAssignmentDoes() throws {
        var json = try OrderedJSON.parse(Data(Self.cliLock.utf8))
        let path = ["skills", "pdf"]
        json.setMember("sourceType", to: OrderedJSON.stringToken("git"), at: path)
        json.setMember("source", to: nil, at: path)
        json.setMember("commit", to: OrderedJSON.stringToken("abc"), at: path)
        let entry = try #require(json["skills"]?["pdf"])
        #expect(entry.members?.map(\.key) == ["sourceType", "skillPath", "note", "numbers", "empty", "none", "commit"])
        #expect(entry.string("sourceType") == "git")
        // Values nobody edited are written as they were read, odd escapes and numbers included.
        let text = json.serialized()
        #expect(text.contains("\"note\": \"caf\\u00e9 \\\"quoted\\\" \\/ slash\""))
        #expect(text.contains("2.50,") && text.contains("-3e2,"))
    }

    @Test(arguments: ["{not json", #"{"a":1,"a":2}"#, "", #"{"a":"#, "[1,2] trailing"])
    func rejectsDamagedFiles(_ text: String) {
        #expect(throws: (any Error).self) { try OrderedJSON.parse(Data(text.utf8)) }
    }

    @Test func escapesNewStringsLikeJSONStringify() {
        #expect(OrderedJSON.stringToken("a\"b\\c\nd\u{01}é") == #""a\"b\\c\nd\u0001é""#)
    }
}

/// Atlas updates and restores skills that the `skills` CLI installed, and keeps the CLI's lock in step.
struct SkillsCLILockSyncTests {
    let github = FakeGitHub([
        "skills/pdf/SKILL.md": skillText("pdf", body: "Version one"),
        "skills/pdf/notes.md": "Notes\n",
    ])
    let home: TestHome

    init() throws { home = try TestHome() }

    static let oldCommit = String(repeating: "a", count: 40)
    static let installedAt = "2026-01-01T00:00:00.000Z"
    static let updatedAt = "2026-01-02T03:04:05.678Z"

    struct Fixture {
        let client: GitHubClient
        let folder: URL
        let project: URL?
        let lock: URL
        let original: String
        let tree: String
    }

    var globalLockURL: URL { home.home.appending(path: ".agents/.skill-lock.json") }

    /// Installs `pdf` from the fake repository, then writes a lock in the CLI's format with unknown
    /// fields and a second skill that Atlas must not touch. `lock` can change the text first.
    func setUp(project: Bool = false, installedByAtlas: Bool = true, lock: ((String) -> String)? = nil) async throws -> Fixture {
        let (client, _) = github.client()
        let staged = try await GitHubSource.stage(GitHubReference("https://github.com/octo/skills/tree/main/skills/pdf")!, client: client)
        let projectURL = project ? home.home.appending(path: "project") : nil
        if let projectURL { try FileManager.default.createDirectory(at: projectURL, withIntermediateDirectories: true) }
        if installedByAtlas {
            _ = try await home.library.install(staged, agent: .codex, project: projectURL)
        } else {
            let destination = await home.library.destination(for: staged.manifest.name, agent: .codex, project: projectURL)
            try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
            try FileManager.default.copyItem(at: staged.folder, to: destination)
        }
        let skills = await home.library.scan(project: projectURL).skills
        let folder = try #require(skills.first?.locations.first).folder
        let tree = try #require(try GitHash.tree(of: folder))
        let text: String
        if project {
            let hash = try SkillsCLILock.computedHash(of: folder)
            text = """
            {
              "skills": {
                "other": {
                  "computedHash": "\(String(repeating: "0", count: 64))",
                  "source": "someone/else",
                  "sourceType": "github"
                },
                "pdf": {
                  "computedHash": "\(hash)",
                  "futureField": {
                    "list": [
                      1,
                      2
                    ]
                  },
                  "installMode": "copy",
                  "skillPath": "skills/pdf/SKILL.md",
                  "source": "octo/skills",
                  "sourceType": "github"
                }
              },
              "version": 2
            }

            """
        } else {
            text = """
            {
              "dismissed": {
                "findSkillsPrompt": true
              },
              "lastSelectedAgents": [
                "codex"
              ],
              "skills": {
                "other": {
                  "installedAt": "2026-02-02T00:00:00.000Z",
                  "skillFolderHash": "\(String(repeating: "0", count: 40))",
                  "source": "someone/else",
                  "sourceType": "github",
                  "sourceUrl": "https://github.com/someone/else.git",
                  "updatedAt": "2026-02-02T00:00:00.000Z"
                },
                "pdf": {
                  "commit": "\(Self.oldCommit)",
                  "futureField": {
                    "list": [
                      1,
                      2
                    ]
                  },
                  "installMode": "copy",
                  "installedAt": "\(Self.installedAt)",
                  "ref": "main",
                  "skillFolderHash": "\(tree)",
                  "skillPath": "skills/pdf/SKILL.md",
                  "source": "octo/skills",
                  "sourceType": "github",
                  "sourceUrl": "https://github.com/octo/skills.git",
                  "updatedAt": "\(Self.updatedAt)"
                }
              },
              "version": 3
            }

            """
        }
        let original = lock?(text) ?? text
        let url = projectURL.map { $0.appending(path: "skills-lock.json") } ?? globalLockURL
        try home.write(original, to: url)
        return Fixture(client: client, folder: folder, project: projectURL, lock: url, original: original, tree: tree)
    }

    func plan(_ fixture: Fixture) async throws -> UpdatePlan {
        github.set("skills/pdf/SKILL.md", skillText("pdf", body: "Version two"))
        github.set("skills/pdf/extra.md", "Extra\n")
        let skills = await home.library.scan(project: fixture.project).skills
        let candidates = await home.library.updateCandidates(in: skills, project: fixture.project)
        let status = try #require(await UpdateChecker(client: fixture.client).check(candidates).first)
        #expect(status.state == .updateAvailable)
        return try await UpdateChecker(client: fixture.client).plan(status)
    }

    func read(_ url: URL) throws -> String { try String(contentsOf: url, encoding: .utf8) }

    func location(_ fixture: Fixture) async throws -> SkillLocation {
        try #require(await home.library.scan(project: fixture.project).skills.first?.locations.first)
    }

    @Test func updateRewritesTheGlobalEntryInTheCLIsFormat() async throws {
        defer { home.cleanUp() }
        let fixture = try await setUp()
        let plan = try await plan(fixture)
        let newTree = try #require(plan.status.remoteTree)
        let newCommit = try #require(plan.staged.provenance.commit)
        #expect(newTree != fixture.tree && newCommit != Self.oldCommit)

        let outcome = try await home.library.applyUpdate(plan, decision: .update)
        #expect(outcome.lock == .updated(lock: abbreviate(globalLockURL.path)))
        #expect(outcome.lock.note?.contains("skills check") == true)

        let text = try read(fixture.lock)
        let stamp = try #require(text.firstMatch(of: /"updatedAt": "(\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}\.\d{3}Z)"\n    \}\n  \},\n  "version"/)).1
        // Only the three fields changed. Order, indentation, other skills and unknown fields are as they were.
        let expected = fixture.original
            .replacingOccurrences(of: fixture.tree, with: newTree)
            .replacingOccurrences(of: Self.oldCommit, with: newCommit)
            .replacingOccurrences(of: Self.updatedAt, with: String(stamp))
        #expect(text == expected)
        #expect(String(stamp) != Self.updatedAt)
        #expect(text.contains("\"installedAt\": \"\(Self.installedAt)\""))
        // Since skills 1.10.0 the CLI ends the global lock with a newline too.
        #expect(text.hasSuffix("}\n") && !text.hasSuffix("\n\n"))

        // Atlas reads it back as in step with the new files, and the update checker agrees.
        let entry = try #require(await home.library.skillsCLIEntries().first { $0.name == "pdf" })
        #expect(entry.skillFolderHash == newTree && entry.commit == newCommit)
        #expect(await home.library.skillsCLIHasLocalModifications(entry) == false)
        let skills = await home.library.scan().skills
        let after = try #require(await UpdateChecker(client: fixture.client).check(await home.library.updateCandidates(in: skills)).first)
        #expect(after.state == .upToDate)
    }

    @Test func reportsTheSkillsCLIAsInstallerAfterAtlasUpdatesItsCopy() async throws {
        defer { home.cleanUp() }
        let fixture = try await setUp(installedByAtlas: false)
        _ = try await home.library.applyUpdate(try await plan(fixture), decision: .update)
        let copy = try await location(fixture)
        #expect(await home.library.installationDetails(for: [copy])[copy.id]?.attribution == .skillsCLI)
    }

    @Test func rollbackAndItsUndoPutTheGlobalEntryBack() async throws {
        defer { home.cleanUp() }
        let fixture = try await setUp()
        let outcome = try await home.library.applyUpdate(try await plan(fixture), decision: .update)
        let updatedText = try read(fixture.lock)
        #expect(updatedText != fixture.original)

        let rolledBack = try await home.library.rollbackReportingLock(location: try await location(fixture), to: outcome.backup)
        #expect(rolledBack.lock == .updated(lock: abbreviate(globalLockURL.path)))
        // The lock is exactly what it was before the update, timestamp included.
        #expect(try read(fixture.lock) == fixture.original)
        let entry = try #require(await home.library.skillsCLIEntries().first { $0.name == "pdf" })
        #expect(await home.library.skillsCLIHasLocalModifications(entry) == false)

        let undo = try #require(rolledBack.backup)
        let undone = try await home.library.rollbackReportingLock(location: try await location(fixture), to: undo)
        #expect(undone.lock == .updated(lock: abbreviate(globalLockURL.path)))
        #expect(try read(fixture.lock) == updatedText)
    }

    @Test func backupsWithoutASnapshotGetValuesWorkedOutFromTheirFiles() async throws {
        defer { home.cleanUp() }
        let fixture = try await setUp()
        let outcome = try await home.library.applyUpdate(try await plan(fixture), decision: .update)
        // A backup made before Atlas saved lock snapshots has no `lock` in its manifest.
        let manifest = outcome.backup.folder.appending(path: "manifest.json")
        var object = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: manifest)) as? [String: Any])
        #expect(object.removeValue(forKey: "lock") != nil)
        try JSONSerialization.data(withJSONObject: object).write(to: manifest)
        let old = try #require(await home.library.versionHistory(for: try await location(fixture)).first)
        #expect(old.lock == nil)

        let report = try await home.library.rollbackReportingLock(location: try await location(fixture), to: old)
        #expect(report.lock == .updated(lock: abbreviate(globalLockURL.path)))
        let text = try read(fixture.lock)
        #expect(text.contains("\"skillFolderHash\": \"\(fixture.tree)\""))
        // The commit comes from the backup's own receipt (what Atlas installed), not from the old lock.
        let commit = try #require(old.receipt?.provenance?.commit)
        #expect(text.contains("\"commit\": \"\(commit)\"") && !text.contains(Self.oldCommit))
        #expect(text.contains("\"futureField\""))
    }

    @Test func updateRewritesTheProjectEntryAndRollbackRestoresIt() async throws {
        defer { home.cleanUp() }
        let fixture = try await setUp(project: true)
        let project = try #require(fixture.project)
        let plan = try await plan(fixture)
        let outcome = try await home.library.applyUpdate(plan, decision: .update)
        let lockPath = abbreviate(fixture.lock.path)
        #expect(outcome.lock == .updated(lock: lockPath))

        let oldHash = try #require(fixture.original.firstMatch(of: /"computedHash": "([0-9a-f]{64})",\n      "futureField"/)).1
        let newHash = try SkillsCLILock.computedHash(of: fixture.folder)
        let newCommit = try #require(plan.staged.provenance.commit)
        #expect(String(oldHash) != newHash)
        // The hash changes in place. The commit the entry never had lands in key order, as the CLI writes it.
        let expected = fixture.original.replacingOccurrences(
            of: "\"computedHash\": \"\(oldHash)\",\n      \"futureField\"",
            with: "\"commit\": \"\(newCommit)\",\n      \"computedHash\": \"\(newHash)\",\n      \"futureField\"")
        let text = try read(fixture.lock)
        #expect(text == expected)
        #expect(!text.contains("updatedAt"))
        let entry = try #require(await home.library.skillsCLIEntries(project: project).first { $0.name == "pdf" })
        #expect(entry.computedHash == newHash)
        #expect(await home.library.skillsCLIHasLocalModifications(entry) == false)
        // The CLI's own guard file is released and nothing else is left in the project.
        #expect(try FileManager.default.contentsOfDirectory(atPath: project.path).sorted() == [".agents", "skills-lock.json"])

        let rolledBack = try await home.library.rollbackReportingLock(location: try await location(fixture), to: outcome.backup)
        #expect(rolledBack.lock == .updated(lock: lockPath))
        #expect(try read(fixture.lock) == fixture.original)
    }

    @Test func projectCLIHashDistinguishesCleanAndEditedCopies() async throws {
        defer { home.cleanUp() }
        let fixture = try await setUp(project: true, installedByAtlas: false)
        let clean = try await plan(fixture)
        #expect(clean.status.localModifications == .unmodified)
        #expect(clean.localModifications == .unmodified)

        try home.write("Local notes", to: fixture.folder.appending(path: "notes.md"))
        let edited = try await UpdateChecker(client: fixture.client).plan(clean.status)
        #expect(edited.localModifications == .modified)
        #expect(edited.decisionPreservingLocalChanges == .keepBoth)
    }

    @Test func leavesLocksWithUnknownVersionsAlone() async throws {
        defer { home.cleanUp() }
        let fixture = try await setUp { $0.replacingOccurrences(of: "\"version\": 3", with: "\"version\": 4") }
        let outcome = try await home.library.applyUpdate(try await plan(fixture), decision: .update)
        guard case .skipped(let reason) = outcome.lock else { Issue.record("Expected the lock to be skipped"); return }
        #expect(reason.contains("version 4") && reason.contains("left alone"))
        #expect(outcome.lock.note?.hasSuffix("`skills check` may still report an update.") == true)
        #expect(try read(fixture.lock) == fixture.original)
        // The update itself went through.
        #expect(try read(try await location(fixture).file).contains("Version two"))

        let report = try await home.library.rollbackReportingLock(location: try await location(fixture), to: outcome.backup)
        guard case .skipped = report.lock else { Issue.record("Expected the lock to be skipped"); return }
        #expect(try read(fixture.lock) == fixture.original)
        #expect(try read(try await location(fixture).file).contains("Version one"))
    }

    @Test func leavesOlderGlobalLocksToTheCLI() async throws {
        defer { home.cleanUp() }
        let fixture = try await setUp { $0.replacingOccurrences(of: "\"version\": 3", with: "\"version\": 2") }
        let outcome = try await home.library.applyUpdate(try await plan(fixture), decision: .update)
        guard case .skipped(let reason) = outcome.lock else { Issue.record("Expected the lock to be skipped"); return }
        // skills 1.10.0 migrates a version 2 global lock when it next writes the lock; Atlas doesn't.
        #expect(reason.contains("version 2") && reason.contains("writes only version 3"))
        #expect(reason.contains("upgrades it the next time it writes the lock"))
        #expect(try read(fixture.lock) == fixture.original)
    }

    @Test func waitsForTheCLIsGuardFileOnTheGlobalLockToo() async throws {
        defer { home.cleanUp() }
        let fixture = try await setUp()
        // skills 1.10.0 takes `<lock>.lock` for global writes as well. A live guard keeps Atlas out.
        let guardFile = URL(fileURLWithPath: fixture.lock.path + ".lock")
        try home.write("", to: guardFile)
        let outcome = try await home.library.applyUpdate(try await plan(fixture), decision: .update)
        guard case .skipped(let reason) = outcome.lock else { Issue.record("Expected the lock to be skipped"); return }
        #expect(reason.contains("Another program is using the Skills CLI lock"))
        #expect(try read(fixture.lock) == fixture.original)
        #expect(FileManager.default.fileExists(atPath: guardFile.path))
    }

    @Test func leavesVersionOneProjectLocksToTheCLI() async throws {
        defer { home.cleanUp() }
        let fixture = try await setUp(project: true) { $0.replacingOccurrences(of: "\"version\": 2", with: "\"version\": 1") }
        let outcome = try await home.library.applyUpdate(try await plan(fixture), decision: .update)
        guard case .skipped(let reason) = outcome.lock else { Issue.record("Expected the lock to be skipped"); return }
        #expect(reason.contains("version 1"))
        #expect(try read(fixture.lock) == fixture.original)
    }

    @Test(arguments: ["{ \"version\": 3, \"skills\": ", "not json at all", "{\"version\": 3}", "{\"version\": 3, \"skills\": {\"pdf\": 1}, \"skills\": {}}"])
    func leavesDamagedLocksAlone(_ damaged: String) async throws {
        defer { home.cleanUp() }
        let fixture = try await setUp { _ in damaged }
        let outcome = try await home.library.applyUpdate(try await plan(fixture), decision: .update)
        guard case .skipped(let reason) = outcome.lock else { Issue.record("Expected the lock to be skipped"); return }
        #expect(reason.contains("damaged") && reason.contains("left it alone"))
        #expect(try read(fixture.lock) == damaged)
        #expect(try read(try await location(fixture).file).contains("Version two"))
        let report = try await home.library.rollbackReportingLock(location: try await location(fixture), to: outcome.backup)
        guard case .skipped = report.lock else { Issue.record("Expected the lock to be skipped"); return }
        #expect(try read(fixture.lock) == damaged)
    }

    @Test func doesNotTouchALockThatListsAnotherSource() async throws {
        defer { home.cleanUp() }
        let fixture = try await setUp {
            $0.replacingOccurrences(of: "\"source\": \"octo/skills\"", with: "\"source\": \"someone/else\"")
                .replacingOccurrences(of: "octo/skills.git", with: "someone/else.git")
        }
        let outcome = try await home.library.applyUpdate(try await plan(fixture), decision: .update)
        guard case .skipped(let reason) = outcome.lock else { Issue.record("Expected the lock to be skipped"); return }
        #expect(reason.contains("different source"))
        #expect(try read(fixture.lock) == fixture.original)
    }

    @Test func copiesThatAreNotInTheLockAreNotTracked() async throws {
        defer { home.cleanUp() }
        let fixture = try await setUp { $0.replacingOccurrences(of: "\"pdf\": {", with: "\"pdf-renamed\": {") }
        let outcome = try await home.library.applyUpdate(try await plan(fixture), decision: .update)
        #expect(outcome.lock == .notTracked)
        #expect(outcome.lock.note == nil)
        #expect(try read(fixture.lock) == fixture.original)
    }

    @Test func createsNoLockWhenThereIsNone() async throws {
        defer { home.cleanUp() }
        let (client, _) = github.client()
        let staged = try await GitHubSource.stage(GitHubReference("https://github.com/octo/skills/tree/main/skills/pdf")!, client: client)
        _ = try await home.library.install(staged, agent: .codex, project: nil)
        let folder = try #require(await home.library.scan().skills.first?.locations.first).folder
        #expect(await home.library.cliLockSnapshot(for: folder) == nil)
        let plan = try await plan(Fixture(client: client, folder: folder, project: nil, lock: globalLockURL, original: "", tree: ""))
        let outcome = try await home.library.applyUpdate(plan, decision: .update)
        #expect(outcome.lock == .notTracked)
        #expect(!FileManager.default.fileExists(atPath: globalLockURL.path))
    }

    @Test func writesThroughALinkedLockFileAndKeepsItsPermissions() async throws {
        defer { home.cleanUp() }
        let fixture = try await setUp()
        // Dotfile managers link the lock into a repository. The link must survive the rewrite.
        let target = home.home.appending(path: "dotfiles/skill-lock.json")
        try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: fixture.lock, to: target)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: target.path)
        try FileManager.default.createSymbolicLink(at: fixture.lock, withDestinationURL: target)

        let outcome = try await home.library.applyUpdate(try await plan(fixture), decision: .update)
        guard case .updated = outcome.lock else { Issue.record("Expected the lock to be updated"); return }
        #expect((try? FileManager.default.destinationOfSymbolicLink(atPath: fixture.lock.path)) == target.path)
        #expect(try read(target) != fixture.original)
        let mode = (try FileManager.default.attributesOfItem(atPath: target.path)[.posixPermissions] as? NSNumber)?.intValue
        #expect(mode == 0o600)
        #expect(try FileManager.default.contentsOfDirectory(atPath: target.deletingLastPathComponent().path) == ["skill-lock.json"])
    }

    @Test func aRepositoryNameContainingDotGitIsNotMangled() throws {
        let entry = try OrderedJSON.parse(Data(#"{"sourceType":"github","source":"","sourceUrl":"https://github.com/octo/site.github.io.git"}"#.utf8))
        #expect(Library.cliLockSourceProblem(entry, owner: "octo", repo: "site.github.io") == nil)
        #expect(Library.cliLockSourceProblem(entry, owner: "octo", repo: "site") != nil)
    }
}
