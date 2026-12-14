import Foundation
import Testing
@testable import AtlasCore

struct ReviewConsistencyTests {
    @Test func rereadingHistoryDoesNotAuthorizeAnOlderSnapshot() async throws {
        let fixture = try ProjectFixture()
        defer { fixture.cleanUp() }
        let library = fixture.library
        let old = try await library.loadHistory()
        try fixture.makeSkill(at: ".claude/skills/example")
        _ = await fixture.reopened().scan()
        let current = try await library.loadHistory()
        #expect(current.locations.count == 1)
        await #expect(throws: AtlasError.self) { try await library.saveHistory(old) }
        #expect(try await library.loadHistory().locations == current.locations)
    }

    @Test(arguments: ["support.txt", ".git/HEAD"])
    func cleanupPreservesLateChanges(_ name: String) async throws {
        let fixture = try ProjectFixture()
        defer { fixture.cleanUp() }
        try fixture.makeSkill(at: ".agents/skills/example")
        let folder = try fixture.makeSkill(at: ".claude/skills/example")
        let plan = try #require(await fixture.library.scan().skills.first?.keepOneCopyPlan())
        let added = folder.appending(path: name)
        try fixture.write("edited", to: added)
        let result = await fixture.library.keepOneCopy(plan)
        #expect(result.changedCount == 0)
        #expect(result.failures.count == 1)
        #expect(exists(added))
        if result.changedCount > 0 { _ = await fixture.library.undoKeepOneCopy(result) }
    }

    @Test func staleLockfilePreviewCannotPublish() async throws {
        let fixture = try ProjectFixture()
        defer { fixture.cleanUp() }
        let root = try fixture.folder("repo")
        let preview = try await fixture.library.generateLockfile(project: root)
        try fixture.makeSkill(at: "repo/.claude/skills/example")
        await #expect(throws: AtlasError.self) { try await fixture.library.writeLockfile(preview, project: root) }
        #expect(!exists(root.appending(path: ProjectLockfile.fileName)))
    }

    @Test func lockfileEditedWhileSheetIsOpenSurvives() async throws {
        let fixture = try ProjectFixture()
        defer { fixture.cleanUp() }
        let root = try fixture.folder("repo")
        let preview = try await fixture.library.generateLockfile(project: root)
        var concurrent = preview
        concurrent.generator = "Another writer"
        let url = root.appending(path: ProjectLockfile.fileName)
        try PortableJSON.write(concurrent, to: url)
        await #expect(throws: AtlasError.self) { try await fixture.library.writeLockfile(preview, project: root) }
        #expect(try await fixture.library.readLockfile(project: root) == concurrent)
        try await fixture.library.writeLockfile(preview, project: root, replacing: concurrent)
        #expect(try await fixture.library.readLockfile(project: root) == preview)
    }

    @Test func replacementDoesNotFollowAChangedFolderWithIdenticalContents() async throws {
        let fixture = try ProjectFixture()
        defer { fixture.cleanUp() }
        let root = try fixture.folder("repo")
        try fixture.makeSkill(at: ".claude/skills/example", body: "Incoming")
        let target = try fixture.makeSkill(at: "repo/.claude/skills/example", body: "Existing")
        let library = fixture.library
        let catalog = await library.scan()
        let source = try #require(catalog.skills.first?.locations.first)
        let conflict = try #require(await #expect(throws: SkillConflictError.self) {
            try await library.copySkill(source, to: .claude, project: root)
        })
        let list = SkillCollection(name: "List", items: [.init(source)])
        let plan = await library.planCollection(list, agents: [.claude], project: root, catalog: catalog)
        let item = try #require(plan.conflicts.first)
        let moved = fixture.home.appending(path: "moved")
        try FileManager.default.moveItem(at: target, to: moved)
        try FileManager.default.copyItem(at: moved, to: target)
        await #expect(throws: AtlasError.self) {
            try await library.copySkill(source, to: .claude, project: root, replacing: conflict)
        }
        let report = await library.execute(plan, replacing: [item.id])
        #expect(report.failures.count == 1)
        #expect(try fixture.read(target.appending(path: "SKILL.md")).contains("Existing"))
    }

    @Test func exactSkillFolderBudgetIsComplete() async throws {
        let fixture = try ProjectFixture()
        defer { fixture.cleanUp() }
        let root = try fixture.folder("skills")
        try fixture.makeSkill(at: "skills/example")
        var issues = [ScanIssue]()
        let rule = SkillRoot(url: root, agents: [.claude], scope: .personal)
        let folders = await fixture.library.skillFolders(in: rule, issues: &issues, maxFolders: 2)
        #expect(folders.count == 1)
        #expect(issues.isEmpty)
    }
}
