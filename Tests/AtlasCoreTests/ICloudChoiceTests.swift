import Foundation
import Testing
@testable import AtlasCore

/// Choosing what syncs, sync states, and removing a skill from every Mac.
struct ICloudChoiceTests {
    typealias Fixture = LibraryTests.Fixture

    private func text(_ url: URL) throws -> String { try String(contentsOf: url, encoding: .utf8) }
    private func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }
    private func skillsInCloud(_ cloud: URL) throws -> Set<String> {
        Set(try CloudSkillStore(folder: cloud.appending(path: "Skills")).filenames().compactMap(CloudSkillFile.name(of:)))
    }

    @Test func automaticSharingLeavesNestedAndExcludedSkillsOut() async throws {
        let mac = try Fixture()
        defer { mac.cleanUp() }
        let cloud = mac.home.appending(path: "iCloud Library")
        try await mac.library.prepareICloudFolder(cloud)
        try mac.makeSkill(at: ".agents/skills/alpha", name: "alpha")
        try mac.makeSkill(at: ".agents/skills/beta", name: "beta")
        try mac.makeSkill(at: ".claude/skills/bundle/skills/nested", name: "nested")

        let skills = await mac.library.scan().skills
        let choices = try await mac.library.iCloudChoices(skills)
        #expect(choices.map(\.name) == ["alpha", "beta", "nested"])
        let nestedChoice = try #require(choices.first { $0.name == "nested" })
        #expect(nestedChoice.isNested)
        #expect(choices.allSatisfy { !$0.isSynced })

        // Leaving beta unchecked keeps it out of automatic sharing; nested is out by default.
        let failures = await mac.library.applyICloudChoices(add: [], stop: [], exclude: ["beta"])
        #expect(failures.isEmpty)
        let summary = try await mac.library.addAllToICloud(skills)
        #expect(summary.added == 1)
        #expect(try skillsInCloud(cloud) == ["alpha"])

        // Checking them shares them, nested included, and the next pass reports them synced.
        let nested = try #require(choices.first { $0.name == "nested" }?.location)
        let beta = try #require(choices.first { $0.name == "beta" }?.location)
        #expect(await mac.library.applyICloudChoices(add: [nested, beta], stop: [], exclude: []).isEmpty)
        #expect(try skillsInCloud(cloud) == ["alpha", "beta", "nested"])
        let report = try await mac.library.syncICloud()
        #expect(report.states == ["alpha": .synced, "beta": .synced, "nested": .synced])
        #expect(try await mac.library.iCloudChoices(skills).allSatisfy(\.isSynced))

        // Unchecking a synced skill takes it out of iCloud and keeps the folder.
        #expect(await mac.library.applyICloudChoices(add: [], stop: ["beta"], exclude: []).isEmpty)
        #expect(try skillsInCloud(cloud) == ["alpha", "nested"])
        #expect(exists(mac.home.appending(path: ".agents/skills/beta/SKILL.md")))
        #expect(try await mac.library.syncICloud().stopped.contains("beta"))
    }

    @Test func removingFromEveryMacTrashesUnchangedCopiesAndKeepsChangedOnes() async throws {
        let first = try Fixture()
        defer { first.cleanUp() }
        let second = try Fixture()
        defer { second.cleanUp() }
        let third = try Fixture()
        defer { third.cleanUp() }
        let cloud = first.home.appending(path: "iCloud Library")
        for mac in [first, second, third] { try await mac.library.prepareICloudFolder(cloud) }
        // The first Mac shares a skill with a link for Claude Code; the others install it.
        let real = try first.makeSkill(at: ".agents/skills/pdf", name: "pdf")
        try FileManager.default.createDirectory(at: first.home.appending(path: ".claude/skills"), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: first.home.appending(path: ".claude/skills/pdf"), withDestinationURL: real)
        for mac in [second, third] {
            try FileManager.default.createDirectory(at: mac.home.appending(path: ".claude/skills"), withIntermediateDirectories: true)
        }
        _ = try await first.library.addAllToICloud(first.library.scan(iCloudEnabled: true).skills)
        _ = try await second.library.syncICloud()
        _ = try await third.library.syncICloud()
        let secondCopy = second.home.appending(path: ".agents/skills/pdf")
        let secondLink = second.home.appending(path: ".claude/skills/pdf")
        #expect(exists(secondCopy.appending(path: "SKILL.md")))
        #expect((try? FileManager.default.destinationOfSymbolicLink(atPath: secondLink.path)) != nil)
        // The third Mac changes its copy before the removal reaches it.
        try third.write("Kept on the third Mac", to: third.home.appending(path: ".agents/skills/pdf/notes.md"))

        let synced = try #require(await first.library.scan(iCloudEnabled: true).skills.flatMap(\.locations)
            .first { $0.folder.path == real.path && $0.isICloudManaged })
        try await first.library.removeFromICloudEverywhere(synced)
        #expect(try skillsInCloud(cloud).isEmpty)

        let removed = try await second.library.syncICloud()
        defer { for item in removed.trashedItems { try? FileManager.default.removeItem(at: item) } }
        #expect(removed.removedElsewhere == ["pdf"])
        #expect(!exists(secondCopy))
        #expect((try? FileManager.default.destinationOfSymbolicLink(atPath: secondLink.path)) == nil)
        #expect(removed.stopped.contains("pdf"))

        let kept = try await third.library.syncICloud()
        #expect(kept.removedElsewhere.isEmpty)
        #expect(kept.issues.count == 1)
        #expect(try text(third.home.appending(path: ".agents/skills/pdf/notes.md")) == "Kept on the third Mac")

        // Neither Mac shares it again on its own, but adding it by hand overrides the removal.
        let auto = try await third.library.addAllToICloud(third.library.scan(iCloudEnabled: true).skills)
        #expect(auto.added == 0)
        let thirdCopy = try #require(await third.library.scan().skills.flatMap(\.locations)
            .first { $0.folder.path.hasSuffix(".agents/skills/pdf") })
        try await third.library.addToICloud(thirdCopy)
        #expect(try skillsInCloud(cloud) == ["pdf"])
        #expect(try !CloudSkillStore(folder: cloud.appending(path: "Skills")).filenames().contains("pdf.removed"))
    }

    @Test func expiredRemovalKeepsLocalFilesAndStopsSyncing() async throws {
        let mac = try Fixture()
        defer { mac.cleanUp() }
        let cloud = mac.home.appending(path: "iCloud Library")
        try await mac.library.prepareICloudFolder(cloud)
        let folder = try mac.makeSkill(at: ".agents/skills/pdf", name: "pdf")
        let location = try #require(await mac.library.scan().skills.first?.locations.first)
        try await mac.library.addToICloud(location)
        let store = CloudSkillStore(folder: cloud.appending(path: "Skills"))
        try store.remove(filename: "pdf.atlasskill")
        let marker = try CloudRemoval(digest: CloudSkill(folder: folder).digest, removedBy: nil,
                                      removedAt: AtlasClock.now.addingTimeInterval(-CloudRemoval.lifetime - 60))
        try store.writeRemoval(marker, for: "pdf")

        let report = try await mac.library.syncICloud()
        defer { for item in report.trashedItems { try? FileManager.default.removeItem(at: item) } }
        #expect(report.removedElsewhere.isEmpty)
        #expect(report.stopped.contains("pdf"))
        #expect(exists(folder.appending(path: "SKILL.md")))
        #expect(!exists(store.folder.appending(path: "pdf.removed")))
    }

    @Test func unreadableRemovalRetainsReceiptUntilMarkerCanBeProcessed() async throws {
        let mac = try Fixture()
        defer { mac.cleanUp() }
        let cloud = mac.home.appending(path: "iCloud Library")
        try await mac.library.prepareICloudFolder(cloud)
        let folder = try mac.makeSkill(at: ".agents/skills/pdf", name: "pdf")
        let location = try #require(await mac.library.scan().skills.first?.locations.first)
        try await mac.library.addToICloud(location)
        let store = CloudSkillStore(folder: cloud.appending(path: "Skills"))
        try store.remove(filename: "pdf.atlasskill")
        try mac.write("invalid", to: store.folder.appending(path: "pdf.removed"))

        let deferred = try await mac.library.syncICloud()
        #expect(!deferred.issues.isEmpty)
        #expect(try await mac.library.loadHistory().iCloud?["pdf"] != nil)
        #expect(exists(folder.appending(path: "SKILL.md")))

        let marker = try CloudRemoval(digest: CloudSkill(folder: folder).digest, removedBy: nil, removedAt: AtlasClock.now)
        try store.writeRemoval(marker, for: "pdf")
        let processed = try await mac.library.syncICloud()
        defer { for item in processed.trashedItems { try? FileManager.default.removeItem(at: item) } }
        #expect(processed.removedElsewhere == ["pdf"])
        #expect(try await mac.library.loadHistory().iCloud?["pdf"] == nil)
    }

    @Test func undoingARemovalFromEveryMacSharesTheSkillAgain() async throws {
        let first = try Fixture()
        defer { first.cleanUp() }
        let second = try Fixture()
        defer { second.cleanUp() }
        let cloud = first.home.appending(path: "iCloud Library")
        for mac in [first, second] { try await mac.library.prepareICloudFolder(cloud) }
        let folder = try first.makeSkill(at: ".agents/skills/pdf", name: "pdf")
        let location = try #require(await first.library.scan().skills.first?.locations.first)
        try await first.library.addToICloud(location)
        _ = try await second.library.syncICloud()

        let synced = try #require(await first.library.scan(iCloudEnabled: true).skills.first?.locations.first { $0.isICloudManaged })
        // A synced copy can take Health fixes (in place) but not be moved or trashed as a spare.
        #expect(synced.canBeFixedByAtlas && synced.keepsFolderForICloud)
        let (trashed, record) = try await first.library.recordedMoveToTrash(synced, everyMac: true)
        defer { if let trashed { try? FileManager.default.removeItem(at: trashed) } }
        #expect(record.removedFromEveryMac == "pdf")
        #expect(try skillsInCloud(cloud).isEmpty)
        let change = ChangeRecord(kind: .removal, skillID: "pdf", skillName: "pdf", payload: .removal(record))
        try await first.library.recordChange(change)

        try await first.library.undoChange(change, iCloudEnabled: true)
        #expect(exists(folder.appending(path: "SKILL.md")))
        #expect(try skillsInCloud(cloud) == ["pdf"])
        #expect(try !CloudSkillStore(folder: cloud.appending(path: "Skills")).filenames().contains("pdf.removed"))
        let history = try await first.library.loadHistory()
        #expect(history.iCloud?["pdf"]?.path == folder.standardizedFileURL.path)
        #expect(history.iCloudStopped?.contains("pdf") != true)
        // The other Mac hadn't acted on the removal yet, so it keeps its copy and syncs on.
        let report = try await second.library.syncICloud()
        #expect(report.removedElsewhere.isEmpty && report.issues.isEmpty)
        #expect(exists(second.home.appending(path: ".agents/skills/pdf/SKILL.md")))
    }
}
