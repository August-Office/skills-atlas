import Foundation
import Testing
@testable import AtlasCore

struct KeepOneCopyTests {
    private struct Home {
        let fixture: HealthFixture
        let library: Library
        var root: URL { fixture.root }

        init() throws {
            fixture = try HealthFixture()
            library = Library(home: fixture.root, stateDirectory: fixture.root.appending(path: "atlas-state"), environment: [:])
        }

        @discardableResult
        func skill(_ relative: String, body: String = "Do the thing.\n") throws -> URL {
            let folder = root.appending(path: relative)
            try fixture.write("---\nname: \(folder.lastPathComponent)\ndescription: A skill for tests.\n---\n\(body)",
                              to: folder.appending(path: "SKILL.md"))
            return folder
        }

        func skill(named id: String) async throws -> Skill {
            try #require(await library.scan().skills.first { $0.id == id })
        }
    }

    private static func isLink(_ url: URL) -> Bool {
        (try? FileManager.default.destinationOfSymbolicLink(atPath: url.path)) != nil
    }

    @Test func keepsTheSharedCopyAndLinksOrRemovesTheRest() async throws {
        let home = try Home()
        defer { home.fixture.cleanUp() }
        let shared = try home.skill(".agents/skills/notes")
        let claude = try home.skill(".claude/skills/notes")
        let cursor = try home.skill(".cursor/skills/notes")
        let skill = try await home.skill(named: "notes")
        let plan = try #require(skill.keepOneCopyPlan())
        #expect(plan.keep.folder.standardizedFileURL == shared.standardizedFileURL)
        let actions = Dictionary(uniqueKeysWithValues: plan.steps.map { ($0.location.folder.standardizedFileURL.path, $0.action) })
        // Claude Code doesn't read ~/.agents/skills, so it gets a link; Cursor reads it, so its copy goes.
        #expect(actions[claude.standardizedFileURL.path] == .link)
        #expect(actions[cursor.standardizedFileURL.path] == .remove)

        let result = await home.library.keepOneCopy(plan)
        #expect(result.failures.isEmpty)
        #expect(Self.isLink(claude))
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: claude.path) == shared.resolvingSymlinksInPath().path)
        #expect(!FileManager.default.fileExists(atPath: cursor.path))

        // One folder now: no duplicate items, and every agent still has the skill.
        let catalog = await home.library.scan()
        let after = try #require(catalog.skills.first { $0.id == "notes" })
        #expect(Set(after.locations.map(\.resolvedFolder.standardizedFileURL.path)).count == 1)
        #expect(after.locations.flatMap(\.agents).contains(.claude))
        #expect(after.locations.flatMap(\.agents).contains(.cursor))
        let report = try await HealthAnalyzer(cache: HealthCache()).report(for: catalog, context: HealthContext())
        #expect(report.items(of: .duplicatePackage).isEmpty)

        // Undo puts both folders back as real folders.
        #expect(await home.library.undoKeepOneCopy(result).isEmpty)
        #expect(!Self.isLink(claude))
        #expect(FileManager.default.fileExists(atPath: claude.appending(path: "SKILL.md").path))
        #expect(FileManager.default.fileExists(atPath: cursor.appending(path: "SKILL.md").path))
    }

    @Test func keepsTheChosenVersionWhereverItIs() async throws {
        let home = try Home()
        defer { home.fixture.cleanUp() }
        let shared = try home.skill(".agents/skills/report", body: "Old steps.\n")
        let claude = try home.skill(".claude/skills/report", body: "New steps.\n")
        let skill = try await home.skill(named: "report")
        let newer = try #require(skill.versionGroups.first { $0.locations.contains { $0.folder.standardizedFileURL == claude.standardizedFileURL } })
        let plan = try #require(skill.keepOneCopyPlan(keeping: newer))
        #expect(plan.keep.folder.standardizedFileURL == claude.standardizedFileURL)
        #expect(plan.steps.map(\.action) == [.replaceWithKept])
        #expect(plan.home.standardizedFileURL == shared.standardizedFileURL)
        #expect(plan.linksKeptCopyBack)

        // The chosen version moves into the shared folder; Claude Code's folder links to it.
        let result = await home.library.keepOneCopy(plan)
        #expect(result.failures.isEmpty)
        #expect(!Self.isLink(shared))
        #expect(Self.isLink(claude))
        #expect(try String(contentsOf: shared.appending(path: "SKILL.md"), encoding: .utf8).contains("New steps."))
        #expect(try String(contentsOf: claude.appending(path: "SKILL.md"), encoding: .utf8).contains("New steps."))
        let report = try await HealthAnalyzer(cache: HealthCache()).report(for: await home.library.scan(), context: HealthContext())
        #expect(report.items(of: .conflictingVersions).isEmpty)

        // Undo moves each version back to where it was.
        #expect(await home.library.undoKeepOneCopy(result).isEmpty)
        #expect(!Self.isLink(claude))
        #expect(try String(contentsOf: claude.appending(path: "SKILL.md"), encoding: .utf8).contains("New steps."))
        #expect(try String(contentsOf: shared.appending(path: "SKILL.md"), encoding: .utf8).contains("Old steps."))
    }

    private static func contents(_ folder: URL) throws -> String {
        try String(contentsOf: folder.appending(path: "SKILL.md"), encoding: .utf8)
    }

    @Test func linksToTheKeptCopyKeepWorkingWhenItMoves() async throws {
        let home = try Home()
        defer { home.fixture.cleanUp() }
        let shared = try home.skill(".agents/skills/foo", body: "Old steps.\n")
        let claude = try home.skill(".claude/skills/foo", body: "New steps.\n")
        let cursor = home.root.appending(path: ".cursor/skills/foo")
        try FileManager.default.createDirectory(at: cursor.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: cursor.path, withDestinationPath: claude.path)
        let skill = try await home.skill(named: "foo")
        let newer = try #require(skill.versionGroups.first { $0.locations.contains { $0.folder.standardizedFileURL == claude.standardizedFileURL } })
        let plan = try #require(skill.keepOneCopyPlan(keeping: newer))
        #expect(plan.keep.folder.standardizedFileURL == claude.standardizedFileURL)
        let actions = Dictionary(uniqueKeysWithValues: plan.steps.map { ($0.location.folder.standardizedFileURL.path, $0.action) })
        #expect(actions[shared.standardizedFileURL.path] == .replaceWithKept)
        // Cursor's link pointed at the folder that moves, so it follows it.
        #expect(actions[cursor.standardizedFileURL.path] == .relink)

        let result = await home.library.keepOneCopy(plan)
        #expect(result.failures.isEmpty)
        #expect(try Self.contents(cursor).contains("New steps."))
        #expect(try Self.contents(claude).contains("New steps."))
        #expect(try Self.contents(shared).contains("New steps."))

        #expect(await home.library.undoKeepOneCopy(result).isEmpty)
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: cursor.path) == claude.path)
        #expect(!Self.isLink(claude))
        #expect(try Self.contents(claude).contains("New steps."))
        #expect(try Self.contents(shared).contains("Old steps."))
    }

    @Test func relinksInsteadOfLinkingBackWhenTheSharedFolderCoversTheKeptCopy() async throws {
        let home = try Home()
        defer { home.fixture.cleanUp() }
        let shared = try home.skill(".agents/skills/foo", body: "Old steps.\n")
        let cursor = try home.skill(".cursor/skills/foo", body: "New steps.\n")
        let claude = home.root.appending(path: ".claude/skills/foo")
        try FileManager.default.createDirectory(at: claude.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: claude.path, withDestinationPath: cursor.path)
        let skill = try await home.skill(named: "foo")
        let newer = try #require(skill.versionGroups.first { $0.locations.contains { $0.folder.standardizedFileURL == cursor.standardizedFileURL } })
        let plan = try #require(skill.keepOneCopyPlan(keeping: newer))
        // Cursor reads the shared folder, so its old place needs no link; Claude Code's link is repointed.
        #expect(!plan.linksKeptCopyBack)
        #expect(plan.steps.contains { $0.location.folder.standardizedFileURL == claude.standardizedFileURL && $0.action == .relink })

        let result = await home.library.keepOneCopy(plan)
        #expect(result.failures.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: cursor.path) && !Self.isLink(cursor))
        #expect(try Self.contents(claude).contains("New steps."))
        #expect(try Self.contents(shared).contains("New steps."))

        #expect(await home.library.undoKeepOneCopy(result).isEmpty)
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: claude.path) == cursor.path)
        #expect(try Self.contents(cursor).contains("New steps."))
        #expect(try Self.contents(shared).contains("Old steps."))
    }

    @Test func linksBackWhenALinkCanNotFollowTheMove() async throws {
        let home = try Home()
        defer { home.fixture.cleanUp() }
        let shared = try home.skill(".agents/skills/foo", body: "Old steps.\n")
        let cursor = try home.skill(".cursor/skills/foo", body: "New steps.\n")
        let claude = home.root.appending(path: ".claude/skills/foo")
        try FileManager.default.createDirectory(at: claude.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: claude.path, withDestinationPath: cursor.path)
        let skill = try await home.skill(named: "foo")
        let newer = try #require(skill.versionGroups.first { $0.locations.contains { $0.folder.standardizedFileURL == cursor.standardizedFileURL } })
        let plan = try #require(skill.keepOneCopyPlan(keeping: newer))
        // The link is recreated after the scan, so Atlas refuses to repoint it.
        unlink(claude.path)
        try FileManager.default.createSymbolicLink(atPath: claude.path, withDestinationPath: cursor.path)

        let result = await home.library.keepOneCopy(plan)
        #expect(result.failures.map(\.path) == [claude.path])
        // The kept copy still moved, and a link at its old place keeps Claude Code's link working.
        #expect(try Self.contents(shared).contains("New steps."))
        #expect(Self.isLink(cursor))
        #expect(try Self.contents(claude).contains("New steps."))

        #expect(await home.library.undoKeepOneCopy(result).isEmpty)
        #expect(!Self.isLink(cursor))
        #expect(try Self.contents(cursor).contains("New steps."))
        #expect(try Self.contents(shared).contains("Old steps."))
    }

    @Test func leavesLinksToTheAuthorsOwnFolder() async throws {
        let home = try Home()
        defer { home.fixture.cleanUp() }
        let shared = try home.skill(".agents/skills/mine")
        let cursor = try home.skill(".cursor/skills/mine")
        let repository = try home.skill("dev/mine")
        let claude = home.root.appending(path: ".claude/skills/mine")
        try FileManager.default.createDirectory(at: claude.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: claude.path, withDestinationPath: repository.path)
        let skill = try await home.skill(named: "mine")
        #expect(skill.versionGroups.count == 1)
        let plan = try #require(skill.keepOneCopyPlan())
        #expect(plan.keep.folder.standardizedFileURL == shared.standardizedFileURL)
        #expect(!plan.steps.contains { $0.location.folder.standardizedFileURL == claude.standardizedFileURL })
        let left = try #require(plan.untouched.first { $0.location.folder.standardizedFileURL == claude.standardizedFileURL })
        #expect(left.linksToOwnFolder)
        #expect(left.reason.hasPrefix("Links to your own folder"))
        // The bulk sheet leaves this skill out.
        #expect(plan.leavesOwnFolderLinks)

        let result = await home.library.keepOneCopy(plan)
        #expect(result.failures.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: cursor.path))
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: claude.path) == repository.path)
    }

    @Test func fallsBackToAVersionWithAPersonalFolder() async throws {
        let home = try Home()
        defer { home.fixture.cleanUp() }
        let project = home.root.appending(path: "repo")
        for (folder, version) in [(".agents/skills/guide", "1.0.0"), (".claude/skills/guide", "1.0.0"), ("repo/.claude/skills/guide", "2.0.0")] {
            try home.fixture.write("---\nname: guide\ndescription: Guides.\nmetadata:\n  version: \(version)\n---\nGuide.\n",
                                   to: home.root.appending(path: folder).appending(path: "SKILL.md"))
        }
        let skill = try #require(await home.library.scan(project: project).skills.first { $0.id == "guide" })
        // The newest version lives only in the project, so the personal copies are merged instead.
        #expect(skill.versionRecommendation?.version.manifestVersion == "2.0.0")
        let plan = try #require(skill.keepOneCopyPlan())
        #expect(plan.keep.manifest.version == "1.0.0")
        #expect(plan.keep.scope == .personal)
        #expect(plan.untouched.contains { $0.location.scope == .project })
        #expect(plan.steps.allSatisfy { $0.location.scope == .personal })
    }

    @Test func leavesProjectCopiesAndRefusesChangedCopies() async throws {
        let home = try Home()
        defer { home.fixture.cleanUp() }
        try home.skill(".agents/skills/guide")
        let claude = try home.skill(".claude/skills/guide")
        let skill = try await home.skill(named: "guide")
        let plan = try #require(skill.keepOneCopyPlan())
        // The copy changes after the scan: Atlas leaves it alone.
        try home.fixture.write("---\nname: guide\ndescription: Edited meanwhile.\n---\nEdited.\n", to: claude.appending(path: "SKILL.md"))
        let result = await home.library.keepOneCopy(plan)
        #expect(result.changedCount == 0)
        #expect(result.failures.count == 1)
        #expect(!Self.isLink(claude))
    }

    @Test func nothingToDoForASingleCopy() async throws {
        let home = try Home()
        defer { home.fixture.cleanUp() }
        try home.skill(".claude/skills/solo")
        #expect(try await home.skill(named: "solo").keepOneCopyPlan() == nil)
    }
}

struct NewerVersionRecommendationTests {
    @Test func prefersTheHighestDeclaredVersionOverReach() async throws {
        let fixture = try HealthFixture()
        defer { fixture.cleanUp() }
        let library = Library(home: fixture.root, stateDirectory: fixture.root.appending(path: "atlas-state"), environment: [:])
        for (folder, version) in [(".agents/skills/review", "1.9.0"), (".claude/skills/review", "1.10.0")] {
            try fixture.write("---\nname: review\ndescription: Reviews code.\nmetadata:\n  version: \(version)\n---\nReview.\n",
                              to: fixture.root.appending(path: folder).appending(path: "SKILL.md"))
        }
        let skill = try #require(await library.scan().skills.first { $0.id == "review" })
        let recommendation = try #require(skill.versionRecommendation)
        #expect(recommendation.reason == .newerVersion)
        #expect(recommendation.version.manifestVersion == "1.10.0")
    }
}
