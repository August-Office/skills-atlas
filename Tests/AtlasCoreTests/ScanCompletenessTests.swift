import Foundation
import Testing
@testable import AtlasCore

struct ScanCompletenessTests {
    @Test func boundedWalkReportsMissingScopesAndRefusesALockfile() async throws {
        let fixture = try ProjectFixture()
        defer { fixture.cleanUp() }
        let project = Project(name: "Mono", path: try fixture.folder("mono").path)
        try fixture.makeSkill(at: "mono/.claude/skills/root", name: "root")
        try fixture.makeSkill(at: "mono/web/.claude/skills/web", name: "web")
        let result = await fixture.library.scan(projects: [project], folderLimit: 1)
        #expect(result.skills.map(\.id) == ["root"])
        #expect(result.issues.map(\.kind) == [.tooManyFolders])
        let inventory = LibraryInventory(result)
        #expect(inventory.markdown().contains("Partial inventory"))
        #expect(try PortableJSON.decoder().decode(LibraryInventory.self, from: inventory.json()).scanWarnings?.count == 1)
        await #expect(throws: AtlasError.self) {
            try await fixture.library.generateLockfile(project: project.url, folderLimit: 1)
        }
        #expect(try await fixture.library.generateLockfile(project: project.url, folderLimit: 2).skills.count == 2)
    }

    @Test func unreadableDirectoryIsReportedWithoutLosingReadableSkills() async throws {
        let fixture = try ProjectFixture()
        defer { fixture.cleanUp() }
        let project = Project(name: "Mono", path: try fixture.folder("mono").path)
        let blocked = try fixture.folder("mono/blocked")
        try fixture.makeSkill(at: "mono/.claude/skills/example")
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: blocked.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: blocked.path) }
        guard !FileManager.default.isReadableFile(atPath: blocked.path) else { return }
        let catalog = await fixture.library.scan(projects: [project])
        #expect(catalog.skills.count == 1)
        #expect(catalog.issues.count == 1)
        #expect(catalog.issues.contains { $0.path == blocked.path && $0.kind == .unreadableFolder })
        await #expect(throws: AtlasError.self) { try await fixture.library.verifyLockfile(project: project.url) }
    }

    @Test func brokenNestedSkillsRootIsNotAnEmptyProject() async throws {
        let fixture = try ProjectFixture()
        defer { fixture.cleanUp() }
        let root = try fixture.folder("repo")
        let agent = try fixture.folder("repo/web/.claude")
        let link = agent.appending(path: "skills")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: root.appending(path: "missing"))
        let catalog = await fixture.library.scan(projects: [Project(name: "Repo", path: root.path)])
        #expect(catalog.issues.contains { $0.kind == .brokenLink && $0.path == link.path })
        await #expect(throws: AtlasError.self) { try await fixture.library.generateLockfile(project: root) }
    }

    @Test func batchPreservesReceiptsAndScopeLocalAttribution() async throws {
        let fixture = try ProjectFixture()
        defer { fixture.cleanUp() }
        let source = try fixture.makeSkill(at: "source")
        let project = Project(name: "Mono", path: try fixture.folder("mono").path)
        let nested = try fixture.folder("mono/web")
        for root in [nil, project.url, nested] {
            _ = try await fixture.library.install(folder: source, agent: .claude, project: root)
        }
        let before = try await fixture.library.loadHistory().locations
        let single = await fixture.library.scan(project: project.url)
        let child = await fixture.library.scan(project: nested)
        let expected = Dictionary((single.skills + child.skills).flatMap(\.locations).map { ($0.id, $0) },
                                  uniquingKeysWith: { first, _ in first })
        let batch = await fixture.reopened().scan(projects: [project])
        #expect(expected.count == 3)
        #expect(batch.skills.flatMap(\.locations).count == 3)
        for copy in batch.skills.flatMap(\.locations) {
            let original = try #require(expected[copy.id])
            #expect(copy.attribution == original.attribution)
            #expect(copy.installedFingerprint == original.installedFingerprint)
            #expect(copy.firstSeen == original.firstSeen)
        }
        #expect(try await fixture.library.loadHistory().locations == before)
    }
}
