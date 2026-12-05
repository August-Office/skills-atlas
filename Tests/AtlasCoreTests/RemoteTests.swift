import Foundation
import Testing
@testable import AtlasCore

struct GitHubReferenceTests {
    @Test(arguments: [
        ("anthropics/skills", "anthropics", "skills", nil, ""),
        ("github.com/anthropics/skills", "anthropics", "skills", nil, ""),
        ("https://github.com/anthropics/skills.git", "anthropics", "skills", nil, ""),
        ("https://github.com/anthropics/skills/", "anthropics", "skills", nil, ""),
        ("https://github.com/anthropics/skills/tree/main/skills/pdf", "anthropics", "skills", "main", "skills/pdf"),
        ("https://github.com/anthropics/skills/tree/v1.2", "anthropics", "skills", "v1.2", ""),
        ("https://github.com/anthropics/skills/blob/main/skills/pdf/SKILL.md", "anthropics", "skills", "main", "skills/pdf"),
        ("https://github.com/o/r/blob/abc123/SKILL.md", "o", "r", "abc123", ""),
    ] as [(String, String, String, String?, String)])
    func parsesSupportedForms(_ text: String, _ owner: String, _ repo: String, _ ref: String?, _ path: String) throws {
        let reference = try #require(GitHubReference(text))
        #expect(reference.owner == owner)
        #expect(reference.repo == repo)
        #expect(reference.ref == ref)
        #expect(reference.path == path)
        #expect(reference.provenanceKey == "github.com/\(owner)/\(repo)".lowercased())
    }

    @Test(arguments: [
        "anthropics", "a/b/c", "http://github.com/o/r", "https://gitlab.com/o/r", "https://github.com.evil.com/o/r",
        "https://user@github.com/o/r", "https://github.com/o/r/tree/main/../../etc", "https://github.com/o/r/blob/main/README.md",
        "https://github.com/o/r/issues/1", "https://github.com/-o/r", "https://github.com/o/r/tree/--upload-pack=x",
    ])
    func rejectsOtherLinks(_ text: String) {
        #expect(GitHubReference(text) == nil)
    }
}

struct GitHubSourceTests {
    static let repository: [String: String] = [
        "README.md": "# Skills",
        "skills/pdf/SKILL.md": "---\nname: pdf\ndescription: Read PDFs\nlicense: MIT\ncompatibility: Requires poppler\nmetadata:\n  author: Octo\n  version: \"1.2\"\n---\nUse pdftotext.\n",
        "skills/pdf/scripts/extract.sh": "echo extract\n",
        "skills/docx/SKILL.md": skillText("docx", description: "Edit documents"),
        "skills/docx/reference/notes.md": "Notes\n",
    ]

