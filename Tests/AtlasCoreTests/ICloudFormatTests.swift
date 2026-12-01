import Foundation
import Testing
@testable import AtlasCore

/// One iCloud file per skill, and the move from the first format's one file per agent.
struct ICloudFormatTests {
    typealias Fixture = LibraryTests.Fixture

    /// Puts a first-format file in iCloud for `folder`, and a receipt for it on `mac`, as the first
    /// format left them after a clean sync.
    private func firstFormat(_ key: String, folder: URL, cloud: URL, on mac: Fixture) async throws {
        let skill = try CloudSkill(folder: folder)
        try skill.encoded().write(to: cloud.appending(path: key))
        var history = try await mac.library.loadHistory()
        history.iCloud = (history.iCloud ?? [:]).merging([key: .init(path: folder.path, digest: skill.digest)]) { $1 }
        try await mac.library.saveHistory(history)
    }

    private func text(_ url: URL) throws -> String { try String(contentsOf: url, encoding: .utf8) }

    @Test func movesPerAgentFilesToOneFilePerSkillWithoutLosingAVersion() async throws {
        let first = try Fixture()
        defer { first.cleanUp() }
        let second = try Fixture()
        defer { second.cleanUp() }
        let cloud = first.home.appending(path: "iCloud Library")
        try await first.library.prepareICloudFolder(cloud)
        try await second.library.prepareICloudFolder(cloud)

        // Both Macs synced pdf twice: the shared copy as Codex's, and a different Claude Code copy.
        for mac in [first, second] {
            let shared = try mac.makeSkill(at: ".agents/skills/pdf", name: "pdf")
            try mac.write("Shared version", to: shared.appending(path: "notes.md"))
            let claude = try mac.makeSkill(at: ".claude/skills/pdf", name: "pdf")
            try mac.write("Claude version", to: claude.appending(path: "notes.md"))
            try await firstFormat("codex--pdf.atlasskill", folder: shared, cloud: cloud, on: mac)
            try await firstFormat("claude--pdf.atlasskill", folder: claude, cloud: cloud, on: mac)
        }

        let moved = try await first.library.syncICloud()
        #expect(moved.migrated == 1)
        #expect(moved.issues.isEmpty && moved.conflicts.isEmpty)
        #expect(moved.count == 1)
        #expect(try CloudSkillStore(folder: cloud).keys().isEmpty)
        let kept = try #require(try CloudSkillStore(folder: cloud.appending(path: "Skills")).read(filename: "pdf.atlasskill"))
        let unpacked = first.home.appending(path: "unpacked")
        try kept.write(to: unpacked)
        #expect(try text(unpacked.appending(path: "notes.md")) == "Shared version")
        #expect(Set(kept.info?.agents ?? []) == ["claude", "codex"])
        #expect(kept.info?.folder == ".agents/skills/pdf")

        // The version not kept is in Earlier Versions, and the Claude Code folder is an ordinary copy now.
        let backup = try #require(await first.library.backups.versions(for: "pdf").first)
        #expect(backup.reason == .iCloud)
        #expect(try text(backup.packageFolder.appending(path: "notes.md")) == "Claude version")
        let locations = await first.library.scan(iCloudEnabled: true).skills.flatMap(\.locations)
        let claudeCopy = try #require(locations.first { $0.folder.path.hasSuffix(".claude/skills/pdf") })
        let sharedCopy = try #require(locations.first { $0.folder.path.hasSuffix(".agents/skills/pdf") })
        #expect(!claudeCopy.isICloudCopy)
        #expect(sharedCopy.isICloudManaged)
        #expect(try text(claudeCopy.folder.appending(path: "notes.md")) == "Claude version")

        // The other Mac moves its receipts across with no conflict, and keeps its own folders.
        let followed = try await second.library.syncICloud()
        #expect(followed.issues.isEmpty && followed.conflicts.isEmpty)
        let receipts = try await second.library.loadHistory().iCloud ?? [:]
        #expect(Array(receipts.keys) == ["pdf"])
        #expect(try text(second.home.appending(path: ".claude/skills/pdf/notes.md")) == "Claude version")

        // From now on an edit on either Mac reaches the other through the one file.
        try second.write("Edited on the second Mac", to: second.home.appending(path: ".agents/skills/pdf/notes.md"))
        #expect(try await second.library.syncICloud().issues.isEmpty)
        #expect(try await first.library.syncICloud().issues.isEmpty)
        #expect(try text(first.home.appending(path: ".agents/skills/pdf/notes.md")) == "Edited on the second Mac")
    }

