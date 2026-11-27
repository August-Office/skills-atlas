import Foundation
import Testing
@testable import AtlasCore

struct LibraryTests {
    @Test func discoversSharedLinkedAndAccountSkillsWithoutCountingTrash() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let skill = try fixture.makeSkill(at: ".agents/skills/example")
        let linked = fixture.home.appending(path: ".claude/skills/example")
        try FileManager.default.createDirectory(at: linked.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: linked, withDestinationURL: skill)
        try fixture.makeSkill(at: ".claude/skills/synced/cloud-skill", name: "cloud-skill")
        try fixture.makeSkill(at: ".claude/skills/.trash/old-skill", name: "old-skill")
        let result = await fixture.library.scan()

        #expect(result.issues.isEmpty)
        #expect(Set(result.skills.map(\.id)) == ["example", "cloud-skill"])
        let example = try #require(result.skills.first { $0.id == "example" })
        #expect(example.locations.count == 2)
        // Every agent that reads ~/.agents/skills or ~/.claude/skills.
        #expect(Set(example.agents) == Set(Agent.allCases).subtracting([.continueDev, .kiro, .trae, .antigravity]))
        #expect(example.locations.contains { $0.linked })
        #expect(!example.hasDifferentInstructions)
        #expect(example.locations.allSatisfy { $0.installedAt == nil && $0.canRemove })
        let synced = try #require(result.skills.first { $0.id == "cloud-skill" }?.locations.first)
        #expect(synced.scope == .account)
        #expect(!synced.canRemove)
        #expect(synced.activityName == "anthropic-skills:cloud-skill")
    }

    @Test func pluginCacheIsScannedOnlyOnDemand() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        try fixture.makeSkill(at: ".agents/skills/example")
        try fixture.makeSkill(at: ".codex/plugins/cache/market/plugin/1.0/skills/cached", name: "cached")

        let startup = await fixture.library.scan()
        #expect(startup.skills.map(\.id) == ["example"])

        let expanded = await fixture.library.scan(includePluginCache: true)
        let cached = try #require(expanded.skills.first { $0.id == "cached" })
        #expect(cached.locations.first?.scope == .cache)
        #expect(expanded.skills.count == 2)
    }

    @Test func readsMetadataAndShowsDifferentFilesAcrossScopes() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        try fixture.makeSkill(at: ".agents/skills/example")
        let project = fixture.home.appending(path: "project")
        let folder = try fixture.makeSkill(
            at: "project/.cursor/skills/category/example",
            contents: """
                ---
                name: example
                description: >-
                  A description with
                  a second line.
                license: MIT
                metadata:
                  author: Example
                  version: "2.0"
                ---

                # Project instructions
                """.replacingOccurrences(of: "\n", with: "\r\n")
        )

        let result = await fixture.library.scan(project: project)
        let skill = try #require(result.skills.first)
        #expect(skill.hasDifferentInstructions)
        let location = try #require(skill.locations.first { $0.scope == .project })
        #expect(location.folder.path == folder.path)
        #expect(location.manifest.description == "A description with a second line.")
        #expect(location.manifest.version == "2.0")
        #expect(location.manifest.metadata["author"] == "Example")
        let instructions = try await fixture.library.instructions(for: location.file)
        #expect(instructions.body == "# Project instructions")
        #expect(instructions.frontmatter.hasPrefix("name: example"))
        #expect(location.agents == [.cursor])
        let rescanned = await fixture.library.scan(project: project)
        #expect(rescanned.skills.first?.firstSeen == skill.firstSeen)
    }

    @Test(arguments: [
        ("author: Ada", "**By Another Name**", "Ada"),
        ("metadata:\n  author: { name: Ada }", "", "Ada"),
        ("authors: [Ada, {name: Grace}]", "", "Ada, Grace"),
        ("", "# Example\n\n**By Josh Puckett**\n\nInstructions.", "Josh Puckett"),
        ("", "By [Studio](https://example.org)", "Studio"),
        ("", "# Example\n\nAuthor: @studio", "@studio"),
        ("", "**By default, use the current folder.**", nil),
        ("", "Read the example.\n\nAuthor: Example User", nil),
        ("author: { url: https://example.org }", "", nil),
    ] as [(String, String, String?)])
    func readsExplicitAuthorCredits(_ fields: String, _ body: String, _ expected: String?) throws {
        let text = "---\nname: example\ndescription: Example skill\n\(fields)\n---\n\(body)"
        let manifest = try SkillManifest.read(Data(text.utf8), fallback: "example")
        #expect(manifest.author == expected)
    }

    @Test func copiesPackageAndKeepsReceiptWithoutReplacingDestination() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let folder = try fixture.makeSkill(at: "source/example")
        try fixture.write("Support file", to: folder.appending(path: "references/guide.md"))
        let started = Date()
        #expect(try await fixture.library.install(folder: folder, agent: .claude, project: nil) == "example")
        let reopened = Library(home: fixture.home, stateDirectory: fixture.state, environment: [:])
        let result = await reopened.scan()
        let location = try #require(result.skills.first?.locations.first)
        #expect(location.canRemove)
        let installed = try #require(location.installedAt)
        #expect(installed >= started)
        #expect(location.firstSeen == installed)
        #expect(location.origin == folder.path)
        let contents = try await reopened.inventory(folder: location.folder)
        #expect(Set(contents.files.map(\.path)) == ["SKILL.md", "references/guide.md"])

        await #expect(throws: AtlasError.self) {
            try await reopened.install(folder: folder, agent: .claude, project: nil)
        }
        #expect(try String(contentsOf: location.folder.appending(path: "references/guide.md"), encoding: .utf8) == "Support file")
        #expect(FileManager.default.fileExists(atPath: folder.path))
    }

    @Test func rejectsSymlinkedPackageEntriesWithoutPublishingPartialCopies() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let folder = try fixture.makeSkill(at: "source/example")
        try FileManager.default.createSymbolicLink(at: folder.appending(path: ".hidden-link"), withDestinationURL: fixture.home)
        await #expect(throws: AtlasError.self) {
            try await fixture.library.install(folder: folder, agent: .gemini, project: nil)
        }
        let result = await fixture.library.scan()
        #expect(result.skills.isEmpty)
    }

    @Test func installsReviewedDirectoryPackagesAndRecordsTheirSource() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let page = try #require(URL(string: "https://skills.sh/example/skills/directory-skill"))
        let data = try JSONSerialization.data(withJSONObject: ["files": [
            ["path": "SKILL.md", "contents": "---\nname: directory-skill\ndescription: A test skill\n---\nReview these instructions."],
            ["path": "references/note.md", "contents": "Supporting notes"]
        ]])
        let package = try DirectoryPackage(data: data, page: page, fallbackName: "directory-skill")
        #expect(package.instructions.body == "Review these instructions.")
        #expect(package.entries.map(\.path) == ["SKILL.md", "references/note.md"])
        #expect(try await fixture.library.install(package, agent: .codex, project: nil) == "directory-skill")
        let catalog = await fixture.library.scan()
        let installed = try #require(catalog.skills.first?.locations.first)
        #expect(installed.origin == page.absoluteString)
        #expect(installed.directorySkill?.id == "example/skills/directory-skill")
        #expect(try String(contentsOf: installed.folder.appending(path: "references/note.md"), encoding: .utf8) == "Supporting notes")
        #expect(try await fixture.library.install(folder: installed.folder, agent: .claude, project: nil) == "directory-skill")
        let copies = try #require(await fixture.library.scan().skills.first?.locations)
        #expect(copies.count == 2)
        #expect(copies.allSatisfy { $0.directorySkill?.page == page })
        await #expect(throws: AtlasError.self) {
            try await fixture.library.install(package, agent: .codex, project: nil)
        }
    }

    @Test func resolvesOnlyDirectSkillsDirectoryLinks() throws {
        let shared = try #require(URL(string: "https://www.skills.sh/owner/repo/example/?ref=share#instructions"))
        let skill = try #require(DirectorySkill(page: shared))
        #expect(skill.id == "owner/repo/example")
        #expect(skill.page?.absoluteString == "https://skills.sh/owner/repo/example")
        #expect(skill.installs == nil)
        #expect(skill.canDownload)
        for link in [
            "https://skills.sh.evil.example/owner/repo/example",
            "https://example@skills.sh/owner/repo/example",
            "http://skills.sh/owner/repo/example",
            "https://skills.sh/owner/repo",
            "https://skills.sh/owner%2Frepo/example",
        ] {
            #expect(DirectorySkill(page: try #require(URL(string: link))) == nil)
        }
    }

    @Test func recognizesSkillsCLILockEntriesOnlyForDiscoveredCopies() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let global = try fixture.makeSkill(at: ".agents/skills/bookmark", name: "bookmark")
        let project = fixture.home.appending(path: "project")
        try fixture.makeSkill(at: "project/.agents/skills/bookmark", name: "bookmark")
        try fixture.makeSkill(at: ".cursor/skills/bookmark", name: "bookmark")
        let claude = fixture.home.appending(path: ".claude/skills")
        try FileManager.default.createDirectory(at: claude, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: claude.appending(path: "bookmark"), withDestinationURL: global)
        try fixture.write(
            #"{"version":3,"skills":{"bookmark":{"source":"owner/repo","sourceType":"github","skillName":"original"},"missing":{"source":"owner/repo","sourceType":"github"}}}"#,
            to: fixture.home.appending(path: ".agents/.skill-lock.json")
        )
        try fixture.write(
            #"{"version":2,"skills":{"bookmark":{"source":"team/project","sourceType":"github"}}}"#,
            to: project.appending(path: "skills-lock.json")
        )

        let scan = await fixture.library.scan(project: project)
        let skill = try #require(scan.skills.first)
        #expect(skill.locations.count == 4)
        #expect(skill.locations.compactMap { $0.directorySkill?.id }.sorted() == [
            "owner/repo/original", "owner/repo/original", "team/project/bookmark",
        ])
    }

    @Test(arguments: [["../outside"], ["/absolute"], [".git/config"], ["A.md", "a.md"], ["references", "references/a.md"]])
    func rejectsDirectoryPackagesWithConflictingOrUncontainedPaths(_ paths: [String]) throws {
        let page = try #require(URL(string: "https://skills.sh/example/skills/directory-skill"))
        let files = [["path": "SKILL.md", "contents": "---\nname: directory-skill\ndescription: A test skill\n---\n"]]
            + paths.map { ["path": $0, "contents": "Invalid path"] }
        let data = try JSONSerialization.data(withJSONObject: ["files": files])
        #expect(throws: AtlasError.self) { try DirectoryPackage(data: data, page: page, fallbackName: "directory-skill") }
    }

    @Test func refusesToTrashAnExternallyReplacedFolder() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let folder = try fixture.makeSkill(at: "source/example")
        _ = try await fixture.library.install(folder: folder, agent: .claude, project: nil)
        let before = await fixture.library.scan()
        let location = try #require(before.skills.first?.locations.first)
        try FileManager.default.moveItem(at: location.folder, to: fixture.home.appending(path: "previous"))
        try fixture.makeSkill(at: ".claude/skills/example")

        await #expect(throws: AtlasError.self) { try await fixture.library.moveToTrash(location) }
        let after = await fixture.library.scan()
        #expect(after.skills.first?.locations.first?.installedAt == nil)
        #expect(after.skills.first?.locations.first?.canRemove == true)
    }

    @Test func trashesDiscoveredCopiesAndLeavesLinkTargetsAlone() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let original = try fixture.makeSkill(at: ".agents/skills/example")
        try fixture.write("Supporting file", to: original.appending(path: "guide.md"))
        let link = fixture.home.appending(path: ".claude/skills/example")
        try FileManager.default.createDirectory(at: link.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: original)
        let catalog = await fixture.library.scan()
        let skill = try #require(catalog.skills.first)
        let linkedCopy = try #require(skill.locations.first { $0.folder.path == link.path })
        #expect(linkedCopy.removalKind == .link)

        let trashedLink = try await fixture.library.moveToTrash(linkedCopy)
        defer { if let trashedLink { try? FileManager.default.removeItem(at: trashedLink) } }
        #expect(!exists(link))
        #expect(exists(original.appending(path: "SKILL.md")))

        let physicalCopy = try #require(skill.locations.first { $0.folder.path == original.path })
        #expect(physicalCopy.installedAt == nil)
        let trashedFolder = try await fixture.library.moveToTrash(physicalCopy)
        defer { if let trashedFolder { try? FileManager.default.removeItem(at: trashedFolder) } }
        let removed = try #require(trashedFolder)
        #expect(!exists(original))
        #expect(try String(contentsOf: removed.appending(path: "guide.md"), encoding: .utf8) == "Supporting file")
    }

    @Test func protectsAgentRootsAndDetectsChangedSkillInstructions() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let geminiRoot = try fixture.makeSkill(at: ".gemini/skills", name: "gemini-root")
        let skill = try fixture.makeSkill(at: ".agents/skills/example")
        let catalog = await fixture.library.scan()
        let protected = try #require(catalog.skills.first { $0.id == "gemini-root" }?.locations.first)
        #expect(!protected.canRemove)
        await #expect(throws: AtlasError.self) { try await fixture.library.moveToTrash(protected) }
        #expect(exists(geminiRoot))

        let original = try #require(catalog.skills.first { $0.id == "example" }?.locations.first)
        try fixture.write("---\nname: changed\ndescription: Different skill\n---\n", to: skill.appending(path: "SKILL.md"))
        await #expect(throws: AtlasError.self) { try await fixture.library.moveToTrash(original) }
        #expect(exists(skill))
    }

    @Test func sharingEverythingLeavesBothMacsWithTheSameSkills() async throws {
        let first = try Fixture()
        defer { first.cleanUp() }
        let second = try Fixture()
        defer { second.cleanUp() }
        let cloud = first.home.appending(path: "iCloud Library")
        _ = try first.makeSkill(at: ".agents/skills/alpha", name: "alpha")
        _ = try first.makeSkill(at: ".claude/skills/beta", name: "beta")
        _ = try second.makeSkill(at: ".claude/skills/gamma", name: "gamma")
        try await first.library.prepareICloudFolder(cloud)
        try await second.library.prepareICloudFolder(cloud)

        let shared = try await first.library.addAllToICloud(first.library.scan(iCloudEnabled: true).skills, folder: cloud)
        #expect(shared.added == 2 && shared.skipped.isEmpty)
        _ = try await second.library.addAllToICloud(second.library.scan(iCloudEnabled: true).skills, folder: cloud)
        _ = try await second.library.syncICloud(folder: cloud)
        _ = try await first.library.syncICloud(folder: cloud)

        for mac in [first, second] {
            let names = Set(await mac.library.scan(iCloudEnabled: true).skills.map(\.manifest.name))
            #expect(names == ["alpha", "beta", "gamma"])
        }
        // Sharing again adds nothing: every folder already syncs.
        let again = try await first.library.addAllToICloud(first.library.scan(iCloudEnabled: true).skills, folder: cloud)
        #expect(again.added == 0 && again.skipped.isEmpty)
    }

    @Test func stopSyncingStaysStoppedWhileSharingEverything() async throws {
        let first = try Fixture()
        defer { first.cleanUp() }
        let second = try Fixture()
        defer { second.cleanUp() }
        let cloud = first.home.appending(path: "iCloud Library")
        _ = try first.makeSkill(at: ".agents/skills/alpha", name: "alpha")
        try await first.library.prepareICloudFolder(cloud)
        try await second.library.prepareICloudFolder(cloud)
        _ = try await first.library.addAllToICloud(first.library.scan(iCloudEnabled: true).skills, folder: cloud)
        _ = try await second.library.syncICloud(folder: cloud)

        // Stop on the first Mac: sharing everything again must not put it back.
        let location = try #require(await first.library.scan(iCloudEnabled: true).skills.first?.locations.first)
        try await first.library.stopSyncing(location, folder: cloud)
        let again = try await first.library.addAllToICloud(first.library.scan(iCloudEnabled: true).skills, folder: cloud)
        #expect(again.added == 0)

        // The second Mac sees it leave iCloud and doesn't share its own copy back either.
        _ = try await second.library.syncICloud(folder: cloud)
        let fromSecond = try await second.library.addAllToICloud(second.library.scan(iCloudEnabled: true).skills, folder: cloud)
        #expect(fromSecond.added == 0)
        #expect(try await first.library.syncICloud(folder: cloud).count == 0)

        // Choosing Add to iCloud starts it again.
        let restarted = try #require(await first.library.scan(iCloudEnabled: true).skills.first?.locations.first)
        try await first.library.addToICloud(restarted, folder: cloud)
        #expect(try await second.library.syncICloud(folder: cloud).count == 1)
    }

    @Test func syncsWholeSkillsAndEditsBetweenIndependentMacLibraries() async throws {
        let first = try Fixture()
        defer { first.cleanUp() }
        let second = try Fixture()
        defer { second.cleanUp() }
        let cloud = first.home.appending(path: "iCloud Library")
        let original = try first.makeSkill(at: ".codex/skills/example")
        let script = original.appending(path: "scripts/run.sh")
        try first.write("#!/bin/sh\n", to: script)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)

        try await first.library.prepareICloudFolder(cloud)
        try await second.library.prepareICloudFolder(cloud)
        let sourceCatalog = await first.library.scan()
        let source = try #require(sourceCatalog.skills.first?.locations.first)
        try await first.library.addToICloud(source, folder: cloud)

        let installed = try await second.library.syncICloud(folder: cloud)
        #expect(installed.count == 1)
        #expect(installed.libraryChanged)
        #expect(installed.issues.isEmpty)
        // Installed where the sending Mac had it.
        let destination = second.home.appending(path: ".codex/skills/example")
        let newScript = destination.appending(path: "scripts/run.sh")
        #expect(FileManager.default.isExecutableFile(atPath: newScript.path))
        let catalog = await second.library.scan(iCloudEnabled: true)
        #expect(catalog.skills.first?.locations.first?.isICloudManaged == true)
        #expect(catalog.skills.first?.locations.first?.canRemove == true)
        let idle = try await second.library.syncICloud(folder: cloud)
        #expect(!idle.libraryChanged)
        #expect(idle.issues.isEmpty)

        // Deleted outside Atlas: sync lists it under Removed from This Mac instead of downloading it again.
        try FileManager.default.removeItem(at: destination)
        let deleted = try await second.library.syncICloud(folder: cloud)
        #expect(deleted.issues.isEmpty)
        #expect(!exists(destination))
        let deletedCopy = try #require(deleted.removedCopies.first)
        #expect(deletedCopy.name == "example")
        #expect(try await second.library.syncICloud(folder: cloud).removedCopies.count == 1)
        #expect(!exists(destination))
        try await second.library.restoreICloudCopy(deletedCopy, folder: cloud)
        #expect(FileManager.default.isExecutableFile(atPath: newScript.path))
        let restored = try await second.library.syncICloud(folder: cloud)
        #expect(restored.issues.isEmpty)
        #expect(restored.removedCopies.isEmpty)

        try second.write("An edit from the other Mac", to: destination.appending(path: "references/notes.md"))
        let outgoing = try await second.library.syncICloud(folder: cloud)
        let incoming = try await first.library.syncICloud(folder: cloud)
        #expect(outgoing.issues.isEmpty)
        #expect(incoming.issues.isEmpty)
        #expect(try String(contentsOf: original.appending(path: "references/notes.md"), encoding: .utf8) == "An edit from the other Mac")
        #expect(!FileManager.default.fileExists(atPath: first.home.appending(path: ".agents/skills/example").path))

        let secondCatalog = await second.library.scan(iCloudEnabled: true)
        let secondLocation = try #require(secondCatalog.skills.first?.locations.first)
        let trashed = try await second.library.moveToTrash(secondLocation)
        defer { if let trashed { try? FileManager.default.removeItem(at: trashed) } }
        let reopened = Library(home: second.home, stateDirectory: second.state, environment: [:])
        let suppressed = try await reopened.syncICloud(folder: cloud)
        #expect(!exists(destination))
        #expect(exists(original))
        #expect(suppressed.count == 1)
        let removedCopy = try #require(suppressed.removedCopies.first)
        try await reopened.restoreICloudCopy(removedCopy, folder: cloud)
        let reinstalled = try await reopened.syncICloud(folder: cloud)
        #expect(reinstalled.issues.isEmpty)
        #expect(reinstalled.removedCopies.isEmpty)
        #expect(exists(destination))

        let synced = await first.library.scan(iCloudEnabled: true)
        let syncedLocation = try #require(synced.skills.first?.locations.first)
        try await first.library.stopSyncing(syncedLocation, folder: cloud)
        let removed = try await second.library.syncICloud(folder: cloud)
        #expect(removed.count == 0)
        let afterRemoval = await second.library.scan(iCloudEnabled: true)
        #expect(afterRemoval.skills.first?.locations.first?.isICloudManaged == false)
        #expect(FileManager.default.fileExists(atPath: newScript.path))
    }

    @Test func preservesDivergingAndUnmanagedLocalCopies() async throws {
        let first = try Fixture()
        defer { first.cleanUp() }
        let second = try Fixture()
        defer { second.cleanUp() }
        let third = try Fixture()
        defer { third.cleanUp() }
        let cloud = first.home.appending(path: "iCloud Library")
        let original = try first.makeSkill(at: ".claude/skills/example")
        let unrelated = try third.makeSkill(at: ".claude/skills/example")
        try third.write("Independent version", to: unrelated.appending(path: "notes.md"))
        try await first.library.prepareICloudFolder(cloud)
        let catalog = await first.library.scan()
        let source = try #require(catalog.skills.first?.locations.first)
        try await first.library.addToICloud(source, folder: cloud)

        let blocked = try await third.library.syncICloud(folder: cloud)
        #expect(blocked.issues.isEmpty)
        #expect(blocked.conflicts.count == 1)
        #expect(!blocked.libraryChanged)
        #expect(try String(contentsOf: unrelated.appending(path: "notes.md"), encoding: .utf8) == "Independent version")

        let installed = try await second.library.syncICloud(folder: cloud)
        #expect(installed.issues.isEmpty)
        let localNotes = second.home.appending(path: ".claude/skills/example/notes.md")
        try second.write("Edited on second Mac", to: localNotes)
        try first.write("Edited on first Mac", to: original.appending(path: "notes.md"))
        let outgoing = try await first.library.syncICloud(folder: cloud)
        #expect(outgoing.issues.isEmpty)
        let conflict = try await second.library.syncICloud(folder: cloud)
        #expect(conflict.issues.isEmpty)
        #expect(conflict.conflicts.count == 1)
        #expect(try String(contentsOf: localNotes, encoding: .utf8) == "Edited on second Mac")
        let store = CloudSkillStore(folder: cloud.appending(path: "Skills"))
        #expect(try CloudSkillStore(folder: cloud).keys().isEmpty)
        let snapshot = try store.read(filename: "example.atlasskill")
        let remote = try #require(snapshot)
        let unpacked = first.home.appending(path: "unpacked")
        try remote.write(to: unpacked)
        #expect(try String(contentsOf: unpacked.appending(path: "notes.md"), encoding: .utf8) == "Edited on first Mac")

        // Compare, then keep iCloud's: this Mac's edit goes to Earlier Versions and sync carries on.
        let found = try #require(conflict.conflicts.first)
        let difference = try await second.library.compareICloudConflict(found, folder: cloud)
        #expect(difference.modified.map(\.path) == ["notes.md"])
        try await second.library.resolveICloudConflict(found, keep: .iCloud, folder: cloud)
        #expect(try String(contentsOf: localNotes, encoding: .utf8) == "Edited on first Mac")
        let kept = await second.library.backups.versions(for: "example")
        #expect(kept.first?.reason == .iCloud)
        let keptNotes = try #require(kept.first).packageFolder.appending(path: "notes.md")
        #expect(try String(contentsOf: keptNotes, encoding: .utf8) == "Edited on second Mac")
        #expect(try await second.library.syncICloud(folder: cloud).conflicts.isEmpty)

        // Keep this Mac's on the third: iCloud takes its copy, and the iCloud copy it replaced is saved.
        let thirdConflict = try #require(try await third.library.syncICloud(folder: cloud).conflicts.first)
        try await third.library.resolveICloudConflict(thirdConflict, keep: .thisMac, folder: cloud)
        let uploaded = try #require(try store.read(filename: "example.atlasskill"))
        let uploadedFolder = first.home.appending(path: "uploaded")
        try uploaded.write(to: uploadedFolder)
        #expect(try String(contentsOf: uploadedFolder.appending(path: "notes.md"), encoding: .utf8) == "Independent version")
        let replaced = try #require(await third.library.backups.versions(for: "example").first)
        #expect(try String(contentsOf: replaced.packageFolder.appending(path: "notes.md"), encoding: .utf8) == "Edited on first Mac")

        // A Mac that hadn't changed its copy takes the new one, keeping the old one in Earlier Versions.
        let firstPass = try await first.library.syncICloud(folder: cloud)
        #expect(firstPass.conflicts.isEmpty && firstPass.issues.isEmpty)
        #expect(try String(contentsOf: original.appending(path: "notes.md"), encoding: .utf8) == "Independent version")
        #expect(await first.library.backups.versions(for: "example").first?.reason == .iCloud)

        // A conflict found earlier can't be resolved once either side has moved on.
        try second.write("Edited again", to: localNotes)
        try await #require(throws: AtlasError.self) {
            try await second.library.resolveICloudConflict(found, keep: .thisMac, folder: cloud)
        }
    }

    @Test func rejectsArchivePathsThatEscapeTheSkillFolder() throws {
        let malicious = Data(#"{"version":1,"entries":[{"path":"../outside","contents":"YQ=="}]}"#.utf8)
        #expect(throws: AtlasError.self) { try CloudSkill(data: malicious) }
    }

    @Test func readsOnlySuccessfulClaudeCallsAndDeduplicatesRepeatedLogs() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        try fixture.makeSkill(at: ".claude/skills/example")
        let log = """
            {"type":"assistant","timestamp":"2026-04-01T10:00:00.000Z","message":{"model":"claude-sonnet","content":[{"type":"tool_use","id":"good","name":"Skill","input":{"skill":"example"}},{"type":"tool_use","id":"bad","name":"Skill","input":{"skill":"example"}},{"type":"tool_use","id":"unanswered","name":"Skill","input":{"skill":"example"}}]}}
            {"type":"user","message":{"content":[{"type":"tool_result","tool_use_id":"good"},{"type":"tool_result","tool_use_id":"bad","is_error":true}]}}
            {"type":"assistant","timestamp":"2026-04-02T10:00:00Z","message":{"model":"claude-opus","content":[{"type":"tool_use","id":"other","name":"Skill","input":{"skill":"example"}}]}}
            {"type":"user","message":{"content":[{"type":"tool_result","tool_use_id":"other"}]}}
            """
        try fixture.write(log, to: fixture.home.appending(path: ".claude/projects/project/history.jsonl"))
        try fixture.write(log, to: fixture.home.appending(path: ".claude/projects/project/fork.jsonl"))
        let snapshot = try await fixture.library.refreshActivity(agents: [.claude])
        let scan = await fixture.library.scan()
        let skill = try #require(scan.skills.first)
        let summary = snapshot.summary(for: scan.skills)
        let models = summary.breakdown(by: .model, skill: skill.id)
        let coverage = try #require(snapshot.coverage[.claude])
        #expect(coverage.files - coverage.skipped == 2)
        #expect(models.map(\.id) == ["claude-opus", "claude-sonnet"])
        #expect(models.map(\.counts.observed) == [1, 1])
        #expect(summary.daily(skill: skill.id).map(\.counts.observed) == [1, 1])
    }

    @Test func readsGeminiCallsWithModelAndIgnoresRewoundOrFailedCalls() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        try fixture.makeSkill(at: ".gemini/skills/example")
        let log = """
            {"id":"one","type":"gemini","timestamp":"2026-04-01T10:00:00Z","model":"gemini-flash","toolCalls":[{"name":"activate_skill","id":"ok","status":"success","args":{"name":"example"}},{"name":"activate_skill","id":"failed","status":"error","args":{"name":"example"}}]}
            {"id":"two","type":"gemini","timestamp":"2026-04-01T11:00:00Z","model":"gemini-pro","toolCalls":[{"name":"activate_skill","id":"removed","status":"success","args":{"name":"example"}}]}
            {"$rewindTo":"one"}
            """
        try fixture.write(log, to: fixture.home.appending(path: ".gemini/tmp/project/chats/session-1.jsonl"))
        let legacy = """
            {"messages":[{"id":"legacy","type":"gemini","timestamp":"2026-04-01T10:00:00Z","model":"gemini-flash","toolCalls":[{"name":"activate_skill","id":"legacy","status":"success","args":{"name":"example"}}]}]}
            """
        try fixture.write(legacy, to: fixture.home.appending(path: ".gemini/tmp/project/chats/session-2.json"))
        let snapshot = try await fixture.library.refreshActivity(agents: [.gemini])
        let scan = await fixture.library.scan()
        let skill = try #require(scan.skills.first)
        let summary = snapshot.summary(for: scan.skills)
        let models = summary.breakdown(by: .model, skill: skill.id)
        let coverage = try #require(snapshot.coverage[.gemini])
        #expect(coverage.files - coverage.skipped == 2)
        #expect(summary.breakdown(by: .agent, skill: skill.id).map(\.id) == [Agent.gemini.rawValue])
        #expect(models.map(\.id) == ["gemini-flash"])
        #expect(models.map(\.counts.observed) == [2])
        #expect(summary.daily(skill: skill.id).map(\.counts.observed) == [2])
    }

    struct Fixture {
        let home: URL
        var state: URL { home.appending(path: "atlas-state") }
        let library: Library

        init() throws {
            home = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
                .appending(path: "skills-atlas-tests-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
            library = Library(home: home, stateDirectory: home.appending(path: "atlas-state"), environment: [:])
        }

        @discardableResult
        func makeSkill(at relative: String, name: String = "example", contents: String? = nil) throws -> URL {
            let folder = home.appending(path: relative)
            let manifest = contents ?? "---\nname: \(name)\ndescription: Test instructions\n---\n# Instructions\n"
            try write(manifest, to: folder.appending(path: "SKILL.md"))
            return folder
        }

        func write(_ content: String, to url: URL) throws {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try content.write(to: url, atomically: true, encoding: .utf8)
        }

        func cleanUp() { try? FileManager.default.removeItem(at: home) }
    }
}