    @Test func listsEverySkillWithOneTreeCallAndReadsManifests() async throws {
        let github = FakeGitHub(Self.repository)
        let (client, transport) = github.client()
        let listing = try await GitHubSource(reference: try #require(GitHubReference("octo/skills")), client: client).list()

        #expect(transport.apiRequests.count == 1)
        #expect(transport.apiRequests.first?.url?.path == "/repos/octo/skills/git/trees/HEAD")
        #expect(transport.apiRequests.first?.url?.query == "recursive=1")
        #expect(listing.skills.map(\.name).sorted() == ["docx", "pdf"])
        let pdf = try #require(listing.skills.first { $0.name == "pdf" })
        #expect(pdf.description == "Read PDFs")
        #expect(pdf.license == "MIT")
        #expect(pdf.version == "1.2")
        #expect(pdf.author == "Octo")
        #expect(pdf.compatibility == "Requires poppler")
        #expect(pdf.provenanceKey == "github.com/octo/skills")
        #expect(pdf.provenance.path == "skills/pdf")
        #expect(pdf.provenance.tree?.count == 40)
        let docx = try #require(listing.skills.first { $0.name == "docx" })
        #expect(docx.compatibility == nil)
        #expect(docx.author == nil)
        let rateLimit = await client.rateLimit
        #expect(rateLimit?.limit == 60)
        #expect(rateLimit?.remaining == 59)
    }

    @Test func narrowsListingToAFolderLink() async throws {
        let github = FakeGitHub(Self.repository)
        let (client, _) = github.client()
        let reference = try #require(GitHubReference("https://github.com/octo/skills/tree/main/skills/docx"))
        let listing = try await GitHubSource(reference: reference, client: client).list()
        #expect(listing.skills.map(\.name) == ["docx"])
        #expect(listing.skills.first?.provenance.ref == "main")
    }

    @Test func reusesCachedTreesWithETagsAndFreshness() async throws {
        let github = FakeGitHub(Self.repository)
        let reference = try #require(GitHubReference("octo/skills"))
        let (fresh, freshTransport) = github.client(freshness: 600)
        _ = try await fresh.tree(reference)
        _ = try await fresh.tree(reference)
        #expect(freshTransport.apiRequests.count == 1)

        let (conditional, transport) = github.client(freshness: 0)
        let first = try await conditional.tree(reference)
        let second = try await conditional.tree(reference)
        #expect(transport.apiRequests.count == 2)
        #expect(transport.apiRequests.last?.value(forHTTPHeaderField: "If-None-Match") == "\"rev-1\"")
        #expect(first.sha == second.sha)
    }

    @Test func persistsTheETagCacheOnDisk() async throws {
        let github = FakeGitHub(Self.repository)
        let reference = try #require(GitHubReference("octo/skills"))
        let cache = FileManager.default.temporaryDirectory.appending(path: "atlas-cache-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: cache) }
        let transport = StubTransport { github.reply($0) }
        _ = try await GitHubClient(transport: transport, cacheDirectory: cache, freshness: 0).tree(reference)
        _ = try await GitHubClient(transport: transport, cacheDirectory: cache, freshness: 0).tree(reference)
        #expect(transport.apiRequests.last?.value(forHTTPHeaderField: "If-None-Match") == "\"rev-1\"")
    }

    @Test func reportsRateLimitsWithResetTimeAndTokenHint() async throws {
        let github = FakeGitHub(Self.repository)
        github.exhausted = true
        let (client, _) = github.client()
        let error = await #expect(throws: GitHubRateLimitError.self) {
            try await client.tree(try #require(GitHubReference("octo/skills")))
        }
        let limit = try #require(error?.rateLimit)
        #expect(limit.remaining == 0)
        #expect(limit.reset > Date())
        let message = try #require(error?.errorDescription)
        #expect(message.contains("resets at"))
        #expect(message.contains("token"))
    }

    @Test func checkerStopsAtTheFirstRateLimit() async throws {
        let github = FakeGitHub(Self.repository)
        github.exhausted = true
        let (client, transport) = github.client()
        let home = try TestHome()
        defer { home.cleanUp() }
        try home.makeSkill(at: ".claude/skills/pdf", name: "pdf")
        let location = try #require(await home.library.scan().skills.first?.locations.first)
        let candidates = ["octo/a", "octo/b", "octo/c"].map {
            UpdateCandidate(location: location, reference: GitHubReference($0)!, pathKnown: false, recordedTree: nil,
                            installedFingerprint: nil, lockEntry: nil)
        }
        let statuses = await UpdateChecker(client: client).check(candidates)
        #expect(transport.apiRequests.count == 1)
        #expect(statuses.count == 3)
        #expect(statuses.allSatisfy { if case .failed = $0.state { true } else { false } })
    }

    @Test func stagesAVerifiedPackageWithProvenance() async throws {
        let github = FakeGitHub(Self.repository)
        github.set("skills/pdf/scripts/extract.sh", "echo extract\n", executable: true)
        let (client, _) = github.client()
        let source = GitHubSource(reference: try #require(GitHubReference("octo/skills")), client: client)
        let pdf = try #require(try await source.list().skills.first { $0.name == "pdf" })
        let staged = try await source.stage(pdf)
        #expect(Set(staged.inventory.files.map(\.path)) == ["SKILL.md", "scripts/extract.sh"])
        #expect(staged.inventory.executableFiles.map(\.path) == ["scripts/extract.sh"])
        #expect(staged.provenance.kind == .github)
        #expect(staged.provenance.commit == github.commitSHA)
        #expect(staged.provenance.tree == pdf.provenance.tree)
        #expect(try GitHash.tree(of: staged.folder) == staged.provenance.tree)
        #expect(staged.provenance.version == "1.2")
        #expect(staged.remote?.lastUpdated == (try? Date("2026-11-01T10:00:00Z", strategy: .iso8601)))
        #expect(staged.origin.hasPrefix("https://github.com/octo/skills/tree/\(github.commitSHA)/skills/pdf"))

        let home = try TestHome()
        defer { home.cleanUp() }
        #expect(try await home.library.install(staged, agent: .claude, project: nil) == "pdf")
        let catalog = await home.library.scan()
        let location = try #require(catalog.skills.first?.locations.first)
        #expect(location.provenance == "github.com/octo/skills")
        let receipt = try #require(await home.library.receipt(for: location))
        #expect(receipt.provenance?.tree == staged.provenance.tree)
        #expect(receipt.provenance?.path == "skills/pdf")
        #expect(receipt.fingerprint == staged.fingerprint)
        #expect(pdf.installStatus(in: catalog.skills).isInstalled)

        let folder = staged.folder
        staged.discard()
        #expect(!FileManager.default.fileExists(atPath: folder.path))
    }

    @Test func refusesLinksAndFilesThatDontMatchTheTree() async throws {
        let github = FakeGitHub(Self.repository)
        github.link("skills/docx/escape", to: "/etc/passwd")
        let (client, _) = github.client()
        let docx = try #require(GitHubReference("https://github.com/octo/skills/tree/main/skills/docx"))
        await #expect(throws: AtlasError.self) { try await GitHubSource.stage(docx, client: client) }

        // The raw server returns different bytes than the tree promises.
        let tampered = FakeGitHub(Self.repository)
        let tree = try tampered.treeJSON()
        let transport = StubTransport { request in
            if request.url?.host == "raw.githubusercontent.com" { return (200, [:], Data("evil".utf8)) }
            if request.url?.path.contains("/git/trees/") == true { return (200, [:], tree) }
            return tampered.reply(request)
        }
        let pdf = try #require(GitHubReference("https://github.com/octo/skills/tree/main/skills/pdf"))
        await #expect(throws: AtlasError.self) {
            try await GitHubSource.stage(pdf, client: GitHubClient(transport: transport, freshness: 0))
        }
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["ATLAS_NETWORK"] == "1"))
    func liveListsAnthropicSkills() async throws {
        let client = GitHubClient()
        let listing = try await GitHubSource(reference: try #require(GitHubReference("anthropics/skills")), client: client).list()
        let limit = await client.rateLimit
        print("Live: \(listing.skills.count) skills; \(listing.skills.prefix(5).map(\.name)); quota \(limit?.remaining ?? -1)/\(limit?.limit ?? -1)")
        #expect(listing.skills.count >= 10)
        #expect(listing.skills.contains { $0.description?.isEmpty == false })
    }
}

struct ZipSourceTests {
    func write(_ items: [ZipBuilder.Item]) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: "atlas-zip-\(UUID().uuidString).zip")
        try ZipBuilder.build(items).write(to: url)
        return url
    }