    @Test func migrationRetainsFirstFormatFileEditedAfterItWasRead() throws {
        let mac = try Fixture()
        defer { mac.cleanUp() }
        let folder = try mac.makeSkill(at: ".agents/skills/pdf", name: "pdf")
        let original = try CloudSkill(folder: folder)
        let key = CloudSkillKey(agent: .codex, name: "pdf")
        let store = CloudSkillStore(folder: mac.home)
        try store.write(original, filename: key.filename, replacing: nil)
        try mac.write("A later revision", to: folder.appending(path: "notes.md"))
        let updated = try CloudSkill(folder: folder)
        try store.write(updated, filename: key.filename, replacing: original.digest)

        #expect(throws: AtlasError.self) { try store.remove(key, ifMatching: original.digest) }
        #expect(try store.read(key)?.digest == updated.digest)
        try store.remove(key, ifMatching: updated.digest)
        #expect(try store.keys().isEmpty)
    }

    @Test func aMacThatChangedItsCopyBeforeTheMoveGetsAConflict() async throws {
        let first = try Fixture()
        defer { first.cleanUp() }
        let second = try Fixture()
        defer { second.cleanUp() }
        let cloud = first.home.appending(path: "iCloud Library")
        try await first.library.prepareICloudFolder(cloud)
        try await second.library.prepareICloudFolder(cloud)
        for mac in [first, second] {
            let folder = try mac.makeSkill(at: ".agents/skills/pdf", name: "pdf")
            try await firstFormat("codex--pdf.atlasskill", folder: folder, cloud: cloud, on: mac)
        }
        _ = try await first.library.syncICloud()
        try first.write("First Mac", to: first.home.appending(path: ".agents/skills/pdf/notes.md"))
        _ = try await first.library.syncICloud()
        // The second Mac edited its copy while still on the first format.
        try second.write("Second Mac", to: second.home.appending(path: ".agents/skills/pdf/notes.md"))

        let report = try await second.library.syncICloud()
        let conflict = try #require(report.conflicts.first)
        #expect(conflict.name == "pdf")
        #expect(try text(second.home.appending(path: ".agents/skills/pdf/notes.md")) == "Second Mac")
    }

