import Foundation
import Testing
@testable import AtlasCore

struct UnusedSkillsTests {
    @Test func suggestsStalePersonalSkills() async throws {
        let fixture = try LibraryTests.Fixture()
        defer { fixture.cleanUp() }
        try fixture.makeSkill(at: ".agents/skills/stale", name: "stale")
        try fixture.makeSkill(at: ".agents/skills/fresh", name: "fresh")
        let catalog = await fixture.library.scan()
        let freshPath = try #require(catalog.skills.first { $0.id == "fresh" }?.locations.first?.folder.path)
        let historyPath = fixture.home.appending(path: ".agents/skills/history-anchor").path

        let now = Date(timeIntervalSinceReferenceDate: 800_000_000)
        let firstDay = Calendar.current.date(byAdding: .day, value: -40, to: now)!
        let recentDay = Calendar.current.date(byAdding: .day, value: -5, to: now)!
        let buckets = [
            ActivityBucket(
                key: .init(skillName: "fresh", skillPath: freshPath, agent: .claude, model: nil, project: nil,
                           day: recentDay, evidence: .observed, trigger: .user),
                successes: 1, failures: 0, firstUsed: recentDay, lastUsed: recentDay
            ),
            ActivityBucket(
                key: .init(skillName: "probe", skillPath: historyPath, agent: .claude, model: nil, project: nil,
                           day: firstDay, evidence: .observed, trigger: .user),
                successes: 1, failures: 0, firstUsed: firstDay, lastUsed: firstDay
            )
        ]
        let coverage: [Agent: ActivityCoverage] = [
            .claude: ActivityCoverage(agent: .claude, source: .claudeTranscripts, foundHistory: true, refreshedAt: now)
        ]
        let snapshot = ActivitySnapshot(buckets: buckets, coverage: coverage, isPersistent: false)
        let summary = snapshot.summary(for: catalog.skills)
        let result = UnusedSkillSuggestions.summarize(
            skills: catalog.skills, summary: summary, scannedAt: now, now: now
        )
        let ids = result?.suggestions.map(\.id) ?? []
        #expect(ids.contains("stale"))
        #expect(!ids.contains("fresh"))
    }

    @Test func skipsRecentlyInstalledFromAtlas() async throws {
        let fixture = try LibraryTests.Fixture()
        defer { fixture.cleanUp() }
        let source = try fixture.makeSkill(at: "sources/pkg", name: "installed")
        _ = try await fixture.library.install(folder: source, agent: .claude, project: nil)
        let catalog = await fixture.library.scan()
        let now = Date()
        let firstDay = Calendar.current.date(byAdding: .day, value: -40, to: now)!
        let buckets = [
            ActivityBucket(
                key: .init(skillName: "other", skillPath: nil, agent: .claude, model: nil, project: nil,
                           day: firstDay, evidence: .observed, trigger: .user),
                successes: 1, failures: 0, firstUsed: firstDay, lastUsed: firstDay
            )
        ]
        let coverage: [Agent: ActivityCoverage] = [
            .claude: ActivityCoverage(agent: .claude, source: .claudeTranscripts, foundHistory: true, refreshedAt: now)
        ]
        let snapshot = ActivitySnapshot(buckets: buckets, coverage: coverage, isPersistent: false)
        let summary = snapshot.summary(for: catalog.skills)
        let result = UnusedSkillSuggestions.summarize(
            skills: catalog.skills, summary: summary, scannedAt: now, now: now
        )
        #expect(result == nil || !result!.suggestions.contains { $0.id == "installed" })
    }
}