    @Test func extractsStoredAndDeflatedEntriesAndSkipsFinderMetadata() async throws {
        let body = String(repeating: "Repeated instructions line.\n", count: 200)
        let file = try write([
            .init(name: "my-skill/", mode: 0o040755),
            .init(name: "my-skill/SKILL.md", data: Data(skillText("my-skill", body: body).utf8), deflate: true),
            .init(name: "my-skill/run.sh", data: Data("echo hi\n".utf8), mode: 0o100755),
            .init(name: "__MACOSX/my-skill/._SKILL.md", data: Data("junk".utf8)),
            .init(name: "my-skill/.DS_Store", data: Data("junk".utf8)),
        ])
        defer { try? FileManager.default.removeItem(at: file) }
        let source = ZipSource(file: file)
        let listing = try await source.list()
        #expect(listing.skills.map(\.name) == ["my-skill"])
        #expect(!listing.warnings.isEmpty)
        let staged = try await source.stage(try #require(listing.skills.first))
        #expect(Set(staged.inventory.files.map(\.path)) == ["SKILL.md", "run.sh"])
        #expect(staged.inventory.executableFiles.map(\.path) == ["run.sh"])
        #expect(staged.instructions.body.hasPrefix("Repeated instructions line."))
        #expect(staged.provenance.kind == .zip)
        #expect(staged.provenance.contentHash?.hasPrefix("sha256:") == true)
    }

    @Test func extractsArchivesMadeByDitto() async throws {
        let home = try TestHome()
        defer { home.cleanUp() }
        let folder = try home.makeSkill(at: "zip-source/ditto-skill", name: "ditto-skill")
        try home.write(String(repeating: "Large reference text. ", count: 5_000), to: folder.appending(path: "references/big.md"))
        let archive = home.home.appending(path: "skill.zip")
        let process = try Process.run(URL(fileURLWithPath: "/usr/bin/ditto"),
                                      arguments: ["-c", "-k", "--keepParent", folder.path, archive.path])
        process.waitUntilExit()
        let staged = try await ZipSource(file: archive).stage(path: "ditto-skill")
        #expect(staged.manifest.name == "ditto-skill")
        let original = try PackageScanner.inventory(of: folder)
        #expect(staged.fingerprint == original.fingerprint)
    }

    static let attacks: [(String, [ZipBuilder.Item])] = [
        ("traversal", [.init(name: "SKILL.md", data: Data(skillText("x").utf8)), .init(name: "../evil.sh", data: Data("x".utf8))]),
        ("nested traversal", [.init(name: "SKILL.md", data: Data(skillText("x").utf8)), .init(name: "a/../../evil", data: Data("x".utf8))]),
        ("absolute", [.init(name: "SKILL.md", data: Data(skillText("x").utf8)), .init(name: "/etc/evil", data: Data("x".utf8))]),
        ("backslash", [.init(name: "SKILL.md", data: Data(skillText("x").utf8)), .init(name: "..\\evil", data: Data("x".utf8))]),
        ("symlink", [.init(name: "SKILL.md", data: Data(skillText("x").utf8)), .init(name: "link", data: Data("/etc/passwd".utf8), mode: 0o120777)]),
        ("fifo", [.init(name: "SKILL.md", data: Data(skillText("x").utf8)), .init(name: "pipe", mode: 0o010644)]),
        ("case collision", [.init(name: "SKILL.md", data: Data(skillText("x").utf8)), .init(name: "Notes.md"), .init(name: "notes.md")]),
        ("duplicate", [.init(name: "SKILL.md", data: Data(skillText("x").utf8)), .init(name: "SKILL.md", data: Data(skillText("y").utf8))]),
        ("file and folder", [.init(name: "SKILL.md", data: Data(skillText("x").utf8)), .init(name: "ref"), .init(name: "ref/a.md")]),
        ("declared bomb", [.init(name: "SKILL.md", data: Data(skillText("x").utf8)), .init(name: "big.bin", data: Data("x".utf8), declaredSize: 200 * 1024 * 1024)]),
        ("lying bomb", [.init(name: "SKILL.md", data: Data(skillText("x").utf8)),
                        .init(name: "bomb.bin", data: Data(count: 4 * 1024 * 1024), deflate: true, declaredSize: 1024)]),
    ]

    @Test(arguments: attacks.map(\.0))
    func rejectsUnsafeArchives(_ name: String) async throws {
        let items = try #require(Self.attacks.first { $0.0 == name }?.1)
        let file = try write(items)
        defer { try? FileManager.default.removeItem(at: file) }
        await #expect(throws: AtlasError.self) { try await ZipSource(file: file).stage(path: "") }
    }

    @Test func rejectsTooManyEntries() throws {
        let items = [ZipBuilder.Item(name: "SKILL.md", data: Data(skillText("x").utf8))]
            + (0...PackageLimits.maxEntries).map { ZipBuilder.Item(name: "f\($0)") }
        #expect(throws: AtlasError.self) { try ZipArchive(ZipBuilder.build(items)) }
    }
}

struct GitSourceTests {
    /// A bare repository with two skills, one with an executable script, built with the real git.
    func makeRepository(in home: TestHome) async throws -> URL {
        let work = home.home.appending(path: "work")
        try home.write(skillText("alpha"), to: work.appending(path: "skills/alpha/SKILL.md"))
        try home.write("echo alpha\n", to: work.appending(path: "skills/alpha/run.sh"))
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: work.appending(path: "skills/alpha/run.sh").path)
        try home.write(skillText("beta"), to: work.appending(path: "skills/beta/SKILL.md"))
        try FileManager.default.createSymbolicLink(atPath: work.appending(path: "skills/beta/link").path, withDestinationPath: "/etc/passwd")
        let bare = home.home.appending(path: "remote.git")
        let git = ["-c", "user.name=Test", "-c", "user.email=test@example.com", "-c", "commit.gpgsign=false"]
        for arguments in [["init", "-q", "-b", "main", work.path], ["-C", work.path, "add", "."],
                          git + ["-C", work.path, "commit", "-q", "-m", "Initial"],
                          ["clone", "-q", "--bare", work.path, bare.path]] {
            let result = try await ProcessRunner.run(URL(fileURLWithPath: "/usr/bin/git"), arguments: arguments,
                                                     environment: ["PATH": "/usr/bin:/bin", "HOME": home.home.path, "GIT_CONFIG_GLOBAL": "/dev/null"])
            #expect(result.status == 0, "\(arguments): \(result.errorOutput)")
        }
        return bare
    }