    @Test func installsForTheSameAgentsWithALinkWhereNeeded() async throws {
        let first = try Fixture()
        defer { first.cleanUp() }
        let second = try Fixture()
        defer { second.cleanUp() }
        let cloud = first.home.appending(path: "iCloud Library")
        try await first.library.prepareICloudFolder(cloud)
        try await second.library.prepareICloudFolder(cloud)
        // The sending Mac has one real copy in the shared folder and a link for Claude Code.
        let real = try first.makeSkill(at: ".agents/skills/tool", name: "tool")
        try FileManager.default.createDirectory(at: first.home.appending(path: ".claude/skills"), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: first.home.appending(path: ".claude/skills/tool"), withDestinationURL: real)
        // The receiving Mac has Claude Code too.
        try FileManager.default.createDirectory(at: second.home.appending(path: ".claude/skills"), withIntermediateDirectories: true)

        let summary = try await first.library.addAllToICloud(first.library.scan(iCloudEnabled: true).skills)
        #expect(summary.added == 1)
        let shared = try #require(try CloudSkillStore(folder: cloud.appending(path: "Skills")).read(filename: "tool.atlasskill"))
        #expect(shared.info?.agents.contains("claude") == true)

        let installed = try await second.library.syncICloud()
        #expect(installed.issues.isEmpty)
        let link = second.home.appending(path: ".claude/skills/tool")
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: link.path).hasSuffix(".agents/skills/tool"))
        #expect(FileManager.default.fileExists(atPath: second.home.appending(path: ".agents/skills/tool/SKILL.md").path))
    }

    @Test func addingACopyThatDiffersFromICloudBecomesAConflict() async throws {
        let first = try Fixture()
        defer { first.cleanUp() }
        let second = try Fixture()
        defer { second.cleanUp() }
        let cloud = first.home.appending(path: "iCloud Library")
        try await first.library.prepareICloudFolder(cloud)
        try await second.library.prepareICloudFolder(cloud)
        try first.makeSkill(at: ".agents/skills/pdf", name: "pdf")
        let other = try second.makeSkill(at: ".agents/skills/pdf", name: "pdf")
        try second.write("Different", to: other.appending(path: "notes.md"))
        let firstCopy = try #require(await first.library.scan().skills.first?.locations.first)
        try await first.library.addToICloud(firstCopy)
        let secondCopy = try #require(await second.library.scan().skills.first?.locations.first)
        try await second.library.addToICloud(secondCopy)

        let report = try await second.library.syncICloud()
        #expect(report.conflicts.count == 1)
        #expect(try text(other.appending(path: "notes.md")) == "Different")
    }

    @Test func firstSyncConflictClearsWhenExistingLocalCopyBecomesIdentical() async throws {
        let first = try Fixture()
        defer { first.cleanUp() }
        let second = try Fixture()
        defer { second.cleanUp() }
        let cloud = first.home.appending(path: "iCloud Library")
        try await first.library.prepareICloudFolder(cloud)
        try await second.library.prepareICloudFolder(cloud)

        try first.makeSkill(at: ".agents/skills/pdf", name: "pdf")
        let shared = try #require(await first.library.scan().skills.first?.locations.first)
        try await first.library.addToICloud(shared)
        let local = try second.makeSkill(at: ".agents/skills/pdf", name: "pdf")
        let notes = local.appending(path: "notes.md")
        try second.write("Only on this Mac", to: notes)
        #expect(try await second.library.syncICloud().conflicts.count == 1)

        try FileManager.default.removeItem(at: notes)
        let next = try await second.library.syncICloud()
        #expect(next.conflicts.isEmpty)
        #expect(next.states["pdf"] == .synced)
        #expect(try await second.library.loadHistory().iCloud?["pdf"]?.path == local.path)
    }

    @Test func twoMacsWritingAtOnceKeepTheNewestOnEveryMac() {
        let older = Date(timeIntervalSince1970: 1_000), newer = Date(timeIntervalSince1970: 2_000)
        #expect(Library.newestVersion([("a", older), ("b", newer), ("c", nil)]) == "b")
        // Same time: both Macs pick by digest, so they agree.
        #expect(Library.newestVersion([("b", newer), ("a", newer)]) == "b")
        #expect(Library.newestVersion([("a", newer), ("b", newer)]) == "b")
        #expect(Library.newestVersion([]) == nil)
    }

    @Test func oldStoppedNamesAreCarriedOverAndDroppedWhenInICloud() async throws {
        let mac = try Fixture()
        defer { mac.cleanUp() }
        let cloud = mac.home.appending(path: "iCloud Library")
        try await mac.library.prepareICloudFolder(cloud)
        let shared = try mac.makeSkill(at: ".agents/skills/pdf", name: "pdf")
        let location = try #require(await mac.library.scan().skills.first?.locations.first { $0.folder.path == shared.path })
        try await mac.library.addToICloud(location)
        // An older Atlas left first-format names in the stopped list: one now in iCloud, one gone.
        var history = try await mac.library.loadHistory()
        history.iCloudStopped = ["codex--pdf.atlasskill", "claude--gone.atlasskill"]
        try await mac.library.saveHistory(history)

        let report = try await mac.library.syncICloud()
        #expect(report.stopped == ["gone"])
        #expect(try await mac.library.loadHistory().iCloudStopped == ["gone"])
    }

    @Test func currentFormatFilesRoundTripWithTheSameDigest() throws {
        let mac = try Fixture()
        defer { mac.cleanUp() }
        let folder = try mac.makeSkill(at: ".agents/skills/pdf", name: "pdf")
        try mac.write("Notes with / slashes and \"quotes\"", to: folder.appending(path: "notes.md"))
        let skill = try CloudSkill(folder: folder)
        let info = CloudSkillInfo(folder: ".agents/skills/pdf", agents: ["codex"], changedBy: "Studio Mac",
                                  changedAt: Date(timeIntervalSince1970: 1_781_524_800))
        let data = try skill.with(info).encoded()
        let read = try CloudSkill(data: data)
        #expect(read.digest == skill.digest)
        #expect(read.info == info)
        #expect(try CloudSkill(data: skill.encoded()).info == nil)
    }
}

