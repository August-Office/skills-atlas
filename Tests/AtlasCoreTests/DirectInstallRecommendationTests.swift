import Foundation
import Testing
@testable import AtlasCore

struct DirectInstallRecommendationTests {
    @Test func reinstallRecordsAnExistingLocalCopyAndKeepsABackup() async throws {
        let home = try TestHome()
        defer { home.cleanUp() }
        let folder = try home.makeSkill(at: ".claude/skills/example")
        let supportingFile = folder.appending(path: "guide.md")
        try Data("Local edits".utf8).write(to: supportingFile)
        let original = try #require(await home.library.scan().skills.first?.locations.first)
        let fingerprint = try #require(original.fingerprint)
        #expect(original.canReinstallInPlace)

        try await home.library.reinstall(original, reviewedFingerprint: fingerprint)

        let current = try #require(await home.library.scan().skills.first?.locations.first)
        #expect(current.id == original.id)
        #expect(current.fingerprint == fingerprint)
        #expect(current.firstSeen == original.firstSeen)
        #expect(try String(contentsOf: supportingFile, encoding: .utf8) == "Local edits")
        let details = await home.library.installationDetails(for: [current])[current.id]
        #expect(details?.attribution == .atlas)
        #expect(details?.recommendation == nil)
        let backup = try #require(await home.library.versionHistory(for: current).first)
        #expect(backup.fingerprint == fingerprint)
        #expect(try String(contentsOf: backup.packageFolder.appending(path: "guide.md"), encoding: .utf8) == "Local edits")
    }

    @Test func reinstallRefusesCopiesThatChangedAfterReview() async throws {
        let home = try TestHome()
        defer { home.cleanUp() }
        let folder = try home.makeSkill(at: ".claude/skills/example")
        let original = try #require(await home.library.scan().skills.first?.locations.first)
        let fingerprint = try #require(original.fingerprint)
        let newFile = folder.appending(path: "new.md")
        try Data("Changed after review".utf8).write(to: newFile)

        await #expect(throws: AtlasError.self) {
            try await home.library.reinstall(original, reviewedFingerprint: fingerprint)
        }
        #expect(try String(contentsOf: newFile, encoding: .utf8) == "Changed after review")
        #expect(await home.library.versionHistory(for: original).isEmpty)
        #expect(await home.library.receipt(for: original) == nil)
    }

    @Test func recommendsReinstallingDiscoveredAndLinkedCopiesWhileRecognizingBothInstallers() async throws {
        let home = try TestHome()
        defer { home.cleanUp() }
        let manual = try home.makeSkill(at: ".agents/skills/manual", name: "manual")
        let linked = home.home.appending(path: ".claude/skills/manual")
        try FileManager.default.createDirectory(at: linked.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: linked, withDestinationURL: manual)
        let cli = try home.makeSkill(at: ".agents/skills/cli-skill", name: "cli-skill")
        try home.writeSkillLock(["cli-skill": ["source": "octo/skills", "sourceType": "github"]])
        let linkedCLI = home.home.appending(path: ".claude/skills/cli-skill")
        try FileManager.default.createSymbolicLink(at: linkedCLI, withDestinationURL: cli)
        let source = try home.makeSkill(at: "source/atlas-skill", name: "atlas-skill")
        _ = try await home.library.install(folder: source, agent: .claude, project: nil)

        let locations = await home.library.scan().skills.flatMap(\.locations)
        let details = await home.library.installationDetails(for: locations)

        #expect(details[manual.appending(path: "SKILL.md").path]?.recommendation == .unrecorded)
        #expect(details[manual.appending(path: "SKILL.md").path]?.attribution == nil)
        #expect(details[linked.appending(path: "SKILL.md").path]?.recommendation == .linked)
        #expect(details[linked.appending(path: "SKILL.md").path]?.attribution == nil)
        #expect(details[linkedCLI.appending(path: "SKILL.md").path]?.recommendation == .linked)
        #expect(details[linkedCLI.appending(path: "SKILL.md").path]?.attribution == .skillsCLI)
        #expect(details[cli.appending(path: "SKILL.md").path]?.recommendation == nil)
        #expect(details[cli.appending(path: "SKILL.md").path]?.attribution == .skillsCLI)
        let atlas = details[home.home.appending(path: ".claude/skills/atlas-skill/SKILL.md").path]
        #expect(atlas?.recommendation == nil)
        #expect(atlas?.attribution == .atlas)
    }

    @Test func offersAnIndependentInstallForPluginCacheCopies() async throws {
        let home = try TestHome()
        defer { home.cleanUp() }
        let cached = try home.makeSkill(at: ".codex/plugins/cache/market/plugin/1.0/skills/cached", name: "cached")
        let locations = await home.library.scan(includePluginCache: true).skills.flatMap(\.locations)
        let details = await home.library.installationDetails(for: locations)

        let cachedDetails = details[cached.appending(path: "SKILL.md").path]
        #expect(cachedDetails?.recommendation == .pluginCache)
        #expect(cachedDetails?.attribution == .cache(.codex))
    }

    @Test func distinguishesAnICloudRestoreFromADirectInstallThatAlsoSyncs() async throws {
        let first = try TestHome()
        defer { first.cleanUp() }
        let second = try TestHome()
        defer { second.cleanUp() }
        let cloud = first.home.appending(path: "iCloud Library")
        try await first.library.prepareICloudFolder(cloud)
        try await second.library.prepareICloudFolder(cloud)
        let source = try first.makeSkill(at: "source/example")
        _ = try await first.library.install(folder: source, agent: .codex, project: nil)
        let original = try #require(await first.library.scan().skills.first?.locations.first)
        try await first.library.addToICloud(original)
        _ = try await second.library.syncICloud()

        let sharedDirect = await first.library.scan(iCloudEnabled: true).skills.flatMap(\.locations)
        let restored = try #require(await second.library.scan(iCloudEnabled: true).skills.first?.locations.first)
        #expect(!restored.canReinstallInPlace)
        let sharedDetails = await first.library.installationDetails(for: sharedDirect)
        #expect(sharedDetails[original.id]?.recommendation == nil)
        #expect(sharedDetails[original.id]?.attribution == .atlas)
        let restoredDetails = await second.library.installationDetails(for: [restored])[restored.id]
        #expect(restoredDetails?.recommendation == .iCloud)
        #expect(restoredDetails?.attribution == .iCloud)
    }
}
