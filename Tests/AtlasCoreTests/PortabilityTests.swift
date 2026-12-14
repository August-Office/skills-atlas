import Foundation
import Testing
@testable import AtlasCore

struct CollectionTests {
    @Test func collectionsPersistAndPlanBeforeInstalling() async throws {
        let fixture = try ProjectFixture()
        defer { fixture.cleanUp() }
        try fixture.makeSkill(at: ".claude/skills/review", name: "review")
        try fixture.makeSkill(at: ".claude/skills/lint", name: "lint")
        let project = try fixture.folder("app")
        let catalog = await fixture.library.scan()
        let review = try #require(catalog.skills.first { $0.manifest.name == "review" }?.locations.first)
        let lint = try #require(catalog.skills.first { $0.manifest.name == "lint" }?.locations.first)

        var collection = try await fixture.library.createCollection(
            name: "Starter", summary: "Basics", items: [.init(review), .init(lint), .init(review), .init(name: "absent")])
        #expect(collection.items.count == 3)
        collection.summary = "Basics for every repo"
        try await fixture.library.updateCollection(collection)
        #expect(try await fixture.reopened().collections().first?.summary == "Basics for every repo")

        // Pre-existing different copy of lint in the project.
        try fixture.makeSkill(at: "app/.claude/skills/lint", name: "lint", body: "# Local lint")
        let plan = await fixture.library.planCollection(collection, agents: [.claude], project: project, catalog: catalog)
        #expect(plan.items.count == 3)
        #expect(plan.installs.map(\.name) == ["review"])
        #expect(plan.conflicts.map(\.name) == ["lint"])
        #expect(plan.unavailable.map(\.name) == ["absent"])
        #expect(plan.installs.first?.destination == project.appending(path: ".claude/skills/review", directoryHint: .isDirectory).standardizedFileURL)
        #expect(!FileManager.default.fileExists(atPath: project.appending(path: ".claude/skills/review").path), "Planning writes nothing")
        if case .conflict(_, let modified) = plan.conflicts.first?.action { #expect(modified) }

        let report = await fixture.library.execute(plan)
        #expect(report.installedCount == 1)
        #expect(report.failures.isEmpty)
        #expect(try fixture.read(project.appending(path: ".claude/skills/lint/SKILL.md")).contains("Local lint"))

        let again = await fixture.library.planCollection(collection, agents: [.claude], project: project, catalog: catalog)
        #expect(again.items.first { $0.name == "review" }?.action == .alreadyPresent)
        let conflict = try #require(again.conflicts.first)
        let replaced = await fixture.library.execute(again, replacing: [conflict.id])
        #expect(replaced.results.contains { if case .replaced = $0.result { true } else { false } })
        #expect(try !fixture.read(project.appending(path: ".claude/skills/lint/SKILL.md")).contains("Local lint"))

        try await fixture.library.deleteCollection(collection.id)
        #expect(try await fixture.library.collections().isEmpty)
    }

    @Test func conflictChangedAfterReviewIsNotReplaced() async throws {
        let fixture = try ProjectFixture()
        defer { fixture.cleanUp() }
        try fixture.makeSkill(at: ".claude/skills/review", name: "review")
        let project = try fixture.folder("app")
        try fixture.makeSkill(at: "app/.claude/skills/review", name: "review", body: "# Mine")
        let catalog = await fixture.library.scan()
        let collection = SkillCollection(name: "One", items: [.init(try #require(catalog.skills.first?.locations.first { $0.scope == .personal }))])
        let plan = await fixture.library.planCollection(collection, agents: [.claude], project: project, catalog: catalog)
        let conflict = try #require(plan.conflicts.first)
        try fixture.makeSkill(at: "app/.claude/skills/review", name: "review", body: "# Mine, edited again")
        let report = await fixture.library.execute(plan, replacing: [conflict.id])
        #expect(report.failures.count == 1)
        #expect(try fixture.read(project.appending(path: ".claude/skills/review/SKILL.md")).contains("edited again"))
    }
}

struct ExchangeTests {
    @Test func bundledCollectionRoundTripsAndTamperingIsRejected() async throws {
        let fixture = try ProjectFixture()
        defer { fixture.cleanUp() }
        let source = try fixture.makeSkill(at: ".claude/skills/review", name: "review")
        try fixture.write("helper", to: source.appending(path: "scripts/helper.sh"))
        try fixture.write("git", to: source.appending(path: ".git/HEAD"))
        let catalog = await fixture.library.scan()
        let location = try #require(catalog.skills.first?.locations.first)
        let collection = SkillCollection(name: "Team: Review", summary: "Shared", items: [.init(location)])
        let exports = try fixture.folder("exports")

        let archive = try await fixture.library.exportCollection(collection, to: exports, bundlePackages: true, catalog: catalog)
        #expect(archive.lastPathComponent == "Team- Review.atlascollection.zip")
        #expect(try FileManager.default.contentsOfDirectory(atPath: exports.path) == [archive.lastPathComponent])
        await #expect(throws: AtlasError.self) {
            try await fixture.library.exportCollection(collection, to: exports, bundlePackages: true, catalog: catalog)
        }

        // Import on a second Mac that has no copy of the skill.
        let other = try ProjectFixture()
        defer { other.cleanUp() }
        let imported = try await other.library.prepareCollectionImport(from: archive)
        #expect(imported.collection.name == "Team: Review")
        #expect(imported.collection.items.first?.sourcePath == nil)
        let package = try #require(imported.packages.values.first)
        #expect(package.fingerprint == location.fingerprint)
        let files = try await other.library.inventory(folder: package.folder).files.map(\.path)
        #expect(Set(files) == ["SKILL.md", "scripts/helper.sh"])
        let otherProject = try other.folder("app")
        let plan = await other.library.planCollectionImport(imported, agents: [.claude], project: otherProject,
                                                            catalog: other.library.scan())
        #expect(plan.installs.count == 1)
        #expect(await other.library.scan(project: otherProject).skills.isEmpty, "Import installs nothing by itself")
        let report = await other.library.execute(plan)
        #expect(report.installedCount == 1)
        let installed = try #require(await other.library.scan(project: otherProject).skills.first?.locations.first { $0.scope == .project })
        #expect(installed.fingerprint == location.fingerprint)
        #expect(try await other.library.saveImportedCollection(imported).name == "Team: Review")
        await other.library.discardImport(imported)
        #expect(!FileManager.default.fileExists(atPath: package.folder.path))

        // Tamper: change a bundled file but keep the manifest.
        let work = try fixture.folder("tamper")
        try DittoArchive.extract(archive, into: work.appending(path: "x"))
        let top = work.appending(path: "x/Team- Review")
        try fixture.write("echo pwned", to: top.appending(path: "packages/01-review/scripts/helper.sh"))
        let tampered = work.appending(path: "tampered.atlascollection.zip")
        try DittoArchive.create(from: top, at: tampered)
        await #expect(throws: AtlasError.self) { try await other.library.prepareCollectionImport(from: tampered) }
        let imports = other.state.appending(path: "imports")
        #expect((try? FileManager.default.contentsOfDirectory(atPath: imports.path))?.isEmpty ?? true, "Rejected imports leave nothing behind")

        // Tamper: point a package outside its folder.
        let manifestURL = top.appending(path: CollectionManifest.fileName)
        try fixture.write(try fixture.read(manifestURL).replacingOccurrences(of: "packages/01-review", with: "packages/../../etc"),
                          to: manifestURL)
        try fixture.write("helper", to: top.appending(path: "packages/01-review/scripts/helper.sh"))
        let escaped = work.appending(path: "escaped.atlascollection.zip")
        try DittoArchive.create(from: top, at: escaped)
        await #expect(throws: AtlasError.self) { try await other.library.prepareCollectionImport(from: escaped) }
    }

    @Test func manifestOnlyCollectionResolvesLocalCopiesAndRejectsBadFingerprints() async throws {
        let fixture = try ProjectFixture()
        defer { fixture.cleanUp() }
        try fixture.makeSkill(at: ".claude/skills/review", name: "review")
        let catalog = await fixture.library.scan()
        let location = try #require(catalog.skills.first?.locations.first)
        let file = try await fixture.library.exportCollection(
            SkillCollection(name: "Small", items: [.init(location)]), to: fixture.folder("out"), bundlePackages: false, catalog: catalog)
        #expect(file.pathExtension == "atlascollection")
        #expect(try !fixture.read(file).contains(fixture.home.path), "Local paths stay private")

        let imported = try await fixture.library.prepareCollectionImport(from: file)
        #expect(imported.packages.isEmpty)
        let plan = await fixture.library.planCollectionImport(imported, agents: [.claude], project: try fixture.folder("p"), catalog: catalog)
        #expect(plan.installs.first?.source?.path == location.folder.path)

        try fixture.write(try fixture.read(file).replacingOccurrences(of: "sha256:", with: "sha256:zz"), to: file)
        await #expect(throws: AtlasError.self) { try await fixture.library.prepareCollectionImport(from: file) }
        try fixture.write(#"{"format":"something-else","version":1,"name":"x","summary":"","exportedAt":"2026-01-01T00:00:00Z","items":[]}"#, to: file)
        await #expect(throws: AtlasError.self) { try await fixture.library.prepareCollectionImport(from: file) }
    }

    @Test func inventoryAndSkillExportsHoldNoContentsOrRepositoryMetadata() async throws {
        let fixture = try ProjectFixture()
        defer { fixture.cleanUp() }
        let skill = try fixture.makeSkill(at: ".claude/skills/review", name: "review", body: "SECRET-BODY")
        try fixture.makeSkill(at: ".cursor/skills-cursor/loop", name: "loop")
        try fixture.write("git", to: skill.appending(path: ".git/HEAD"))
        try fixture.write("finder", to: skill.appending(path: ".DS_Store"))
        let project = try await fixture.library.addProject(folder: fixture.folder("app"))
        try fixture.makeSkill(at: "app/.claude/skills/review", name: "review", body: "Different")
        let catalog = await fixture.library.scan(projects: [project])
        let out = try fixture.folder("out")

        let files = try await fixture.library.exportInventory(catalog, to: out, baseName: "inventory")
        #expect(files.map(\.lastPathComponent) == ["inventory.json", "inventory.md"])
        let json = try fixture.read(files[0])
        #expect(!json.contains("SECRET-BODY"))
        let decoded = try PortableJSON.decoder().decode(LibraryInventory.self, from: Data(json.utf8))
        #expect(decoded.skills.first { $0.name == "review" }?.copiesDiffer == true)
        #expect(decoded.skills.first { $0.name == "review" }?.copies.contains { $0.projectID == project.id && $0.scope == "project" } == true)
        #expect(decoded.projects.first?.name == "app")
        let loop = try #require(decoded.skills.first { $0.name == "loop" })
        #expect(loop.installedBy == ["Grok Build"] && loop.copies.first?.installedBy == "Grok Build")
        #expect(decoded.skills.first { $0.name == "review" }?.installedBy == [])
        let markdown = try fixture.read(files[1])
        #expect(markdown.contains("Installed by: Grok Build"))
        #expect(markdown.contains("### review") && markdown.contains("Copies differ") && !markdown.contains("SECRET-BODY"))

        let location = try #require(catalog.skills.first { $0.id == "review" }?.locations.first { $0.scope == .personal })
        let zip = try await fixture.library.exportSkill(folder: location.folder, to: out, format: .zip, reviewedFingerprint: location.fingerprint)
        #expect(zip.lastPathComponent == "review.zip")
        let listing = try DittoArchive.run("/usr/bin/zipinfo", ["-1", zip.path], capture: true)
        #expect(listing.contains("review/SKILL.md"))
        #expect(!listing.contains(".git") && !listing.contains(".DS_Store"))
        let folder = try await fixture.library.exportSkill(folder: location.folder, to: out, format: .folder)
        #expect(try await fixture.library.inventory(folder: folder).fingerprint == location.fingerprint)
        #expect(try await fixture.library.inventory(folder: folder).excluded.isEmpty)
        await #expect(throws: AtlasError.self) {
            try await fixture.library.exportSkill(folder: location.folder, to: out, format: .folder)
        }
    }
}

struct LockfileTests {
    @Test func lockfileReportsDriftAndReadsSkillsCLILocks() async throws {
        let fixture = try ProjectFixture()
        defer { fixture.cleanUp() }
        let project = try fixture.folder("app")
        try fixture.makeSkill(at: "app/.claude/skills/review", name: "review")
        try fixture.makeSkill(at: "app/packages/web/.agents/skills/web", name: "web")
        try fixture.makeSkill(at: "app/.agents/skills/from-cli", name: "from-cli")
        try fixture.write(#"{"version":1,"skills":{"from-cli":{"source":"owner/repo","sourceType":"github"},"gone":{"source":"owner/repo","sourceType":"github"}}}"#,
                          to: project.appending(path: "skills-lock.json"))

        let lock = try await fixture.library.generateLockfile(project: project)
        #expect(lock.skills.map(\.path) == [".agents/skills/from-cli", ".claude/skills/review", "packages/web/.agents/skills/web"])
        #expect(lock.skills.allSatisfy { $0.fingerprint?.hasPrefix("sha256:") == true })
        #expect(try await fixture.library.generateLockfile(project: project) == lock, "Deterministic")
        #expect(!FileManager.default.fileExists(atPath: project.appending(path: ProjectLockfile.fileName).path), "Generating writes nothing")
        let written = try await fixture.library.writeLockfile(lock, project: project)
        #expect(written.lastPathComponent == "skills-atlas.lock.json")

        let clean = try await fixture.library.verifyLockfile(project: project)
        #expect(clean.items.allSatisfy { $0.status == .matches })
        #expect(clean.skillsCLI.map(\.name) == ["from-cli", "gone"])
        #expect(clean.skillsCLI.map(\.present) == [true, false])

        try fixture.makeSkill(at: "app/.claude/skills/review", name: "review", body: "# Edited")
        try FileManager.default.removeItem(at: project.appending(path: "packages/web/.agents/skills/web"))
        try fixture.makeSkill(at: "app/.claude/skills/extra", name: "extra")
        let drift = try await fixture.library.verifyLockfile(project: project)
        #expect(drift.hasDrift)
        let status = Dictionary(uniqueKeysWithValues: drift.items.map { ($0.path, $0.status) })
        if case .modified? = status[".claude/skills/review"] {} else { Issue.record("review should be modified") }
        #expect(status["packages/web/.agents/skills/web"] == .missing)
        #expect(status[".claude/skills/extra"] == .unexpected)
        #expect(status[".agents/skills/from-cli"] == .matches)

        try fixture.write(#"{"lockfileVersion":1,"generator":"x","skills":[{"name":"a","path":"../outside","agents":[]}]}"#,
                          to: project.appending(path: ProjectLockfile.fileName))
        await #expect(throws: AtlasError.self) { try await fixture.library.verifyLockfile(project: project) }
    }
}

struct LibraryBackupTests {
    @Test func backsUpAtlasInstalledCopiesAndRestoresThemThroughAReviewedPlan() async throws {
        let fixture = try ProjectFixture()
        defer { fixture.cleanUp() }
        let source = try fixture.makeSkill(at: "downloads/review", name: "review")
        try fixture.write("guide", to: source.appending(path: "references/guide.md"))
        let project = try fixture.folder("app")
        _ = try await fixture.library.install(folder: source, agent: .claude, project: nil)
        _ = try await fixture.library.install(folder: source, agent: .cursor, project: project)
        try fixture.makeSkill(at: ".claude/skills/hand-made", name: "hand-made")
        let personal = fixture.home.appending(path: ".claude/skills/review", directoryHint: .isDirectory)
        let inProject = project.appending(path: ".cursor/skills/review", directoryHint: .isDirectory)
        let original = try await fixture.library.inventory(folder: personal).fingerprint

        let archive = try await fixture.library.backupManagedSkills(to: fixture.folder("backups"))
        #expect(archive.lastPathComponent.hasPrefix("Skills Atlas Backup ") && archive.pathExtension == "zip")

        try FileManager.default.removeItem(at: personal)
        try fixture.write("---\nname: review\ndescription: Test instructions\n---\n# Local edit\n", to: inProject.appending(path: "SKILL.md"))

        let restore = try await fixture.library.prepareRestore(from: archive)
        #expect(restore.manifest.entries.count == 2, "Only Atlas-installed copies are backed up")
        #expect(Set(restore.manifest.entries.compactMap(\.agent)) == ["claude", "cursor"])
        let install = try #require(restore.plan.installs.first)
        #expect(install.destination == personal.standardizedFileURL)
        let conflict = try #require(restore.plan.conflicts.first)
        #expect(conflict.destination == inProject.standardizedFileURL)
        #expect(conflict.action == .conflict(existingFingerprint: try await fixture.library.inventory(folder: inProject).fingerprint,
                                             existingIsModified: true))

        let report = await fixture.library.execute(restore.plan)
        #expect(report.installedCount == 1)
        #expect(try await fixture.library.inventory(folder: personal).fingerprint == original)
        #expect(try fixture.read(inProject.appending(path: "SKILL.md")).contains("Local edit"), "Modified copies stay without an explicit choice")
        let restored = try #require(await fixture.library.scan().skills.first { $0.manifest.name == "review" }?.locations.first { $0.scope == .personal })
        #expect(restored.origin == source.path)

        let replace = await fixture.library.execute(restore.plan, replacing: [conflict.id])
        #expect(replace.results.contains { if case .replaced = $0.result { true } else { false } })
        #expect(try !fixture.read(inProject.appending(path: "SKILL.md")).contains("Local edit"))
        await fixture.library.discardRestore(restore)
    }

    @Test func refusesAnAlteredBackup() async throws {
        let fixture = try ProjectFixture()
        defer { fixture.cleanUp() }
        let source = try fixture.makeSkill(at: "downloads/review", name: "review")
        _ = try await fixture.library.install(folder: source, agent: .claude, project: nil)
        let archive = try await fixture.library.backupManagedSkills(to: fixture.folder("backups"))
        let work = try fixture.folder("work")
        try DittoArchive.extract(archive, into: work.appending(path: "x"))
        let top = try #require(try FileManager.default.contentsOfDirectory(at: work.appending(path: "x"), includingPropertiesForKeys: nil).first)
        let package = try #require(try FileManager.default.contentsOfDirectory(at: top.appending(path: "packages"), includingPropertiesForKeys: nil).first)
        try fixture.write("---\nname: review\ndescription: Test instructions\n---\n# Injected\n", to: package.appending(path: "SKILL.md"))
        let altered = work.appending(path: "altered.zip")
        try DittoArchive.create(from: top, at: altered)
        await #expect(throws: AtlasError.self) { try await fixture.library.prepareRestore(from: altered) }
    }
}

struct ArchiveSafetyTests {
    @Test(arguments: [
        // top/../../evil.txt
        "UEsDBBQAAAAAAFOKeF2DFtyMAQAAAAEAAAASAAAAdG9wLy4uLy4uL2V2aWwudHh0eFBLAQIUAxQAAAAAAFOKeF2DFtyMAQAAAAEAAAASAAAAAAAAAAAAAACAAQAAAAB0b3AvLi4vLi4vZXZpbC50eHRQSwUGAAAAAAEAAQBAAAAAMQAAAAAA",
        // top/l, a symbolic link to /etc
        "UEsDBBQAAAAAAAAAIQCv5eEIBAAAAAQAAAAFAAAAdG9wL2wvZXRjUEsBAhQDFAAAAAAAAAAhAK/l4QgEAAAABAAAAAUAAAAAAAAAAAAAAP+hAAAAAHRvcC9sUEsFBgAAAAABAAEAMwAAACcAAAAAAA=="
    ])
    func rejectsEscapingPathsAndLinksBeforeExtracting(_ encoded: String) async throws {
        let fixture = try ProjectFixture()
        defer { fixture.cleanUp() }
        let archive = fixture.home.appending(path: "evil.atlascollection.zip")
        try #require(Data(base64Encoded: encoded)).write(to: archive)
        let target = fixture.home.appending(path: "x/y")
        #expect(throws: AtlasError.self) { try DittoArchive.extract(archive, into: target) }
        #expect(!FileManager.default.fileExists(atPath: target.path))
        await #expect(throws: AtlasError.self) { try await fixture.library.prepareCollectionImport(from: archive) }
        await #expect(throws: AtlasError.self) { try await fixture.library.prepareRestore(from: archive) }
    }
}
