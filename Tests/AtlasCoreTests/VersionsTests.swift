import Foundation
import Testing
@testable import AtlasCore

struct TextDiffTests {
    @Test func producesUnifiedHunksWithContext() {
        let old = (1...20).map { "line \($0)" }
        var new = old
        new[4] = "changed 5"
        new.insert("inserted", at: 15)
        let hunks = TextDiff.hunks(old: old, new: new, context: 2)
        #expect(hunks.count == 2)
        #expect(hunks[0].header == "@@ -3,5 +3,5 @@")
        #expect(hunks[0].lines.map(\.kind) == [.context, .context, .removed, .added, .context, .context])
        #expect(hunks[0].lines[2].text == "line 5")
        #expect(hunks[1].lines.filter { $0.kind == .added }.map(\.text) == ["inserted"])
        #expect(TextDiff.hunks(old: old, new: old).isEmpty)
    }

    @Test func handlesEmptySides() {
        let added = TextDiff.hunks(old: "", new: "a\nb\n")
        #expect(added.count == 1)
        #expect(added[0].header == "@@ -0,0 +1,2 @@")
        let removed = TextDiff.hunks(old: "a\nb\n", new: "")
        #expect(removed[0].header == "@@ -1,2 +0,0 @@")
    }

    @Test(arguments: 0..<40)
    func editScriptReconstructsBothSides(_ seed: Int) {
        var generator = SeededGenerator(seed: UInt64(seed + 1))
        let alphabet = ["a", "b", "c", "d", "e"]
        let old = (0..<Int.random(in: 0...30, using: &generator)).map { _ in alphabet.randomElement(using: &generator)! }
        let new = (0..<Int.random(in: 0...30, using: &generator)).map { _ in alphabet.randomElement(using: &generator)! }
        let operations = TextDiff.edits(old, new)
        var rebuiltOld: [String] = [], rebuiltNew: [String] = []
        for operation in operations {
            switch operation {
            case .equal(let x, let y): rebuiltOld.append(old[x]); rebuiltNew.append(new[y]); #expect(old[x] == new[y])
            case .delete(let x): rebuiltOld.append(old[x])
            case .insert(let y): rebuiltNew.append(new[y])
            }
        }
        #expect(rebuiltOld == old)
        #expect(rebuiltNew == new)
        // Myers finds a shortest script: never longer than replacing everything.
        #expect(operations.filter { if case .equal = $0 { false } else { true } }.count <= old.count + new.count)
    }

    struct SeededGenerator: RandomNumberGenerator {
        var state: UInt64
        init(seed: UInt64) { state = seed }
        mutating func next() -> UInt64 {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return state
        }
    }
}

struct PackageComparisonTests {
    @Test func reportsAddedRemovedModifiedBinaryAndModeChanges() async throws {
        let home = try TestHome()
        defer { home.cleanUp() }
        let old = try home.makeSkill(at: "old/example", body: "One\nTwo\nThree")
        let new = try home.makeSkill(at: "new/example", body: "One\n2\nThree")
        try home.write("same", to: old.appending(path: "same.md"))
        try home.write("same", to: new.appending(path: "same.md"))
        try home.write("gone", to: old.appending(path: "removed.md"))
        try home.write("new", to: new.appending(path: "added.md"))
        try Data([0, 1, 2]).write(to: old.appending(path: "image.bin"))
        try Data([0, 1, 3]).write(to: new.appending(path: "image.bin"))
        try home.write("echo", to: old.appending(path: "run.sh"))
        try home.write("echo", to: new.appending(path: "run.sh"))
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: new.appending(path: "run.sh").path)

        let difference = try await home.library.compare(old, new)
        #expect(difference.unchangedCount == 1)
        #expect(difference.added.map(\.path) == ["added.md"])
        #expect(difference.removed.map(\.path) == ["removed.md"])
        #expect(difference.modified.map(\.path) == ["SKILL.md", "image.bin", "run.sh"])
        let skill = try #require(difference.files.first { $0.path == "SKILL.md" })
        #expect(skill.hunks.flatMap(\.lines).filter { $0.kind != .context }.map(\.text) == ["Two", "2"])
        let binary = try #require(difference.files.first { $0.path == "image.bin" })
        #expect(binary.isBinary && binary.hunks.isEmpty)
        let script = try #require(difference.files.first { $0.path == "run.sh" })
        #expect(script.executableChanged && script.hunks.isEmpty)
        #expect(try await home.library.compare(old, old).isIdentical)
    }
}