    @Test(.enabled(if: FileManager.default.isExecutableFile(atPath: "/Library/Developer/CommandLineTools/usr/bin/git")
                   || FileManager.default.fileExists(atPath: "/Applications/Xcode.app")))
    func clonesWithoutCheckoutAndStagesVerifiedFiles() async throws {
        let home = try TestHome()
        defer { home.cleanUp() }
        let bare = try await makeRepository(in: home)
        let source = try GitSource(url: "file://" + bare.path, ref: "main")
        let listing = try await source.list()
        #expect(listing.skills.map(\.name).sorted() == ["alpha", "beta"])
        #expect(listing.revision?.count == 40)

        let alpha = try #require(listing.skills.first { $0.name == "alpha" })
        let staged = try await source.stage(alpha)
        #expect(Set(staged.inventory.files.map(\.path)) == ["SKILL.md", "run.sh"])
        #expect(staged.inventory.executableFiles.map(\.path) == ["run.sh"])
        #expect(staged.provenance.kind == .git)
        #expect(staged.provenance.commit == listing.revision)
        // Atlas's local git tree hash agrees with git's own.
        #expect(try GitHash.tree(of: staged.folder) == staged.provenance.tree)
        #expect(staged.remote?.lastUpdated != nil)

        let beta = try #require(listing.skills.first { $0.name == "beta" })
        await #expect(throws: AtlasError.self) { try await source.stage(beta) }
    }

