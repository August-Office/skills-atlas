import Foundation
import Testing
@testable import AtlasCore

/// The pieces that keep an idle app cheap: sync passes that find nothing to do, scans that agree
/// with Foundation about file identity, and catalogs that compare equal when nothing changed.
struct IdleWorkTests {
    @Test func syncSkipsItsReadsWhileNothingChanged() async throws {
        let first = try LibraryTests.Fixture()
        defer { first.cleanUp() }
        let second = try LibraryTests.Fixture()
        defer { second.cleanUp() }
        let cloud = first.home.appending(path: "iCloud Library")
        _ = try first.makeSkill(at: ".agents/skills/alpha", name: "alpha")
        try await first.library.prepareICloudFolder(cloud)
        try await second.library.prepareICloudFolder(cloud)
        _ = try await first.library.addAllToICloud(first.library.scan(iCloudEnabled: true).skills, folder: cloud)

        let pulled = try await second.library.syncICloud(folder: cloud)
        #expect(pulled.libraryChanged)
        // The first clean pass after a change may still record receipts; the one after is a no-op.
        _ = try await second.library.syncICloud(folder: cloud)
        let idle = try await second.library.syncICloud(folder: cloud)
        #expect(!idle.libraryChanged)
        #expect(idle.count == pulled.count && idle.issues.isEmpty && idle.downloading == 0)
    }

    @Test func syncNoticesALocalEditAfterAnIdlePass() async throws {
        let first = try LibraryTests.Fixture()
        defer { first.cleanUp() }
        let second = try LibraryTests.Fixture()
        defer { second.cleanUp() }
        let cloud = first.home.appending(path: "iCloud Library")
        let skill = try first.makeSkill(at: ".agents/skills/alpha", name: "alpha")
        try await first.library.prepareICloudFolder(cloud)
        try await second.library.prepareICloudFolder(cloud)
        _ = try await first.library.addAllToICloud(first.library.scan(iCloudEnabled: true).skills, folder: cloud)
        _ = try await second.library.syncICloud(folder: cloud)
        _ = try await first.library.syncICloud(folder: cloud)
        _ = try await first.library.syncICloud(folder: cloud)

        // An edit on this Mac has to reach iCloud even though the last pass was idle.
        try first.write("---\nname: alpha\ndescription: Edited here\n---\nNew body\n", to: skill.appending(path: "SKILL.md"))
        _ = try await first.library.syncICloud(folder: cloud)
        _ = try await second.library.syncICloud(folder: cloud)
        let copy = try #require(await second.library.scan(iCloudEnabled: true).skills.first { $0.id == "alpha" }?.locations.first)
        #expect(copy.manifest.description == "Edited here")
    }

    @Test func syncNoticesAnICloudChangeAfterAnIdlePass() async throws {
        let first = try LibraryTests.Fixture()
        defer { first.cleanUp() }
        let second = try LibraryTests.Fixture()
        defer { second.cleanUp() }
        let cloud = first.home.appending(path: "iCloud Library")
        _ = try first.makeSkill(at: ".agents/skills/alpha", name: "alpha")
        _ = try second.makeSkill(at: ".claude/skills/beta", name: "beta")
        try await first.library.prepareICloudFolder(cloud)
        try await second.library.prepareICloudFolder(cloud)
        _ = try await first.library.addAllToICloud(first.library.scan(iCloudEnabled: true).skills, folder: cloud)
        _ = try await first.library.syncICloud(folder: cloud)
        _ = try await first.library.syncICloud(folder: cloud)

        // Another Mac shares a skill; the idle first Mac must pick it up on its next pass.
        _ = try await second.library.addAllToICloud(second.library.scan(iCloudEnabled: true).skills, folder: cloud)
        let report = try await first.library.syncICloud(folder: cloud)
        #expect(report.libraryChanged)
        let names = Set(await first.library.scan(iCloudEnabled: true).skills.map(\.manifest.name))
        #expect(names.contains("beta"))
    }

    @Test func identityMatchesWhatFoundationReports() throws {
        let fixture = try LibraryTests.Fixture()
        defer { fixture.cleanUp() }
        let folder = try fixture.makeSkill(at: ".agents/skills/alpha", name: "alpha")
        let identity = try #require(FileIdentity(folder))
        let attributes = try FileManager.default.attributesOfItem(atPath: folder.path)
        #expect(identity.volume == (attributes[.systemNumber] as? NSNumber)?.uint64Value)
        #expect(identity.inode == (attributes[.systemFileNumber] as? NSNumber)?.uint64Value)
        // Exact equality: saved history compares identities, so a one-bit difference would reset dates.
        #expect(identity.created == attributes[.creationDate] as? Date)
        #expect(FileIdentity(folder.appending(path: "missing")) == nil)
    }

    @Test func directoryNamesListsEntriesWithoutDots() throws {
        let fixture = try LibraryTests.Fixture()
        defer { fixture.cleanUp() }
        let folder = try fixture.makeSkill(at: ".agents/skills/alpha", name: "alpha")
        try fixture.write("x", to: folder.appending(path: ".hidden"))
        try fixture.write("x", to: folder.appending(path: "._SKILL.md"))
        #expect(try directoryNames(atPath: folder.path).sorted() == [".hidden", "SKILL.md"])
        #expect(throws: (any Error).self) { try directoryNames(atPath: folder.appending(path: "nope").path) }
    }

    @Test func rescanOfAnUnchangedLibraryIsEqual() async throws {
        let fixture = try LibraryTests.Fixture()
        defer { fixture.cleanUp() }
        _ = try fixture.makeSkill(at: ".agents/skills/alpha", name: "alpha")
        _ = try fixture.makeSkill(at: ".claude/skills/beta", name: "beta")
        let first = await fixture.library.scan()
        let second = await fixture.library.scan()
        #expect(first == second)

        _ = try fixture.makeSkill(at: ".claude/skills/gamma", name: "gamma")
        #expect(await fixture.library.scan() != second)
    }

    @Test func linkedCopiesShareOneInventoryWalk() async throws {
        let fixture = try LibraryTests.Fixture()
        defer { fixture.cleanUp() }
        let real = try fixture.makeSkill(at: ".agents/skills/alpha", name: "alpha")
        let claude = fixture.home.appending(path: ".claude/skills")
        try FileManager.default.createDirectory(at: claude, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: claude.appending(path: "alpha"), withDestinationURL: real)
        let skill = try #require(await fixture.library.scan().skills.first { $0.id == "alpha" })
        let fingerprints = Set(skill.locations.compactMap(\.fingerprint))
        #expect(skill.locations.count == 2 && fingerprints.count == 1)
    }
}
