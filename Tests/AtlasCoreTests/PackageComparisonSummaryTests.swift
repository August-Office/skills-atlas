import Foundation
import Testing
@testable import AtlasCore

struct PackageComparisonSummaryTests {
    @Test func listReadersRespectScopeAndDetectedAgents() async throws {
        let fixture = try ProjectFixture()
        defer { fixture.cleanUp() }
        try fixture.makeSkill(at: ".agents/skills/example")
        try fixture.makeSkill(at: ".claude/skills/example")
        let skill = try #require(await fixture.library.scan().skills.first)
        let candidates: [Agent] = [.claude, .codex]
        #expect(skill.locations.readers(among: candidates) == candidates)
        #expect(skill.locations.readers(among: []) == [])
        let direct = skill.locations.filter { $0.folder.path.contains("/.claude/") }
        #expect(direct.readers(among: candidates) == [.claude])
        try fixture.makeSkill(at: ".codex/plugins/cache/market/plugin/1.0/skills/cached", name: "cached")
        let scan = await fixture.library.scan(includePluginCache: true)
        let cached = try #require(scan.skills.flatMap(\.locations).first { $0.scope == .cache })
        #expect([cached].readers(among: candidates).isEmpty)
    }

    @Test func replacementPreviewMatchesTheFoldersChanged() async throws {
        let fixture = try ProjectFixture()
        defer { fixture.cleanUp() }
        let shared = try fixture.makeSkill(at: ".agents/skills/example", body: "Shared")
        let cursor = try fixture.folder(".cursor/skills")
        try FileManager.default.createSymbolicLink(at: cursor.appending(path: "example"), withDestinationURL: shared)
        try fixture.makeSkill(at: ".claude/skills/example", body: "Direct")
        let skill = try #require(await fixture.library.scan().skills.first)
        let source = try #require(skill.locations.first { $0.folder.path.contains("/.claude/") })
        let preview = skill.replacementTargets(for: source)
        #expect(preview.count == 1)
        #expect(preview.first?.linked == false)
        let report = try await fixture.library.matchCopies(of: skill, to: source)
        #expect(report.replaced.map(\.id) == preview.map(\.id))
        #expect(report.failed.isEmpty)
    }

    @Test func comparisonIncludesAnEmptyFolder() async throws {
        let fixture = try ProjectFixture()
        defer { fixture.cleanUp() }
        let a = try fixture.makeSkill(at: "a/example")
        let b = try fixture.makeSkill(at: "b/example")
        _ = try fixture.folder("b/example/empty")
        let diff = try await fixture.library.compare(a, b)
        #expect(diff.added.map(\.path) == ["empty/"])
    }

    @Test func partialResultsCanProveDifferenceButNeverEquality() {
        let partial = PackageComparisonSummary(["a", nil, "a", "b"])
        #expect(partial.differs)
        #expect(partial.uncheckedCount == 1)
        #expect(partial.fingerprints == ["a", "b"])
        let unknown = PackageComparisonSummary([nil, nil])
        #expect(!unknown.differs)
        #expect(unknown.isIncomplete)
        #expect(unknown.fingerprints.isEmpty)
    }

    @Test func oversizedCopyIsReportedAndExcludedFromAutomaticCleanup() async throws {
        let fixture = try ProjectFixture()
        defer { fixture.cleanUp() }
        try fixture.makeSkill(at: ".claude/skills/example")
        try fixture.makeSkill(at: ".cursor/skills/example")
        let folder = try fixture.makeSkill(at: ".agents/skills/example")
        let file = folder.appending(path: "large")
        try Data().write(to: file)
        let handle = try FileHandle(forWritingTo: file)
        try handle.truncate(atOffset: UInt64(PackageLimits.maxBytes + 1))
        try handle.close()

        await #expect(throws: AtlasError.self) { try await fixture.library.compare(folder, folder) }
        let catalog = await fixture.library.scan(projects: [])
        let skill = try #require(catalog.skills.first)
        #expect(skill.locations.count == 3)
        #expect(skill.needsCopyReview)
        #expect(!skill.hasDifferentPackages)
        #expect(skill.versionCount == skill.versionGroups.count)
        #expect(KeepOneCopyPlan.identicalCopies(in: catalog.skills).isEmpty)
        let row = try #require(catalog.availabilityMatrix.rows.first)
        #expect(!row.differs)
        #expect(row.comparison.uncheckedCount == 1)
        let report = try await fixture.library.health(for: catalog.catalog)
        #expect(!report.items.contains { $0.kind == .conflictingVersions })
        let inventory = LibraryInventory(catalog)
        #expect(inventory.skills.first?.uncheckedCopies == 1)
        #expect(inventory.markdown().contains("Unchecked copies: 1"))
    }

    @Test func sharedRootsAndLinksVoteOnceAndFilteringRecomputesDifferences() async throws {
        let fixture = try ProjectFixture()
        defer { fixture.cleanUp() }
        let shared = try fixture.makeSkill(at: ".agents/skills/example", body: "Shared")
        let cursor = try fixture.folder(".cursor/skills")
        try FileManager.default.createSymbolicLink(at: cursor.appending(path: "example"), withDestinationURL: shared)
        try fixture.makeSkill(at: ".claude/skills/example")
        let project = try await fixture.library.addProject(folder: fixture.folder("app"))
        try fixture.makeSkill(at: "app/.claude/skills/example")

        let matrix = await fixture.library.scan(projects: [project]).availabilityMatrix
        let row = try #require(matrix.rows.first)
        #expect(row.differs)
        #expect(row.isOutlier(agent: .codex, scope: .personal))
        #expect(!row.isOutlier(agent: .claude, scope: .personal))
        let claude = try #require(matrix.rows(for: .claude).first)
        #expect(!claude.differs)
        #expect(claude.cells.count == 2)

        let tied = try #require(await fixture.library.scan(projects: []).availabilityMatrix.rows.first)
        #expect(tied.mostCommonFingerprint == nil)
        #expect(tied.isOutlier(agent: .codex, scope: .personal))
        #expect(tied.isOutlier(agent: .claude, scope: .personal))
    }
}