    @Test func rejectsUnsafeURLsAndRefs() {
        for url in ["-oProxyCommand=evil", "ext::sh -c evil", "http://example.com/repo.git", "", "relative/path"] {
            #expect(throws: AtlasError.self) { try GitSource(url: url) }
        }
        #expect(throws: AtlasError.self) { try GitSource(url: "https://example.com/r.git", ref: "--upload-pack=evil") }
        #expect(GitSource.redacted("https://user:secret@example.com/r.git") == "https://example.com/r.git")
    }
}

struct SkillsCLILockTests {
    @Test func readsGlobalAndProjectLocksWithHashes() async throws {
        let home = try TestHome()
        defer { home.cleanUp() }
        let folder = try home.makeSkill(at: ".agents/skills/find-skills", name: "find-skills")
        let tree = try #require(try GitHash.tree(of: folder))
        try home.writeJSON([
            "version": 3,
            "skills": ["find-skills": [
                "source": "vercel-labs/skills", "sourceType": "github", "sourceUrl": "https://github.com/vercel-labs/skills.git",
                "skillPath": "skills/find-skills/SKILL.md", "skillFolderHash": tree,
                "installedAt": "2026-01-01T00:00:00.000Z", "updatedAt": "2026-01-02T00:00:00.000Z",
            ]],
            "dismissed": ["findSkillsPrompt": true], "lastSelectedAgents": ["claude-code"],
        ], to: ".agents/.skill-lock.json")
        let project = home.home.appending(path: "project")
        let local = try home.makeSkill(at: "project/.agents/skills/pdf", name: "pdf")
        let hash = try SkillsCLILock.computedHash(of: local)
        try home.writeJSON(["version": 2, "skills": ["pdf": [
            "source": "anthropics/skills", "sourceType": "github", "commit": String(repeating: "a", count: 40),
            "skillPath": "skills/pdf/SKILL.md", "computedHash": hash,
        ]]], to: "project/skills-lock.json")

        let entries = await home.library.skillsCLIEntries(project: project)
        #expect(entries.map(\.name) == ["find-skills", "pdf"])
        let global = try #require(entries.first)
        #expect(global.scope == .global)
        #expect(global.provenance.tree == tree)
        #expect(global.provenance.path == "skills/find-skills")
        #expect(global.provenance.github?.provenanceKey == "github.com/vercel-labs/skills")
        #expect(global.installedAt != nil)
        #expect(await home.library.skillsCLIHasLocalModifications(global) == false)
        let projectEntry = try #require(entries.last)
        #expect(projectEntry.scope == .project)
        #expect(projectEntry.provenance.contentHash == "sha256:" + hash)
        #expect(await home.library.skillsCLIHasLocalModifications(projectEntry) == false)

        try home.write("edited", to: folder.appending(path: "notes.md"))
        try home.write("edited", to: local.appending(path: "notes.md"))
        #expect(await home.library.skillsCLIHasLocalModifications(global) == true)
        #expect(await home.library.skillsCLIHasLocalModifications(projectEntry) == true)

        // Since skills 1.10.0 the CLI migrates global locks older than version 3, and so does Atlas.
        try home.writeJSON(["version": 2, "skills": ["find-skills": ["source": "a/b", "sourceType": "github"]]],
                           to: ".agents/.skill-lock.json")
        #expect(await home.library.skillsCLIEntries().map(\.name) == ["find-skills"])
    }

