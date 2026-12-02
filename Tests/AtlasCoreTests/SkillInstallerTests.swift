import Foundation
import Testing
@testable import AtlasCore

/// Scan attribution (`SkillLocation.attribution`) and `installationDetails` must tell the same story.
struct SkillInstallerTests {
    private func locations(_ catalog: Catalog) -> [SkillLocation] { catalog.skills.flatMap(\.locations) }

    /// The attribution each copy got during the scan, by folder name, after checking that
    /// `installationDetails` agrees for every location.
    private func attributions(
        _ home: TestHome, includePluginCache: Bool = false, iCloudEnabled: Bool = false
    ) async throws -> [String: SkillInstallAttribution?] {
        let found = locations(await home.library.scan(includePluginCache: includePluginCache, iCloudEnabled: iCloudEnabled))
        let details = await home.library.installationDetails(for: found)
        var result: [String: SkillInstallAttribution?] = [:]
        for location in found {
            let detail = try #require(details[location.id])
            #expect(location.attribution == detail.attribution, "\(location.folder.path)")
            result[location.folder.lastPathComponent] = location.attribution
        }
        return result
    }

    private func installPlugin(_ home: TestHome, name: String) throws {
        let root = home.home.appending(path: "plugins/\(name)")
        try home.makeSkill(at: "plugins/\(name)/skills/\(name)-skill", name: "\(name)-skill")
        try home.writeJSON(["version": 2, "plugins": ["\(name)@market": [["scope": "user", "installPath": root.path]]]],
                           to: ".claude/plugins/installed_plugins.json")
    }

    @Test func attributesEachKindOfCopyFromItsRecord() async throws {
        let home = try TestHome()
        defer { home.cleanUp() }
        try home.makeSkill(at: ".codex/skills/.system/codex-builtin", name: "codex-builtin")
        try home.makeSkill(at: ".cursor/skills-cursor/cursor-builtin", name: "cursor-builtin")
        try home.makeSkill(at: ".claude/skills/synced/flat-synced", name: "flat-synced")
        try home.makeSkill(at: ".claude/skills/synced/org_user/nested-synced", name: "nested-synced")
        try installPlugin(home, name: "claude-plugin")
        try home.makeSkill(at: ".codex/plugins/cache/market/plugin/1.0/skills/codex-cached", name: "codex-cached")
        try home.makeSkill(at: ".agents/skills/cli-skill", name: "cli-skill")
        let real = try home.makeSkill(at: ".agents/skills/real", name: "real")
        try FileManager.default.createDirectory(at: home.home.appending(path: ".claude/skills"), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: home.home.appending(path: ".claude/skills/real"), withDestinationURL: real)
        let cliReal = try home.makeSkill(at: ".agents/skills/cli-real", name: "cli-real")
        try FileManager.default.createSymbolicLink(at: home.home.appending(path: ".claude/skills/cli-real"), withDestinationURL: cliReal)
        try home.writeSkillLock(["cli-skill": ["source": "octo/skills", "sourceType": "github"],
                                 "cli-real": ["source": "octo/skills", "sourceType": "github"]])
        let source = try home.makeSkill(at: "source/atlas-skill", name: "atlas-skill")
        _ = try await home.library.install(folder: source, agent: .claude, project: nil)
        try home.makeSkill(at: ".cursor/skills/personal", name: "personal")

        let result = try await attributions(home, includePluginCache: true)

        #expect(result["codex-builtin"] == .some(.builtIn(.codex)))
        #expect(result["cursor-builtin"] == .some(.builtIn(.cursor)))
        #expect(result["flat-synced"] == .some(.account(.claude)))
        #expect(result["nested-synced"] == .some(.account(.claude)))
        #expect(result["claude-plugin-skill"] == .some(.plugin(.claude)))
        #expect(result["codex-cached"] == .some(.cache(.codex)))
        #expect(result["cli-skill"] == .some(.skillsCLI))
        #expect(result["atlas-skill"] == .some(.atlas))
        // A link takes its record from the real folder it points at.
        #expect(result["real"] == .some(nil))
        #expect(result["cli-real"] == .some(.skillsCLI))
        // No record, so no installer, whichever folder it sits in.
        #expect(result["personal"] == .some(nil))
    }