struct MatchCopiesTests {
    @Test func keepsEveryBackupFromTheSameMatch() async throws {
        let home = try TestHome()
        defer { home.cleanUp() }
        let sourceFolder = try home.makeSkill(at: ".cursor/skills/pdf", name: "pdf", body: "Keep this version")
        _ = try home.makeSkill(at: ".claude/skills/pdf", name: "pdf", body: "Claude version")
        let sharedFolder = try home.makeSkill(at: ".agents/skills/pdf", name: "pdf", body: "Shared version")
        let lockHash = String(repeating: "a", count: 40)
        try home.writeSkillLock(["pdf": ["source": "octo/skills", "sourceType": "github", "skillFolderHash": lockHash]])
        let skill = try #require(await home.library.scan().skills.first { $0.manifest.name == "pdf" })
        let source = try #require(skill.locations.first { $0.folder.path == sourceFolder.path })
        let policy = BackupPolicy(maxVersionsPerSkill: 1, maxTotalBytes: .max)
        let report = try await home.library.matchCopies(of: skill, to: source, policy: policy)

        #expect(report.failed.isEmpty)
        #expect(report.replaced.count == 2)
        let backups = await home.library.versionHistory(for: source)
        #expect(Set(backups.map(\.originalPath)) == Set(report.replaced.map { $0.folder.path }))
        let sharedBackup = try #require(backups.first { $0.originalPath == sharedFolder.path })
        #expect(sharedBackup.lock?.skillFolderHash == lockHash)
        let updated = await home.library.scan()
        let matchedSharedCopy = try #require(updated.skills.flatMap(\.locations).first { $0.folder.path == sharedFolder.path })
        try await home.library.rollbackReportingLock(location: matchedSharedCopy, to: sharedBackup)
        let lockEntry = try #require(await home.library.skillsCLIEntries().first { $0.name == "pdf" })
        #expect(lockEntry.skillFolderHash == lockHash)
    }
}

extension MatchCopiesTests {
    /// Keeping one version replaces a copy that syncs through iCloud, and the next sync carries it to the other Macs.
    @Test func replacesAnICloudCopyAndSyncsIt() async throws {
        let first = try LibraryTests.Fixture()
        defer { first.cleanUp() }
        let second = try LibraryTests.Fixture()
        defer { second.cleanUp() }
        let cloud = first.home.appending(path: "iCloud Library")
        let synced = try first.makeSkill(at: ".claude/skills/alpha", name: "alpha",
                                         contents: "---\nname: alpha\ndescription: Old\n---\nOld body\n")
        try await first.library.prepareICloudFolder(cloud)
        try await second.library.prepareICloudFolder(cloud)
        _ = try await first.library.addAllToICloud(first.library.scan(iCloudEnabled: true).skills, folder: cloud)
        _ = try await second.library.syncICloud(folder: cloud)
        let newer = try first.makeSkill(at: ".agents/skills/alpha", name: "alpha",
                                        contents: "---\nname: alpha\ndescription: New\n---\nNew body\n")

        let skill = try #require(await first.library.scan(iCloudEnabled: true).skills.first { $0.id == "alpha" })
        let cloudCopy = try #require(skill.locations.first { $0.folder.path == synced.path })
        #expect(cloudCopy.isICloudManaged)
        #expect(Skill.matchSkip(cloudCopy) == nil)
        #expect(Skill.matchSkip(cloudCopy, movingFolders: true) != nil)
        let source = try #require(skill.locations.first { $0.folder.path == newer.path })
        let report = try await first.library.matchCopies(of: skill, to: source)
        #expect(report.failed.isEmpty)
        #expect(report.replaced.map(\.folder.path) == [synced.path])

        let pushed = try await first.library.syncICloud(folder: cloud)
        #expect(pushed.issues.isEmpty)
        _ = try await second.library.syncICloud(folder: cloud)
        let other = try #require(await second.library.scan(iCloudEnabled: true).skills.first { $0.id == "alpha" }?.locations.first)
        #expect(other.manifest.description == "New")
    }
}

