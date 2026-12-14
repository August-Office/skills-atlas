import CryptoKit
import Foundation
import Testing
@testable import AtlasCore

// Updating a skill installed from a website: check, review, apply, receipt, backup, lock and restore.

private func digest(_ data: Data) -> String { "sha256:" + SHA256.hash(data: data).hex }
private let indexURL = "https://example.com/.well-known/agent-skills/index.json"
private let schemaURL = "https://schemas.agentskills.io/discovery/0.2.0/schema.json"

/// A website with one `skill-md` entry per `[name: file text]`. `served` overrides the bytes a file
/// is downloaded as, to prove the index digest is enforced.
private func site(_ skills: [String: String], served: [String: String] = [:]) -> StubTransport {
    let entries = skills.sorted { $0.key < $1.key }.map { name, text -> [String: Any] in
        ["name": name, "type": "skill-md", "description": "Test", "url": "/.well-known/agent-skills/\(name)/SKILL.md",
         "digest": digest(Data(text.utf8))]
    }
    let index = try! JSONSerialization.data(withJSONObject: ["$schema": schemaURL, "skills": entries])
    return StubTransport { request in
        if request.url?.absoluteString == indexURL { return (200, [:], index) }
        if let path = request.url?.path, let name = skills.keys.first(where: { path == "/.well-known/agent-skills/\($0)/SKILL.md" }) {
            return (200, [:], Data((served[name] ?? skills[name]!).utf8))
        }
        return (404, [:], Data())
    }
}

struct WebsiteUpdateTests {
    let home: TestHome
    let one = skillText("code-review", body: "One")
    let two = skillText("code-review", body: "Two")
    let globalLock = ".agents/.skill-lock.json"
    init() throws { home = try TestHome() }