    @Test func computedHashNormalisesLineEndingsAndSkipsMetadata() throws {
        let home = try TestHome()
        defer { home.cleanUp() }
        let a = home.home.appending(path: "a"), b = home.home.appending(path: "b")
        try home.write("line\r\nline\r\n", to: a.appending(path: "SKILL.md"))
        try home.write("line\nline\n", to: b.appending(path: "SKILL.md"))
        try home.write("{}", to: b.appending(path: "metadata.json"))
        try home.write("x", to: b.appending(path: "__pycache__/c.pyc"))
        #expect(try SkillsCLILock.computedHash(of: a) == SkillsCLILock.computedHash(of: b))
    }
}

struct ReceiptCompatibilityTests {
    @Test func decodesCatalogsWrittenBeforeProvenanceReceipts() async throws {
        let home = try TestHome()
        defer { home.cleanUp() }
        let folder = try home.makeSkill(at: ".claude/skills/legacy", name: "legacy")
        let identity = try #require(FileIdentity(folder))
        let file = folder.appending(path: "SKILL.md").standardizedFileURL.path
        let created = identity.created.map { $0.timeIntervalSinceReferenceDate }
        var identityJSON: [String: Any] = ["volume": identity.volume, "inode": identity.inode]
        if let created { identityJSON["created"] = created }
        // Exactly the shape older versions wrote: no provenance, updated or restoredFrom keys.
        try home.writeJSON(["locations": [file: [
            "identity": identityJSON, "firstSeen": 800_000_000.0,
            "installation": ["date": 800_000_000.0, "source": "https://skills.sh/octo/skills/legacy", "fingerprint": "sha256:old"],
        ]]], to: "atlas-state/catalog.json")

        let catalog = await home.library.scan()
        #expect(!catalog.issues.contains { $0.kind == .history })
        let location = try #require(catalog.skills.first?.locations.first)
        #expect(location.installedAt == Date(timeIntervalSinceReferenceDate: 800_000_000))
        #expect(location.installedFingerprint == "sha256:old")
        #expect(location.provenance == "github.com/octo/skills")
        let receipt = try #require(await home.library.receipt(for: location))
        #expect(receipt.provenance == nil)
        #expect(receipt.updatedAt == nil)
        // A legacy skills.sh receipt is still an update candidate, with the folder found by name.
        let candidates = await home.library.updateCandidates(in: catalog.skills)
        #expect(candidates.first?.reference.provenanceKey == "github.com/octo/skills")
        #expect(candidates.first?.pathKnown == false)
    }
}
