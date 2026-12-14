import Foundation
import Testing
@testable import AtlasCore

/// A temporary home folder with its own Atlas state, shared by the project and portability tests.
struct ProjectFixture {
    let home: URL
    var state: URL { home.appending(path: "atlas-state") }
    let library: Library

    init() throws {
        home = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appending(path: "skills-atlas-projects-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        library = Library(home: home, stateDirectory: home.appending(path: "atlas-state"), environment: [:])
    }

    func reopened() -> Library { Library(home: home, stateDirectory: state, environment: [:]) }

    @discardableResult
    func makeSkill(at relative: String, name: String = "example", body: String = "# Instructions") throws -> URL {
        let folder = home.appending(path: relative)
        try write("---\nname: \(name)\ndescription: Test instructions\nversion: 1.0\n---\n\(body)\n", to: folder.appending(path: "SKILL.md"))
        return folder
    }

    @discardableResult
    func folder(_ relative: String) throws -> URL {
        let url = home.appending(path: relative, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    func write(_ content: String, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try content.write(to: url, atomically: true, encoding: .utf8)
    }

    func read(_ url: URL) throws -> String { try String(contentsOf: url, encoding: .utf8) }

    func cleanUp() { try? FileManager.default.removeItem(at: home) }
}

struct ProjectStoreTests {
    @Test func projectsPersistAcrossLaunchesInTheirOrder() async throws {
        let fixture = try ProjectFixture()
        defer { fixture.cleanUp() }
        let web = try await fixture.library.addProject(folder: fixture.folder("code/web"), group: "Client", tags: ["ts"])
        let api = try await fixture.library.addProject(folder: fixture.folder("code/api"), name: "API")
        let docs = try await fixture.library.addProject(folder: fixture.folder("code/docs"))
        #expect(web.name == "web")
        await #expect(throws: AtlasError.self) { try await fixture.library.addProject(folder: fixture.home.appending(path: "code/web/")) }

        try await fixture.library.renameProject(web.id, to: "Website")
        var pinned = api
        pinned.isPinned = true
        try await fixture.library.updateProject(pinned)
        try await fixture.library.removeProject(api.id)
        await #expect(throws: AtlasError.self) { try await fixture.library.renameProject(web.id, to: "  ") }

        let reopened = fixture.reopened()
        let projects = try await reopened.projects()
        #expect(projects.map(\.name) == ["Website", "docs"])
        #expect(projects[1].id == docs.id)
        #expect(projects[0].group == "Client" && projects[0].tags == ["ts"])
        #expect(projects[0].id == web.id && projects[0].addedAt == web.addedAt)
        #expect(FileManager.default.fileExists(atPath: fixture.state.appending(path: "projects.json").path))
    }

    @Test func migratesTheSingleProjectPreferenceOnce() async throws {
        let fixture = try ProjectFixture()
        defer { fixture.cleanUp() }
        let legacy = try fixture.folder("legacy")
        let migrated = try #require(try await fixture.library.migrateLegacyProjectFolder(legacy.path))
        #expect(migrated.path == legacy.path)
        #expect(try await fixture.library.migrateLegacyProjectFolder(legacy.path) == nil)
        try await fixture.library.removeProject(migrated.id)
        // The person removed it; a later launch must not bring it back.
        #expect(try await fixture.reopened().migrateLegacyProjectFolder(legacy.path) == nil)
        #expect(try await fixture.library.projects().isEmpty)

        // A missing legacy folder is kept so the person can see and fix it.
        let other = try ProjectFixture()
        defer { other.cleanUp() }
        let gone = other.home.appending(path: "gone").path
        let kept = try #require(try await other.library.migrateLegacyProjectFolder(gone))
        #expect(await other.library.availability(of: kept) == .missing)
        #expect(try await other.library.migrateLegacyProjectFolder(nil) == nil)
    }

    @Test func damagedProjectListIsReportedNotReplaced() async throws {
        let fixture = try ProjectFixture()
        defer { fixture.cleanUp() }
        let file = fixture.state.appending(path: "projects.json")
        try fixture.write("{ not json", to: file)
        await #expect(throws: AtlasError.self) { try await fixture.library.projects() }
        await #expect(throws: AtlasError.self) { try await fixture.library.addProject(folder: fixture.folder("a")) }
        #expect(try fixture.read(file) == "{ not json")
    }

    @Test func unavailableFoldersSayWhatHappenedAndAreSkippedByScans() async throws {
        let fixture = try ProjectFixture()
        defer { fixture.cleanUp() }
        let original = try fixture.folder("work/app")
        try fixture.makeSkill(at: "work/app/.claude/skills/local", name: "local")
        let moving = try await fixture.library.addProject(folder: original)
        let deleted = try await fixture.library.addProject(folder: fixture.folder("work/old"))
        let drive = Project(name: "Drive", path: "/Volumes/atlas-missing-\(UUID().uuidString)/project")
        #expect(await fixture.library.availability(of: moving) == .available)

        let moved = fixture.home.appending(path: "work/renamed", directoryHint: .isDirectory)
        try FileManager.default.moveItem(at: original, to: moved)
        try FileManager.default.removeItem(at: fixture.home.appending(path: "work/old"))

        let movedState = await fixture.library.availability(of: moving)
        #expect(movedState == .moved(to: moved.standardizedFileURL))
        #expect(movedState.recoveryActions.contains(.useMovedLocation(moved.standardizedFileURL)))
        #expect(await fixture.library.availability(of: deleted) == .missing)
        let unmounted = await fixture.library.availability(of: drive)
        #expect(unmounted.recoveryActions.first == .connectVolume)
        #expect(!unmounted.message.isEmpty)

        let catalog = await fixture.library.scan(projects: [moving, deleted, drive])
        #expect(catalog.unavailable.map(\.project.id) == [moving.id, deleted.id, drive.id])
        #expect(catalog.skills.isEmpty)

        try await fixture.library.relocateProject(moving.id, to: moved)
        let relocated = try #require(try await fixture.library.projects().first)
        #expect(relocated.id == moving.id && relocated.path == moved.path)
        let rescanned = await fixture.library.scan(projects: [relocated])
        let copy = try #require(rescanned.skills.first?.locations.first)
        #expect(copy.projectID == moving.id)
    }
}

struct ProjectScopeTests {
    @Test func findsNestedMonorepoScopesAndTagsEveryCopy() async throws {
        let fixture = try ProjectFixture()
        defer { fixture.cleanUp() }
        let root = try fixture.folder("mono")
        try fixture.makeSkill(at: "mono/.claude/skills/root-skill", name: "root-skill")
        try fixture.makeSkill(at: "mono/packages/web/.claude/skills/web-skill", name: "web-skill")
        try fixture.makeSkill(at: "mono/apps/api/.agents/skills/api-skill", name: "api-skill")
        try fixture.makeSkill(at: "mono/node_modules/dep/.claude/skills/dep-skill", name: "dep-skill")
        try fixture.makeSkill(at: "mono/.hidden/pkg/.claude/skills/hidden-skill", name: "hidden-skill")
        try fixture.makeSkill(at: "mono/a/b/c/d/e/.claude/skills/deep-skill", name: "deep-skill")
        try fixture.makeSkill(at: ".claude/skills/personal-skill", name: "personal-skill")
        let project = try await fixture.library.addProject(folder: root)

        let scopes = await fixture.library.projectScopes(project)
        #expect(scopes.map(\.relativePath) == ["", "apps/api", "packages/web"])
        #expect(scopes.first { $0.relativePath == "apps/api" }?.skillFolders == [".agents/skills"])

        let catalog = await fixture.library.scan(projects: [project])
        let names = Set(catalog.skills.map(\.manifest.name))
        #expect(names == ["root-skill", "web-skill", "api-skill", "personal-skill"])
        func location(_ name: String) throws -> SkillLocation {
            try #require(catalog.skills.first { $0.manifest.name == name }?.locations.first)
        }
        #expect(try catalog.scope(of: location("web-skill")) == .project(project.id, subpath: "packages/web"))
        #expect(try catalog.scope(of: location("root-skill")) == .project(project.id, subpath: ""))
        #expect(try location("api-skill").projectID == project.id)
        #expect(try location("personal-skill").projectID == nil)
        #expect(try catalog.scope(of: location("personal-skill")) == .personal)

        let flat = await fixture.library.scan(projects: [project], includeNested: false)
        #expect(Set(flat.skills.map(\.manifest.name)) == ["root-skill", "personal-skill"])
    }

    @Test func savedSubprojectOwnsItsSubtreeInEitherOrder() async throws {
        let fixture = try ProjectFixture()
        defer { fixture.cleanUp() }
        let parent = try await fixture.library.addProject(folder: fixture.folder("mono"))
        let child = try await fixture.library.addProject(folder: fixture.folder("mono/web"))
        try fixture.makeSkill(at: "mono/web/.claude/skills/example")
        try fixture.makeSkill(at: "mono/web/api/.claude/skills/service", name: "service")
        try fixture.makeSkill(at: "mono/web2/.claude/skills/sibling", name: "sibling")

        for projects in [[parent, child], [child, parent]] {
            let catalog = await fixture.library.scan(projects: projects)
            #expect(catalog.projects == projects)
            #expect(catalog.scopes.count == 4)
            let scopes = Dictionary(uniqueKeysWithValues: catalog.skills.flatMap(\.locations).map {
                ($0.manifest.name, catalog.scope(of: $0))
            })
            #expect(scopes["example"] == .project(child.id, subpath: ""))
            #expect(scopes["service"] == .project(child.id, subpath: "api"))
            #expect(scopes["sibling"] == .project(parent.id, subpath: "web2"))
        }
    }

    @Test func matrixShowsWhereEachSkillIsAndWhichCopiesDiffer() async throws {
        let fixture = try ProjectFixture()
        defer { fixture.cleanUp() }
        try fixture.makeSkill(at: ".claude/skills/review", name: "review")
        let alpha = try await fixture.library.addProject(folder: fixture.folder("alpha"))
        let beta = try await fixture.library.addProject(folder: fixture.folder("beta"))
        try fixture.makeSkill(at: "alpha/.claude/skills/review", name: "review")
        try fixture.makeSkill(at: "beta/.claude/skills/review", name: "review", body: "# Edited")
        try fixture.makeSkill(at: "beta/.cursor/skills/only-beta", name: "only-beta")

        let matrix = await fixture.library.scan(projects: [alpha, beta]).availabilityMatrix
        #expect(matrix.scopes == [.personal, .project(alpha.id, subpath: ""), .project(beta.id, subpath: "")])
        let review = try #require(matrix.rows.first { $0.name == "review" })
        #expect(review.differs)
        #expect(review.fingerprints.count == 2)
        let personal = try #require(review.cell(agent: .claude, scope: .personal))
        let inAlpha = try #require(review.cell(agent: .claude, scope: .project(alpha.id, subpath: "")))
        let inBeta = try #require(review.cell(agent: .claude, scope: .project(beta.id, subpath: "")))
        #expect(personal.copies.first?.fingerprint == inAlpha.copies.first?.fingerprint)
        #expect(inBeta.copies.first?.fingerprint != inAlpha.copies.first?.fingerprint)
        #expect(inAlpha.copies.first?.version == "1.0")
        #expect(review.isOutlier(agent: .claude, scope: .project(beta.id, subpath: "")))
        #expect(!review.isOutlier(agent: .claude, scope: .personal))
        #expect(review.cell(agent: .gemini, scope: .project(alpha.id, subpath: "")) == nil)

        let onlyBeta = try #require(matrix.rows.first { $0.name == "only-beta" })
        #expect(!onlyBeta.differs)
        #expect(onlyBeta.cell(agent: .cursor, scope: .project(beta.id, subpath: ""))?.isPresent == true)
        #expect(onlyBeta.cell(agent: .claude, scope: .project(beta.id, subpath: "")) == nil)
    }
}

struct ProjectCopyTests {
    @Test func replacementRequiresTheReviewedProjectAndSource() async throws {
        let fixture = try ProjectFixture()
        defer { fixture.cleanUp() }
        let source = try fixture.makeSkill(at: ".claude/skills/example")
        let first = try fixture.folder("first")
        let second = try fixture.folder("second")
        let target = try fixture.makeSkill(at: "first/.claude/skills/example", body: "Original")
        let other = try fixture.makeSkill(at: "second/.claude/skills/example", body: "Original")
        let location = try #require(await fixture.library.scan().skills.first?.locations.first)
        let conflict = try #require(await #expect(throws: SkillConflictError.self) {
            try await fixture.library.copySkill(location, to: .claude, project: first)
        })
        await #expect(throws: AtlasError.self) {
            try await fixture.library.copySkill(location, to: .claude, project: second, replacing: conflict)
        }
        try fixture.write("New file", to: source.appending(path: "helper"))
        await #expect(throws: AtlasError.self) {
            try await fixture.library.copySkill(location, to: .claude, project: first, replacing: conflict)
        }
        for folder in [target, other] {
            #expect(try fixture.read(folder.appending(path: "SKILL.md")).contains("Original"))
        }
        #expect(await fixture.library.versionHistory(for: location).isEmpty)
    }

    @Test func copiesBetweenScopesAndOnlyReplacesWhenAskedWithABackup() async throws {
        let fixture = try ProjectFixture()
        defer { fixture.cleanUp() }
        let personalFolder = try fixture.makeSkill(at: ".claude/skills/review", name: "review")
        try fixture.write("ignored", to: personalFolder.appending(path: ".DS_Store"))
        let project = try fixture.folder("app")
        let location = try #require(await fixture.library.scan().skills.first?.locations.first)

        let first = try await fixture.library.copySkill(location, to: .claude, project: project)
        let target = project.appending(path: ".claude/skills/review", directoryHint: .isDirectory).standardizedFileURL
        #expect(first == .installed(target))
        #expect(!FileManager.default.fileExists(atPath: target.appending(path: ".DS_Store").path))
        #expect(try await fixture.library.copySkill(location, to: .claude, project: project) == .alreadyPresent(target))

        try fixture.write("---\nname: review\ndescription: Test instructions\n---\n# Project edit\n", to: target.appending(path: "SKILL.md"))
        let conflict = try #require(await #expect(throws: SkillConflictError.self) {
            try await fixture.library.copySkill(location, to: .claude, project: project)
        })
        #expect(try fixture.read(target.appending(path: "SKILL.md")).contains("Project edit"))

        let extra = target.appending(path: "notes.txt")
        try fixture.write("edited after review", to: extra)
        await #expect(throws: AtlasError.self) {
            try await fixture.library.copySkill(location, to: .claude, project: project, replacing: conflict)
        }
        #expect(try fixture.read(extra) == "edited after review")
        try FileManager.default.removeItem(at: extra)
        let git = target.appending(path: ".git/HEAD")
        try fixture.write("local metadata", to: git)
        await #expect(throws: AtlasError.self) {
            try await fixture.library.copySkill(location, to: .claude, project: project, replacing: conflict)
        }
        #expect(try fixture.read(git) == "local metadata")
        try FileManager.default.removeItem(at: git.deletingLastPathComponent())

        let replaced = try await fixture.library.copySkill(location, to: .claude, project: project, replacing: conflict)
        guard case .replaced(let url, let backup) = replaced else {
            Issue.record("Expected a replacement, got \(replaced)")
            return
        }
        #expect(url == target)
        #expect(backup.path.hasPrefix(fixture.state.appending(path: "backups").path))
        #expect(try fixture.read(backup.appending(path: "SKILL.md")).contains("Project edit"))
        #expect(FileManager.default.fileExists(atPath: backup.deletingLastPathComponent().appending(path: "manifest.json").path))
        #expect(try fixture.read(target.appending(path: "SKILL.md")).contains("# Instructions"))
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: target.deletingLastPathComponent().path)
        #expect(leftovers == ["review"])

        let copied = try #require(await fixture.library.scan(project: project).skills.first?.locations.first { $0.scope == .project })
        let saved = try #require(await fixture.library.versionHistory(for: copied).first)
        #expect(saved.receipt?.fingerprint == location.fingerprint)
        #expect(saved.version == nil)
        #expect(saved.pinned)
        #expect(copied.installedFingerprint == location.fingerprint)
        #expect(!copied.hasLocalModifications)
    }
}