    @Test func unrecordedCopyInACursorFolderHasNoInstaller() async throws {
        let home = try TestHome()
        defer { home.cleanUp() }
        try home.makeSkill(at: ".cursor/skills/personal", name: "personal")
        let location = try #require(locations(await home.library.scan()).first)
        #expect(location.attribution == nil)
        #expect(location.installer == nil)
    }

    @Test func cursorBuiltInCopiesAreReadOnlyAndSkipHiddenFolders() async throws {
        let home = try TestHome()
        defer { home.cleanUp() }
        try home.makeSkill(at: ".cursor/skills-cursor/loop", name: "loop")
        try home.makeSkill(at: ".cursor/skills-cursor/.kits/cursor-pages/canvas", name: "kit-canvas")
        try home.write("{}", to: home.home.appending(path: ".cursor/skills-cursor/.sync-manifest.json"))

        let found = locations(await home.library.scan(iCloudEnabled: true))
        let loop = try #require(found.first)
        #expect(found.count == 1)
        #expect(loop.scope == .builtIn)
        #expect(loop.agents == [.cursor])
        #expect(!loop.canRemove && !loop.canReinstallInPlace && !loop.isICloudManaged && !loop.isICloudCopy)
    }

    @Test func aBuiltInCopyDoesNotMakeASamenamedPersonalSkillRemovable() async throws {
        let home = try TestHome()
        defer { home.cleanUp() }
        try home.makeSkill(at: ".cursor/skills-cursor/review", name: "review", body: "# Cursor")
        try home.makeSkill(at: ".agents/skills/review", name: "review", body: "# Mine")

        let skill = try #require(await home.library.scan().skills.first { $0.id == "review" })
        let builtIn = try #require(skill.locations.first { $0.scope == .builtIn })
        let personal = try #require(skill.locations.first { $0.scope == .personal })
        #expect(!builtIn.canRemove && personal.canRemove)
    }

    @Test func builtInAndSyncedCopiesAreNotVersionConflictsOrDuplicates() async throws {
        let home = try TestHome()
        defer { home.cleanUp() }
        try home.makeSkill(at: ".cursor/skills-cursor/automate", name: "automate", body: "# Cursor")
        try home.makeSkill(at: ".cursor/skills/automate", name: "automate", body: "# Mine")
        try home.makeSkill(at: ".claude/skills/synced/org_user/pdf", name: "pdf", body: "# Synced")
        try home.makeSkill(at: ".claude/skills/pdf", name: "pdf", body: "# Mine")
        try home.makeSkill(at: ".cursor/skills-cursor/same", name: "same", body: "# Same")
        try home.makeSkill(at: ".agents/skills/same", name: "same", body: "# Same")

        let catalog = await home.library.scan()
        for skill in catalog.skills {
            #expect(skill.locations.count == 2)
            #expect(!skill.hasDifferentPackages && !skill.hasDifferentInstructions, "\(skill.id)")
        }
        let report = try await HealthAnalyzer(cache: HealthCache()).report(for: catalog, context: HealthContext())
        #expect(report.items(of: .conflictingVersions).isEmpty)
        #expect(report.items(of: .duplicatePackage).isEmpty)
    }

    @Test func aBuiltInCopyIsNeverOfferedAsTheVersionToKeep() async throws {
        let home = try TestHome()
        defer { home.cleanUp() }
        let builtIn = try home.makeSkill(at: ".cursor/skills-cursor/automate", name: "automate")
        try Data("newer".utf8).write(to: builtIn.appending(path: "extra.md"))
        try home.makeSkill(at: ".agents/skills/automate", name: "automate")
        try home.makeSkill(at: ".claude/skills/automate", name: "automate")

        let skill = try #require(await home.library.scan().skills.first { $0.manifest.name == "automate" })
        #expect(skill.activeLocations.contains { $0.scope == .builtIn })
        // Both personal copies match, so Tidy Up can still merge them.
        #expect(skill.versionGroups.count == 1)
        #expect(skill.versionGroups.count == skill.versionCount)
        #expect(skill.versionRecommendation?.version.locations.contains { $0.scope == .builtIn } == false)
        #expect(skill.keepOneCopyPlan()?.keep.scope == .personal)
    }