    /// Installs `code-review` the way Import does and records it in the global Skills CLI lock.
    func install(_ name: String = "code-review", text: String? = nil) async throws -> SkillLocation {
        let text = text ?? one
        let source = try WellKnownSource(address: "https://example.com", transport: site([name: text]))
        let staged = try await source.stage(try #require(try await source.list().skills.first))
        _ = try await home.library.install(staged, agent: .codex, project: nil)
        return try #require(await home.library.scan().skills.flatMap(\.locations).first { $0.folder.lastPathComponent == name })
    }

    func writeLock(_ names: [String], text: String? = nil) throws {
        let entries = Dictionary(uniqueKeysWithValues: names.map { name in
            (name, ["source": "example.com", "sourceType": "well-known", "skillFolderHash": "",
                    "sourceBaseUrl": "https://example.com", "wellKnownDigest": digest(Data((text ?? one).utf8)),
                    "installedAt": "2026-01-01T00:00:00.000Z", "updatedAt": "2026-01-01T00:00:00.000Z"])
        })
        try home.writeJSON(["version": 3, "skills": entries], to: globalLock)
    }

    func statuses(_ transport: StubTransport) async -> [WellKnownUpdateStatus] {
        let skills = await home.library.scan().skills
        return await WellKnownUpdateChecker(transport: transport).check(await home.library.wellKnownUpdateCandidates(in: skills))
    }

    func lockEntry(_ name: String) throws -> [String: Any] {
        let data = try Data(contentsOf: home.home.appending(path: globalLock))
        let root = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        return try #require((root["skills"] as? [String: Any])?[name] as? [String: Any])
    }

    @Test func checksReviewsAndAppliesAWebsiteUpdate() async throws {
        defer { home.cleanUp() }
        let location = try await install()
        #expect(location.folder.path.contains("/.agents/skills/"))
        try writeLock(["code-review"])
        let before = try lockEntry("code-review")

        let site = site(["code-review": two])
        let status = try #require(await statuses(site).first)
        #expect(status.state == .updateAvailable && status.isUpdateWithoutLocalChanges)
        let newDigest = digest(Data(two.utf8))
        #expect(status.remoteDigest == newDigest)
        #expect(status.candidate.siteName == "example.com")

        let plan = try await WellKnownUpdateChecker(transport: site).plan(status)
        #expect(plan.localModifications == .unmodified && !plan.requiresDecision)
        #expect(plan.difference.modified.map(\.path) == ["SKILL.md"])
        #expect(plan.staged.provenance.contentHash == newDigest)

        let outcome = try await home.library.applyUpdate(plan, decision: .update)
        #expect(!outcome.droppedGitHubCLIMetadata)
        // The files, the receipt and the backup.
        #expect(try String(contentsOf: location.folder.appending(path: "SKILL.md"), encoding: .utf8).contains("Two"))
        let receipt = try #require(await home.library.receipt(for: location))
        #expect(receipt.provenance?.kind == .wellKnown && receipt.provenance?.contentHash == newDigest)
        let history = await home.library.versionHistory(for: location)
        #expect(history.contains { $0.id == outcome.backup.id })
        #expect(try String(contentsOf: outcome.backup.packageFolder.appending(path: "SKILL.md"), encoding: .utf8).contains("One"))

        // The CLI's entry: new digest and time, and nothing else changed (a website entry keeps an empty tree hash).
        #expect(outcome.lock == .updated(lock: abbreviate(home.home.appending(path: globalLock).path)))
        let after = try lockEntry("code-review")
        #expect(after["wellKnownDigest"] as? String == newDigest)
        #expect(after["updatedAt"] as? String != before["updatedAt"] as? String)
        #expect(after["skillFolderHash"] as? String == "" && after["installedAt"] as? String == before["installedAt"] as? String)
        #expect(Set(after.keys) == Set(before.keys))

        // Both Atlas and the CLI now see the copy as current.
        let again = try #require(await statuses(site).first)
        #expect(again.state == .upToDate && again.localModifications == .unmodified)
    }

    @Test func restoringTheBackupPutsBackTheFilesReceiptAndLockEntry() async throws {
        defer { home.cleanUp() }
        let location = try await install()
        try writeLock(["code-review"])
        let before = try lockEntry("code-review")
        let site = site(["code-review": two])
        let plan = try await WellKnownUpdateChecker(transport: site).plan(try #require(await statuses(site).first))
        let outcome = try await home.library.applyUpdate(plan, decision: .update)

        let restored = try await home.library.rollbackReportingLock(location: location, to: outcome.backup)
        #expect(try String(contentsOf: location.folder.appending(path: "SKILL.md"), encoding: .utf8).contains("One"))
        let receipt = try #require(await home.library.receipt(for: location))
        #expect(receipt.provenance?.contentHash == digest(Data(one.utf8)))
        #expect(restored.lock == .updated(lock: abbreviate(home.home.appending(path: globalLock).path)))
        let entry = try lockEntry("code-review")
        #expect(entry["wellKnownDigest"] as? String == digest(Data(one.utf8)))
        #expect(entry["updatedAt"] as? String == before["updatedAt"] as? String)
        // And the site is ahead of the restored copy again.
        #expect(try #require(await statuses(site).first).state == .updateAvailable)
    }

    @Test func aProjectLockGetsTheNewFileHashAndDigest() async throws {
        defer { home.cleanUp() }
        let project = home.home.appending(path: "project")
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        let source = try WellKnownSource(address: "https://example.com", transport: site(["code-review": one]))
        _ = try await home.library.install(try await source.stage(try #require(try await source.list().skills.first)), agent: .codex, project: project)
        let folder = project.appending(path: ".agents/skills/code-review")
        let oldHash = try SkillsCLILock.computedHash(of: folder)
        try home.writeJSON(["version": 2, "skills": ["code-review": [
            "source": "example.com", "sourceUrl": "https://example.com", "sourceType": "well-known",
            "computedHash": oldHash, "wellKnownDigest": digest(Data(one.utf8)),
        ]]], to: "project/skills-lock.json")

        let site = site(["code-review": two])
        let skills = await home.library.scan(project: project).skills
        let candidates = await home.library.wellKnownUpdateCandidates(in: skills, project: project)
        let status = try #require(await WellKnownUpdateChecker(transport: site).check(candidates).first)
        let plan = try await WellKnownUpdateChecker(transport: site).plan(status)
        let outcome = try await home.library.applyUpdate(plan, decision: .update)
        #expect(outcome.lock == .updated(lock: abbreviate(project.appending(path: "skills-lock.json").path)))

        let data = try Data(contentsOf: project.appending(path: "skills-lock.json"))
        let root = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let entry = try #require((root["skills"] as? [String: Any])?["code-review"] as? [String: Any])
        #expect(entry["computedHash"] as? String == (try SkillsCLILock.computedHash(of: folder)))
        #expect(entry["computedHash"] as? String != oldHash)
        #expect(entry["wellKnownDigest"] as? String == digest(Data(two.utf8)))
        #expect(entry["updatedAt"] == nil && entry["commit"] == nil)
    }

    @Test func leavesALockEntryFromAnotherSiteAlone() async throws {
        defer { home.cleanUp() }
        let location = try await install()
        try writeLock(["code-review"])
        var entry = try lockEntry("code-review")
        entry["sourceBaseUrl"] = "https://elsewhere.org"
        try home.writeJSON(["version": 3, "skills": ["code-review": entry]], to: globalLock)
        let site = site(["code-review": two])
        let plan = try await WellKnownUpdateChecker(transport: site).plan(try #require(await statuses(site).first))
        let outcome = try await home.library.applyUpdate(plan, decision: .update)
        guard case .skipped(let reason) = outcome.lock else { Issue.record("Expected the lock to be left alone"); return }
        #expect(reason.contains("different site"))
        #expect(try lockEntry("code-review")["wellKnownDigest"] as? String == digest(Data(one.utf8)))
        #expect(try String(contentsOf: location.folder.appending(path: "SKILL.md"), encoding: .utf8).contains("Two"))
    }

    @Test func refusesFilesThatDontMatchTheIndexDigest() async throws {
        defer { home.cleanUp() }
        let location = try await install()
        let tampered = site(["code-review": two], served: ["code-review": skillText("code-review", body: "Tampered")])
        let status = try #require(await statuses(tampered).first)
        #expect(status.state == .updateAvailable)
        await #expect(throws: (any Error).self) { try await WellKnownUpdateChecker(transport: tampered).plan(status) }
        #expect(try String(contentsOf: location.folder.appending(path: "SKILL.md"), encoding: .utf8).contains("One"))
    }

    @Test func aSiteWithoutChecksumsSaysSoAndCantBeUpdated() async throws {
        defer { home.cleanUp() }
        try home.makeSkill(at: ".agents/skills/legacy", name: "legacy")
        try writeLock(["legacy"])
        let legacy = StubTransport { request in
            if request.url?.path == "/.well-known/skills/index.json" {
                return (200, [:], try! JSONSerialization.data(withJSONObject: ["skills": [["name": "legacy", "files": ["SKILL.md"]]]]))
            }
            return (404, [:], Data())
        }
        let status = try #require(await statuses(legacy).first)
        guard case .failed(let message) = status.state else { Issue.record("Expected a failure"); return }
        #expect(message == "This site lists no checksums (it uses the older index format), so Atlas can’t check it.")
        #expect(!status.isUpdateWithoutLocalChanges)
        await #expect(throws: (any Error).self) { try await WellKnownUpdateChecker(transport: legacy).plan(status) }
    }

    @Test func updateAllTakesUnmodifiedWebsiteCopiesAndSkipsEditedOnes() async throws {
        defer { home.cleanUp() }
        let clean = try await install("clean", text: skillText("clean", body: "One"))
        let edited = try await install("edited", text: skillText("edited", body: "One"))
        let second = try await install("second", text: skillText("second", body: "One"))
        try home.write("my notes", to: edited.folder.appending(path: "notes.md"))
        // A copy only the CLI knows about has no receipt to compare with, so edits can't be ruled out.
        try home.makeSkill(at: ".agents/skills/lock-only", name: "lock-only", body: "One")
        try writeLock(["lock-only"], text: skillText("lock-only", body: "One"))

        let next = Dictionary(uniqueKeysWithValues: ["clean", "second", "edited", "lock-only"].map { ($0, skillText($0, body: "Two")) })
        let site = site(next)
        let all = await statuses(site)
        #expect(all.count == 4 && all.allSatisfy { $0.state == .updateAvailable })

        let selected = all.filter(\.isUpdateWithoutLocalChanges)
        #expect(Set(selected.map(\.candidate.location.folder.lastPathComponent)) == ["clean", "second"])
        #expect(all.first { $0.candidate.location.folder.lastPathComponent == "edited" }?.localModifications == .modified)
        #expect(all.first { $0.candidate.location.folder.lastPathComponent == "lock-only" }?.localModifications == .unknown)

        for status in selected {
            let plan = try await WellKnownUpdateChecker(transport: site).plan(status)
            try await home.library.applyUpdate(plan, decision: plan.decisionPreservingLocalChanges)
        }
        func text(_ location: SkillLocation) throws -> String { try String(contentsOf: location.folder.appending(path: "SKILL.md"), encoding: .utf8) }
        #expect(try text(clean).contains("Two") && text(second).contains("Two"))
        #expect(try text(edited).contains("One"))
        #expect(try String(contentsOf: edited.folder.appending(path: "notes.md"), encoding: .utf8) == "my notes")
        // Applying to an edited copy still takes an explicit decision.
        let editedPlan = try await WellKnownUpdateChecker(transport: site).plan(try #require(all.first { $0.candidate.location.folder.lastPathComponent == "edited" }))
        #expect(editedPlan.requiresDecision)
        await #expect(throws: (any Error).self) { try await home.library.applyUpdate(editedPlan, decision: .update) }
    }
}