/// Installs a skill from a fake GitHub repository, then exercises updates, backups and rollback.
struct UpdateTests {
    let github = FakeGitHub([
        "skills/pdf/SKILL.md": skillText("pdf", body: "Version one"),
        "skills/pdf/notes.md": "Notes\n",
    ])
    let home: TestHome

    init() throws { home = try TestHome() }

    func installed() async throws -> (SkillLocation, GitHubClient) {
        let (client, _) = github.client()
        let staged = try await GitHubSource.stage(GitHubReference("https://github.com/octo/skills/tree/main/skills/pdf")!, client: client)
        _ = try await home.library.install(staged, agent: .claude, project: nil)
        return (try #require(await home.library.scan().skills.first?.locations.first), client)
    }

    func location() async throws -> SkillLocation {
        try #require(await home.library.scan().skills.first?.locations.first)
    }

    func status(_ client: GitHubClient) async throws -> UpdateStatus {
        let candidates = await home.library.updateCandidates(in: home.library.scan().skills)
        #expect(candidates.count == 1)
        let results = await confirmation("Reports each checked copy", expectedCount: candidates.count) { reported in
            await UpdateChecker(client: client).check(candidates) { batch in
                for entry in batch {
                    #expect(candidates.contains { $0.id == entry.id })
                    reported()
                }
            }
        }
        return try #require(results.first)
    }

    @Test func updatesAnUnmodifiedCopyAfterReviewAndKeepsABackup() async throws {
        defer { home.cleanUp() }
        let (original, client) = try await installed()
        #expect(try await status(client).state == .upToDate)

        github.set("skills/pdf/SKILL.md", skillText("pdf", body: "Version two"))
        github.set("skills/pdf/extra.md", "Extra\n")
        let status = try await status(client)
        #expect(status.state == .updateAvailable)
        #expect(status.localModifications == .unmodified)
        let plan = try await UpdateChecker(client: client).plan(status)
        #expect(!plan.requiresDecision)
        #expect(plan.difference.added.map(\.path) == ["extra.md"])
        #expect(plan.difference.modified.first?.hunks.first?.lines.contains { $0.kind == .added && $0.text == "Version two" } == true)

        let outcome = try await home.library.applyUpdate(plan, decision: plan.decisionPreservingLocalChanges)
        let updated = try await location()
        #expect(try String(contentsOf: updated.file, encoding: .utf8).contains("Version two"))
        #expect(updated.installedAt == original.installedAt)
        #expect(!updated.hasLocalModifications)
        #expect(await home.library.installationDetails(for: [updated])[updated.id]?.attribution == .atlas)
        let receipt = try #require(await home.library.receipt(for: updated))
        #expect(receipt.provenance?.tree == status.remoteTree)
        #expect(receipt.updatedAt != nil)
        #expect(outcome.backup.fingerprint == original.fingerprint)
        #expect(outcome.backup.reason == .update)
        #expect(!outcome.backup.pinned)
        #expect(try String(contentsOf: outcome.backup.packageFolder.appending(path: "SKILL.md"), encoding: .utf8).contains("Version one"))
        #expect(try await self.status(client).state == .upToDate)
        // No staging folders are left next to the skill.
        let siblings = try FileManager.default.contentsOfDirectory(atPath: updated.folder.deletingLastPathComponent().path)
        #expect(siblings == ["pdf"])
    }

    @Test func neverOverwritesLocalChangesWithoutADecision() async throws {
        defer { home.cleanUp() }
        let (original, client) = try await installed()
        try home.write(skillText("pdf", body: "My local edit"), to: original.file)
        github.set("skills/pdf/SKILL.md", skillText("pdf", body: "Version two"))

        let status = try await status(client)
        #expect(status.state == .updateAvailable)
        #expect(status.localModifications == .modified)
        let plan = try await UpdateChecker(client: client).plan(status)
        #expect(plan.requiresDecision)
        await #expect(throws: AtlasError.self) { try await home.library.applyUpdate(plan, decision: .update) }
        #expect(try String(contentsOf: original.file, encoding: .utf8).contains("My local edit"))

        let outcome = try await home.library.applyUpdate(plan, decision: plan.decisionPreservingLocalChanges)
        #expect(outcome.backup.pinned)
        #expect(outcome.backup.reason == .keepBoth)
        #expect(try String(contentsOf: outcome.backup.packageFolder.appending(path: "SKILL.md"), encoding: .utf8).contains("My local edit"))
        #expect(try String(contentsOf: original.file, encoding: .utf8).contains("Version two"))
    }

    @Test func updatePreparationUsesEditsOnDiskAfterTheCheck() async throws {
        defer { home.cleanUp() }
        let (original, client) = try await installed()
        let installedText = try String(contentsOf: original.file, encoding: .utf8)
        github.set("skills/pdf/SKILL.md", skillText("pdf", body: "Version two"))
        let cleanStatus = try await status(client)

        try home.write(skillText("pdf", body: "My local edit"), to: original.file)
        let editedPlan = try await UpdateChecker(client: client).plan(cleanStatus)
        #expect(editedPlan.localModifications == .modified)

        let editedStatus = try await status(client)
        try home.write(installedText, to: original.file)
        let cleanPlan = try await UpdateChecker(client: client).plan(editedStatus)
        #expect(cleanPlan.localModifications == .unmodified)
    }

    @Test func checksCaseDistinctRefsSeparately() async throws {
        defer { home.cleanUp() }
        let upper = FakeGitHub(["skills/pdf/SKILL.md": skillText("pdf", body: "Published version")])
        let lower = FakeGitHub(["skills/pdf/SKILL.md": skillText("pdf", body: "Development version")])
        let (upperClient, _) = upper.client()
        let (lowerClient, _) = lower.client()
        let upperReference = try #require(GitHubReference("https://github.com/octo/skills/tree/Release/skills/pdf"))
        let lowerReference = try #require(GitHubReference("https://github.com/octo/skills/tree/release/skills/pdf"))
        let upperPackage = try await GitHubSource.stage(upperReference, client: upperClient)
        let lowerPackage = try await GitHubSource.stage(lowerReference, client: lowerClient)
        _ = try await home.library.install(upperPackage, agent: .claude, project: nil)
        _ = try await home.library.install(lowerPackage, agent: .codex, project: nil)
        lower.set("skills/pdf/SKILL.md", skillText("pdf", body: "New development version"))
        let transport = StubTransport { request in
            if request.url?.lastPathComponent == "Release" { return upper.reply(request) }
            return lower.reply(request)
        }
        let candidates = await home.library.updateCandidates(in: home.library.scan().skills)
        let results = await UpdateChecker(client: GitHubClient(transport: transport)).check(candidates)

        #expect(results.first { $0.candidate.reference.ref == "Release" }?.state == .upToDate)
        #expect(results.first { $0.candidate.reference.ref == "release" }?.state == .updateAvailable)
        #expect(transport.apiRequests.count == 2)
    }

    @Test func failedUpdatesLeaveTheOriginalIntact() async throws {
        defer { home.cleanUp() }
        let (original, client) = try await installed()
        let before = await home.library.receipt(for: original)
        github.set("skills/pdf/SKILL.md", skillText("pdf", body: "Version two"))
        let plan = try await UpdateChecker(client: client).plan(try await status(client))

        // The staged version changes after review.
        try "tampered".write(to: plan.staged.folder.appending(path: "notes.md"), atomically: true, encoding: .utf8)
        await #expect(throws: AtlasError.self) { try await home.library.applyUpdate(plan, decision: .update) }
        var current = try await location()
        #expect(current.fingerprint == original.fingerprint)
        #expect(await home.library.receipt(for: current) == before)

        // The local copy changes after review.
        let fresh = try await UpdateChecker(client: client).plan(try await status(client))
        try home.write("new local file", to: original.folder.appending(path: "late.md"))
        await #expect(throws: AtlasError.self) { try await home.library.applyUpdate(fresh, decision: .overwriteLocalChanges) }
        current = try await location()
        #expect(try String(contentsOf: current.file, encoding: .utf8).contains("Version one"))
        let siblings = try FileManager.default.contentsOfDirectory(atPath: current.folder.deletingLastPathComponent().path)
        #expect(siblings == ["pdf"])
    }

    @Test func updateAndRestoreLeaveGitCheckoutsIntact() async throws {
        defer { home.cleanUp() }
        let (original, client) = try await installed()
        let saved = try await home.library.backUp(original)
        github.set("skills/pdf/SKILL.md", skillText("pdf", body: "Version two"))
        let plan = try await UpdateChecker(client: client).plan(try await status(client))

        // Package fingerprints intentionally exclude Git metadata. It can appear after review.
        let gitHead = original.folder.appending(path: ".git/HEAD")
        try home.write("ref: refs/heads/main", to: gitHead)
        await #expect(throws: AtlasError.self) { try await home.library.applyUpdate(plan, decision: .update) }
        #expect(FileManager.default.fileExists(atPath: gitHead.path))

        try home.write(skillText("pdf", body: "A checkout with changes"), to: original.file)
        try home.write("ref: refs/heads/main", to: gitHead)
        await #expect(throws: AtlasError.self) { try await home.library.rollbackReportingLock(location: try await location(), to: saved) }
        #expect(FileManager.default.fileExists(atPath: gitHead.path))
    }

    @Test func rollsBackAndCanUndoTheRollback() async throws {
        defer { home.cleanUp() }
        let (original, client) = try await installed()
        github.set("skills/pdf/SKILL.md", skillText("pdf", body: "Version two"))
        let plan = try await UpdateChecker(client: client).plan(try await status(client))
        let outcome = try await home.library.applyUpdate(plan, decision: .update)

        let updated = try await location()
        let history = await home.library.versionHistory(for: updated)
        #expect(history.map(\.id) == [outcome.backup.id])
        #expect(try await home.library.compare(updated, with: outcome.backup).modified.map(\.path) == ["SKILL.md"])

        let undo = try #require(try await home.library.rollbackReportingLock(location: updated, to: outcome.backup).backup)
        let restored = try await location()
        #expect(restored.fingerprint == original.fingerprint)
        #expect(try String(contentsOf: restored.file, encoding: .utf8).contains("Version one"))
        let receipt = try #require(await home.library.receipt(for: restored))
        #expect(receipt.restoredFrom == outcome.backup.id)
        #expect(receipt.fingerprint == original.fingerprint)
        #expect(receipt.provenance?.path == "skills/pdf")
        #expect(!restored.hasLocalModifications)
        #expect(undo.reason == .rollback)
        #expect(undo.fingerprint == updated.fingerprint)

        try await home.library.rollbackReportingLock(location: restored, to: undo)
        #expect(try String(contentsOf: try await location().file, encoding: .utf8).contains("Version two"))
    }

    @Test func prunesOldBackupsButKeepsPinnedOnes() async throws {
        defer { home.cleanUp() }
        let (original, _) = try await installed()
        let policy = BackupPolicy(maxVersionsPerSkill: 2, maxTotalBytes: .max)
        let pinned = try await home.library.backUp(original, pinned: true, policy: policy)
        var made: [BackupVersion] = []
        for index in 0..<4 {
            try home.write("revision \(index)", to: original.folder.appending(path: "notes.md"))
            made.append(try await home.library.backUp(try await location(), policy: policy))
        }
        let kept = await home.library.versionHistory(for: original)
        #expect(Set(kept.map(\.id)) == Set([pinned.id] + made.suffix(2).map(\.id)))
        #expect(kept.first?.id == made.last?.id)

        // A size cap removes the oldest unpinned backups first, never the newest.
        let tight = BackupPolicy(maxVersionsPerSkill: 10, maxTotalBytes: pinned.totalBytes + made[3].totalBytes)
        let newest = try await home.library.backUp(try await location(), policy: tight)
        let remaining = await home.library.backups.allVersions().map(\.id)
        #expect(Set(remaining) == [pinned.id, newest.id])
    }

    @Test func refusesToReplaceThroughALink() async throws {
        defer { home.cleanUp() }
        let (original, _) = try await installed()
        let link = home.home.appending(path: ".cursor/skills/pdf")
        try FileManager.default.createDirectory(at: link.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: original.folder)
        let linked = try #require(await home.library.scan().skills.first?.locations.first { $0.linked })
        let backup = try await home.library.backUp(original)
        await #expect(throws: AtlasError.self) { try await home.library.rollbackReportingLock(location: linked, to: backup) }
    }
}