    @Test func syncedSkillsAreFoundAtBothDepthsWithoutStagingFolders() async throws {
        let home = try TestHome()
        defer { home.cleanUp() }
        try home.makeSkill(at: ".claude/skills/synced/flat", name: "flat")
        try home.makeSkill(at: ".claude/skills/synced/org_user/nested", name: "nested")
        try home.makeSkill(at: ".claude/skills/synced/org_user/.staging/1/staged", name: "staged")
        try home.makeSkill(at: ".claude/skills/synced/.staging/2/other", name: "other")
        try home.write("{}", to: home.home.appending(path: ".claude/skills/synced/org_user/manifest.json"))

        let found = locations(await home.library.scan())
        #expect(Set(found.map(\.manifest.name)) == ["flat", "nested"])
        for location in found {
            #expect(location.scope == .account)
            #expect(location.agents == [.claude])
            #expect(location.activityName == "anthropic-skills:\(location.manifest.name)")
            #expect(!location.canRemove)
        }
    }

    @Test func restoredICloudCopyIsAttributedToICloud() async throws {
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

        #expect(try await attributions(first, iCloudEnabled: true)["example"] == .some(.atlas))
        #expect(try await attributions(second, iCloudEnabled: true)["example"] == .some(.iCloud))
    }

    @Test func installersAreSortedAgentsFirstAndListedOnce() async throws {
        let home = try TestHome()
        defer { home.cleanUp() }
        try home.makeSkill(at: ".cursor/skills-cursor/shared", name: "shared")
        try home.makeSkill(at: ".claude/skills/synced/shared", name: "shared")
        try home.makeSkill(at: ".codex/skills/.system/shared", name: "shared")
        try home.makeSkill(at: ".agents/skills/shared", name: "shared")
        try home.writeSkillLock(["shared": ["source": "octo/skills", "sourceType": "github"]])
        let source = try home.makeSkill(at: "source/shared", name: "shared")
        _ = try await home.library.install(folder: source, agent: .claude, project: nil)

        let catalog = await home.library.scan()
        let skill = try #require(catalog.skills.first { $0.id == "shared" })
        #expect(skill.locations.count == 5)
        // Codex, Claude and Grok Build in registry order, then the Skills CLI and Atlas; each once.
        #expect(skill.installers == [.agent(.codex), .agent(.claude), .agent(.cursor), .skillsCLI, .atlas])
        #expect(skill.installers.map(\.name) == ["Codex", "Claude Code", "Grok Build", "Skills CLI", "Skills Atlas"])
    }

    @Test func aSkillWithNoRecordsHasNoInstallers() async throws {
        let home = try TestHome()
        defer { home.cleanUp() }
        try home.makeSkill(at: ".agents/skills/plain", name: "plain")
        let skill = try #require(await home.library.scan().skills.first)
        #expect(skill.installers.isEmpty)
    }

    @Test func anUnreadableCatalogDoesNotCrashAScan() async throws {
        let home = try TestHome()
        defer { home.cleanUp() }
        try home.makeSkill(at: ".agents/skills/cli-skill", name: "cli-skill")
        try home.writeSkillLock(["cli-skill": ["source": "octo/skills", "sourceType": "github"]])
        try home.makeSkill(at: ".cursor/skills-cursor/loop", name: "loop")
        try home.write("not json", to: home.home.appending(path: "atlas-state/catalog.json"))

        let result = try await attributions(home)
        #expect(result["cli-skill"] == .some(.skillsCLI))
        #expect(result["loop"] == .some(.builtIn(.cursor)))
        #expect(await home.library.scan().issues.contains { $0.kind == .history })
    }

    @Test func aScanThatSkipsRootsAttributesTheCopiesItKept() async throws {
        let home = try TestHome()
        defer { home.cleanUp() }
        try home.makeSkill(at: ".cursor/skills-cursor/loop", name: "loop")
        try home.makeSkill(at: ".claude/skills/synced/pdf", name: "pdf")
        try home.makeSkill(at: ".agents/skills/cli-skill", name: "cli-skill")
        try home.writeSkillLock(["cli-skill": ["source": "octo/skills", "sourceType": "github"]])

        let partial = await home.library.scan(project: nil, including: { $0.scope == .builtIn || $0.scope == .personal })
        let kept = partial.skills.flatMap(\.locations)
        #expect(Set(kept.map(\.manifest.name)) == ["loop", "cli-skill"])
        #expect(kept.first { $0.manifest.name == "loop" }?.attribution == .builtIn(.cursor))
        #expect(kept.first { $0.manifest.name == "cli-skill" }?.attribution == .skillsCLI)
        let details = await home.library.installationDetails(for: kept)
        for location in kept { #expect(details[location.id]?.attribution == location.attribution) }
    }
}
