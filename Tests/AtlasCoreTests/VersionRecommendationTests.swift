import Foundation
import Testing
@testable import AtlasCore

struct VersionRecommendationTests {
    @Test func redundantCopiesPointToAnIdenticalCopyThatWillBeKept() async throws {
        let home = try TestHome()
        defer { home.cleanUp() }
        let shared = try home.makeSkill(at: ".agents/skills/example")
        let first = try home.makeSkill(at: ".cursor/skills/first/example")
        let second = try home.makeSkill(at: ".cursor/skills/second/example")
        let different = try home.makeSkill(at: ".cursor/skills/different/example")
        try home.write("Unique supporting file", to: different.appending(path: "notes.md"))
        let checkout = try home.makeSkill(at: ".cursor/skills/checkout/example")
        try home.write("Repository metadata", to: checkout.appending(path: ".git/config"))
        try home.makeSkill(at: ".claude/skills/example", body: "Claude’s only copy.")
        let project = home.home.appending(path: "project")
        try home.makeSkill(at: "project/.cursor/skills/example")

        let skill = try #require(await home.library.scan(project: project).skills.first)
        let recommendation = try #require(skill.versionRecommendation)
        #expect(recommendation.version.locations.contains { $0.folder.path == shared.path })
        #expect(Set(recommendation.removableCopies.keys) == Set([first, second].map { $0.appending(path: "SKILL.md").path }))
        #expect(recommendation.removableCopies.values.allSatisfy { $0.folder.path == shared.path })
    }

    @Test func keepsCopiesWithRelativeLinksEvenWhenTheirFingerprintsMatch() async throws {
        let home = try TestHome()
        defer { home.cleanUp() }
        let shared = try home.makeSkill(at: ".agents/skills/example")
        let cursor = try home.makeSkill(at: ".cursor/skills/example")
        for folder in [shared, cursor] {
            try home.write(folder.path, to: folder.deletingLastPathComponent().appending(path: "notes.md"))
            try FileManager.default.createSymbolicLink(atPath: folder.appending(path: "notes.md").path,
                                                       withDestinationPath: "../notes.md")
        }
        try home.makeSkill(at: ".claude/skills/example", body: "Another version.")

        let skill = try #require(await home.library.scan().skills.first)
        let recommendation = try #require(skill.versionRecommendation)
        #expect(recommendation.removableCopies.isEmpty)
    }

    @Test func preservesTheTargetOfAnInstalledLink() async throws {
        let home = try TestHome()
        defer { home.cleanUp() }
        try home.makeSkill(at: ".agents/skills/example")
        let target = try home.makeSkill(at: ".cursor/skills/example")
        let link = home.home.appending(path: ".claude/skills/example")
        try FileManager.default.createDirectory(at: link.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
        try home.makeSkill(at: ".gemini/skills/example", body: "Another version.")

        let skill = try #require(await home.library.scan().skills.first)
        let recommendation = try #require(skill.versionRecommendation)
        #expect(recommendation.removableCopies.isEmpty)
    }

    @Test func recommendsPreservingKnownLocalEditsBeforeChoosingByAgentCoverage() async throws {
        let home = try TestHome()
        defer { home.cleanUp() }
        let source = try home.makeSkill(at: "source/example")
        _ = try await home.library.install(folder: source, agent: .claude, project: nil)
        let editedFile = home.home.appending(path: ".claude/skills/example/notes.md")
        try home.write("Local work", to: editedFile)
        try home.makeSkill(at: ".agents/skills/example")

        let skill = try #require(await home.library.scan().skills.first)
        let recommendation = try #require(skill.versionRecommendation)
        #expect(recommendation.version.locations.contains { $0.folder.path == editedFile.deletingLastPathComponent().path })
        #expect(recommendation.reason == .localEdits)
        #expect(recommendation.removableCopies.isEmpty)
    }
}
