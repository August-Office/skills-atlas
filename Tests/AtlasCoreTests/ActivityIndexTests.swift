import Foundation
import Testing
@testable import AtlasCore

struct ActivityIndexTests {
    private func claudeCall(_ id: String, skill: String, directory: String? = nil, model: String = "claude-opus-5-5",
                            day: Int = 1, project: String = "/Users/me/Projects/app") -> String {
        var lines = [
            #"{"type":"assistant","timestamp":"2026-04-0\#(day)T10:00:00Z","cwd":"\#(project)","sessionId":"s","message":{"model":"\#(model)","content":[{"type":"tool_use","id":"\#(id)","name":"Skill","input":{"skill":"\#(skill)","args":"secret prompt words"}}]}}"#,
            #"{"type":"user","message":{"content":[{"type":"tool_result","tool_use_id":"\#(id)","content":"secret prompt words"}]}}"#
        ]
        if let directory {
            lines.append(#"{"type":"user","isMeta":true,"sourceToolUseID":"\#(id)","message":{"content":[{"type":"text","text":"Base directory for this skill: \#(directory)\n\nsecret prompt words"}]}}"#)
        }
        return lines.joined(separator: "\n") + "\n"
    }

    @Test func nothingIsWrittenWithoutConsent() async throws {
        let fixture = try ActivityFixture()
        defer { fixture.cleanUp() }
        try fixture.write(claudeCall("a", skill: "example"), to: ".claude/projects/p/s.jsonl")
        let snapshot = try await fixture.library.refreshActivity()
        #expect(snapshot.buckets.count == 1)
        #expect(!snapshot.isPersistent)
        #expect(!FileManager.default.fileExists(atPath: fixture.state.appending(path: "activity.json").path))
        #expect(await fixture.library.isActivityPersistent() == false)
    }

    @Test func consentPersistsAggregatesOnlyAndClearDeletesThem() async throws {
        let fixture = try ActivityFixture()
        defer { fixture.cleanUp() }
        let store = fixture.state.appending(path: "activity.json")
        try fixture.write(claudeCall("a", skill: "example"), to: ".claude/projects/p/s.jsonl")
        _ = try await fixture.library.refreshActivity(agents: [.claude])
        try await fixture.library.setActivityPersistence(true)
        #expect(FileManager.default.fileExists(atPath: store.path))
        let saved = try String(contentsOf: store, encoding: .utf8)
        #expect(!saved.contains("secret prompt words"))
        #expect(!saved.contains("toolu") && !saved.contains("\"a\""))

        // A new Library reads the saved counts and cursors, so nothing is read again.
        let reopened = Library(home: fixture.home, stateDirectory: fixture.state, environment: [:])
        #expect(await reopened.isActivityPersistent())
        let restored = try await reopened.refreshActivity(agents: [.claude])
        #expect(restored.buckets.map(\.successes) == [1])
        #expect(restored.coverage[.claude]?.filesRead == 0)

        // Turning consent off deletes the file but keeps the session's counts.
        try await reopened.setActivityPersistence(false)
        #expect(!FileManager.default.fileExists(atPath: store.path))
        #expect(await reopened.activitySnapshot().buckets.count == 1)
        _ = try await reopened.refreshActivity(agents: [.claude])
        #expect(!FileManager.default.fileExists(atPath: store.path))

        try await reopened.clearActivity()
        let cleared = await reopened.activitySnapshot()
        #expect(cleared.buckets.isEmpty && cleared.coverage.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: store.path))
        // After clearing, the history is read again from the start.
        #expect(try await reopened.refreshActivity(agents: [.claude]).buckets.map(\.successes) == [1])
    }

    @Test func clearWithConsentLeavesNoCounts() async throws {
        let fixture = try ActivityFixture()
        defer { fixture.cleanUp() }
        try fixture.write(claudeCall("a", skill: "example"), to: ".claude/projects/p/s.jsonl")
        try await fixture.library.setActivityPersistence(true)
        _ = try await fixture.library.refreshActivity(agents: [.claude])
        try await fixture.library.clearActivity()
        let reopened = Library(home: fixture.home, stateDirectory: fixture.state, environment: [:])
        #expect(await reopened.activitySnapshot().buckets.isEmpty)
    }

    @Test func deduplicatesRepeatedAndForkedTranscripts() async throws {
        let fixture = try ActivityFixture()
        defer { fixture.cleanUp() }
        let log = claudeCall("same", skill: "example") + claudeCall("other", skill: "example", day: 2)
        try fixture.write(log, to: ".claude/projects/p/one.jsonl")
        try fixture.write(log, to: ".claude/projects/p/fork.jsonl")
        try fixture.write(log, to: ".claude/projects/q/one/subagents/agent-1.jsonl")
        let snapshot = try await fixture.library.refreshActivity(agents: [.claude])
        #expect(snapshot.buckets.map(\.successes).reduce(0, +) == 2)
    }

    @Test func summaryMatchesByPathInvocationAndNameAndSeparatesInferred() async throws {
        let fixture = try ActivityFixture()
        defer { fixture.cleanUp() }
        let verify = try fixture.makeSkill(at: ".claude/skills/verify", name: "verify")
        try fixture.makeSkill(at: ".claude/skills/quiet", name: "quiet")
        let reviewer = try fixture.makeSkill(at: ".agents/skills/reviewer", name: "reviewer")

        try fixture.write(
            claudeCall("p1", skill: "verify", directory: verify.path)
                + claudeCall("p2", skill: "verify", model: "claude-sonnet-5-5", day: 2, project: "/Users/me/Projects/other")
                + claudeCall("p3", skill: "not-in-library"),
            to: ".claude/projects/p/s.jsonl")
        try fixture.write("""
            {"timestamp":"2026-04-03T10:00:00Z","type":"session_meta","payload":{"id":"x","cwd":"/Users/me/Projects/app"}}
            {"timestamp":"2026-04-03T10:00:01Z","type":"turn_context","payload":{"turn_id":"t","model":"gpt-6"}}
            {"timestamp":"2026-04-03T10:00:02Z","type":"response_item","payload":{"type":"function_call","call_id":"c","name":"shell","arguments":"{\\"command\\":\\"cat \(reviewer.path)/SKILL.md\\"}"}}
            """, to: ".codex/sessions/2026/04/03/rollout-x.jsonl")

        let skills = await fixture.library.scan().skills
        let id = { (name: String) in skills.first { $0.manifest.name == name }!.id }
        let summary = try await fixture.library.refreshActivity().summary(for: skills)

        let verifyUsage = try #require(summary.usage[id("verify")])
        #expect(verifyUsage.counts.observed == 2)
        #expect(verifyUsage.confidence == .invocationName)
        let reviewerUsage = try #require(summary.usage[id("reviewer")])
        #expect(reviewerUsage.counts.inferred == 1 && reviewerUsage.counts.observed == 0)
        #expect(reviewerUsage.confidence == .path)

        #expect(summary.mostUsed().map(\.id) == [id("verify")])
        #expect(summary.mostUsed(includingInferred: true).map(\.id) == [id("verify"), id("reviewer")])
        #expect(summary.recentlyUsed().first?.id == id("reviewer"))
        #expect(summary.skillsWithoutObservedUsage == [id("quiet"), id("reviewer")].sorted())
        #expect(summary.unmatched.map(\.name) == ["not-in-library"])

        #expect(summary.breakdown(by: .model, skill: id("verify")).map(\.id) == ["claude-opus-5-5", "claude-sonnet-5-5"])
        #expect(Set(summary.breakdown(by: .project, skill: id("verify")).map(\.id)) == ["/Users/me/Projects/app", "/Users/me/Projects/other"])
        #expect(Set(summary.breakdown(by: .agent).map(\.id)) == [Agent.claude.rawValue, Agent.codex.rawValue])
        #expect(summary.daily().map { $0.counts.observed + $0.counts.inferred } == [2, 1, 1])
        // One day's breakdown: the last day only had the Codex read.
        let lastDay = try #require(summary.daily().last?.day)
        #expect(summary.breakdown(by: .agent, day: lastDay).map(\.id) == [Agent.codex.rawValue])
        #expect(summary.details(for: id("verify")).daily.count == 2)
        #expect(summary.totals.observed == 3)

        let insights = ActivityInsights.generate(skills: skills, summary: summary)
        let quiet = try #require(insights.first { $0.skillID == id("quiet") && $0.kind == .noObservedUsage })
        #expect(quiet.message.hasPrefix(ActivitySummary.noObservedUsageLabel))
        #expect(insights.contains { $0.skillID == id("reviewer") && $0.kind == .onlyInferredUsage })
        #expect(!insights.contains { $0.skillID == id("verify") && $0.kind == .noObservedUsage })
        #expect(insights.contains { $0.kind == .sharedInstallation })
        for insight in insights {
            #expect(!insight.message.localizedCaseInsensitiveContains("never used"))
            #expect(!insight.message.localizedCaseInsensitiveContains("unused"))
        }
    }

    @Test func noObservedUsageNeedsHistoryFromAnAgentThatLoadsTheSkill() async throws {
        let fixture = try ActivityFixture()
        defer { fixture.cleanUp() }
        try fixture.makeSkill(at: ".gemini/skills/only-gemini", name: "only-gemini")
        try fixture.write(claudeCall("a", skill: "example"), to: ".claude/projects/p/s.jsonl")
        let skills = await fixture.library.scan().skills
        let summary = try await fixture.library.refreshActivity().summary(for: skills)
        #expect(summary.skillsWithoutObservedUsage.isEmpty)
        #expect(!ActivityInsights.generate(skills: skills, summary: summary).contains { $0.kind == .noObservedUsage })
    }

    @Test func reportsConflictingProjectVersionsAndFailures() async throws {
        let fixture = try ActivityFixture()
        defer { fixture.cleanUp() }
        let project = fixture.url("work/app")
        try fixture.write("---\nname: shared\ndescription: A\n---\nOne\n", to: "work/app/.claude/skills/shared/SKILL.md")
        try fixture.write("---\nname: shared\ndescription: A\n---\nTwo\n", to: "work/app/.agents/skills/shared/SKILL.md")
        try fixture.write("""
            {"type":"assistant","timestamp":"2026-04-01T10:00:00Z","message":{"model":"m","content":[{"type":"tool_use","id":"f","name":"Skill","input":{"skill":"shared"}}]}}
            {"type":"user","message":{"content":[{"type":"tool_result","tool_use_id":"f","is_error":true}]}}
            """, to: ".claude/projects/p/s.jsonl")
        let skills = await fixture.library.scan(project: project).skills
        let summary = try await fixture.library.refreshActivity(agents: [.claude]).summary(for: skills)
        let shared = try #require(skills.first { $0.manifest.name == "shared" })
        #expect(summary.failedActivations.map(\.id) == [shared.id])
        let insights = ActivityInsights.generate(skills: skills, summary: summary)
        #expect(insights.contains { $0.skillID == shared.id && $0.kind == .conflictingProjectVersions
            && $0.message.contains("2 different versions") })
        #expect(insights.contains { $0.skillID == shared.id && $0.kind == .failedActivations })
    }
}
