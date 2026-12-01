import CryptoKit
import Foundation
import Testing
@testable import AtlasCore

private func digest(_ data: Data) -> String { "sha256:" + SHA256.hash(data: data).hex }

/// A website served through `StubTransport`, keyed by absolute URL. Anything else is a 404.
private func site(_ files: [String: Data]) -> StubTransport {
    StubTransport { request in
        if let body = files[request.url!.absoluteString] { return (200, [:], body) }
        return (404, [:], Data())
    }
}

private func json(_ object: Any) -> Data { try! JSONSerialization.data(withJSONObject: object) }

private let schema = "https://schemas.agentskills.io/discovery/0.2.0/schema.json"
private let index = "https://example.com/.well-known/agent-skills/index.json"

struct WellKnownAddressTests {
    @Test func downloadsAndRedirectsRejectEmbeddedCredentials() throws {
        let index = try #require(URL(string: "https://example.com/index.json"))
        let embedded = try #require(URL(string: "https://user@example.com/skill.md"))
        for policy in [RedirectPolicy.anyHTTPS, .hosts(["example.com"]), .sameOrigin] {
            #expect(!policy.permits(from: index, to: embedded))
        }
        #expect(throws: AtlasError.self) { try WellKnownSource.resolve(embedded.absoluteString, against: index) }
        #expect(URLSessionTransport(redirects: .anyHTTPS).session.configuration.urlCredentialStorage == nil)
    }

    @Test func recognisesSitesAndIndexLinks() throws {
        for text in ["example.com", "https://example.com", "https://example.com/", " docs.example.com ",
                     "https://example.com/.well-known/agent-skills/index.json", "https://example.com/.well-known/agent-skills/"] {
            #expect(WellKnownSource.matches(text), "\(text)")
        }
        for text in ["https://gitlab.com/owner/repo", "git@github.com:owner/repo.git", "http://example.com",
                     "localhost", "ssh://git@example.com/repo.git", "https://user:pass@example.com", "npx skills add a/b"] {
            #expect(!WellKnownSource.matches(text), "\(text)")
        }
        #expect(try WellKnownSource(address: "Example.com:8443/docs").site.absoluteString == "https://example.com:8443")
        #expect(throws: AtlasError.self) { try WellKnownSource(address: "http://example.com") }
    }

    @Test func routesPastedLinksAndCommandsTheSameWay() throws {
        #expect(try SourceAddress("example.com") == .website("example.com"))
        #expect(try SourceAddress("https://gitlab.com/owner/repo") == .git("https://gitlab.com/owner/repo"))
        #expect(try SourceAddress("octo/skills") == .github(#require(GitHubReference("octo/skills"))))
        #expect(throws: AtlasError.self) { try SourceAddress("https://github.com/") }
        #expect(try SkillsCLICommand("npx skills add https://example.com").source == .website("https://example.com"))
        #expect(try SkillsCLICommand("npx skills add https://gitlab.com/o/r").source == .git("https://gitlab.com/o/r"))
        #expect(try SkillsCLICommand("npx skills add example.com").source == .website("example.com"))
        #expect(try SkillsCLICommand("npx skills add owner/repo").source == .github(#require(GitHubReference("owner/repo"))))
        // /.well-known/ itself names no index, so the usual paths are tried.
        #expect(try WellKnownSource(address: "https://example.com/.well-known/").explicitIndex == nil)
        #expect(WellKnownSource.matches("https://example.com/.well-known"))
        // Two ports are two sites.
        #expect(try WellKnownSource(address: "example.com:8443").displayName == "example.com:8443")
        #expect(Provenance.key(origin: "https://example.com:8443/.well-known/agent-skills/index.json#a", scope: .personal) == "example.com:8443")
    }
}

struct WellKnownSourceTests {
    let skillFile = Data(skillText("code-review", description: "Reviews code").utf8)
    let archive = TarBuilder.tarGz([
        .init(name: "./", type: UInt8(ascii: "5")),
        .init(name: "./SKILL.md", data: Data(skillText("wrangler").utf8)),
        .init(name: "./scripts/run.sh", data: Data("echo hi\n".utf8), mode: 0o755),
        .init(name: "./._SKILL.md", data: Data("apple double".utf8)),
    ])
    let zip = ZipBuilder.build([.init(name: "SKILL.md", data: Data(skillText("zipped").utf8))])

    func standardSite(digestOverride: String? = nil) -> StubTransport {
        site([
            index: json(["$schema": schema, "skills": [
                ["name": "code-review", "type": "skill-md", "description": "Reviews code",
                 "url": "/.well-known/agent-skills/code-review/SKILL.md", "digest": digestOverride ?? digest(skillFile), "extra": true],
                ["name": "wrangler", "type": "archive", "description": "Deploys",
                 "url": "https://cdn.example.net/wrangler.tar.gz", "digest": digest(archive)],
                ["name": "zipped", "type": "archive", "description": "A ZIP", "url": "zipped.zip", "digest": digest(zip)],
                ["name": "Bad_Name", "type": "skill-md", "url": "x", "digest": digest(skillFile)],
                ["name": "bundle", "type": "bundle", "url": "x", "digest": digest(skillFile)],
                ["name": "no-digest", "type": "skill-md", "url": "x"],
                ["name": "plain-http", "type": "skill-md", "url": "http://example.com/x", "digest": digest(skillFile)],
                ["name": "code-review", "type": "skill-md", "url": "again", "digest": digest(skillFile)],
                ["name": 42],
            ]]),
            "https://example.com/.well-known/agent-skills/code-review/SKILL.md": skillFile,
            "https://cdn.example.net/wrangler.tar.gz": archive,
            "https://example.com/.well-known/agent-skills/zipped.zip": zip,
        ])
    }

    @Test func listsValidEntriesAndExplainsSkippedOnes() async throws {
        let transport = standardSite()
        let listing = try await WellKnownSource(address: "example.com", transport: transport).list()
        #expect(listing.skills.map(\.name) == ["code-review", "wrangler", "zipped"])
        #expect(listing.skills[0].description == "Reviews code")
        #expect(listing.skills[0].provenanceKey == "example.com")
        #expect(listing.warnings.count == 1)
        #expect(listing.warnings[0].hasPrefix("Skipped 6 entries"))
        #expect(transport.requests.count == 1)
        guard case .wellKnown(let artifact) = listing.skills[2].origin else { Issue.record("wrong origin"); return }
        #expect(artifact.url.absoluteString == "https://example.com/.well-known/agent-skills/zipped.zip")
    }

    @Test func stagesAVerifiedSkillFile() async throws {
        let source = try WellKnownSource(address: "https://example.com", transport: standardSite())
        let skill = try await source.list().skills[0]
        let staged = try await source.stage(skill)
        #expect(staged.manifest.name == "code-review")
        #expect(staged.provenance.kind == .wellKnown)
        #expect(staged.provenance.contentHash == digest(skillFile))
        #expect(staged.origin == index + "#code-review")
        #expect(skill.provenanceKey == Provenance.key(origin: staged.origin, scope: .personal))
        #expect(Provenance.key(origin: staged.origin, scope: .personal) == "example.com")
    }

    @Test func refusesContentThatDoesNotMatchItsDigest() async throws {
        let source = try WellKnownSource(address: "example.com", transport: standardSite(digestOverride: "sha256:" + String(repeating: "0", count: 64)))
        let skill = try await source.list().skills[0]
        await #expect(throws: AtlasError.self) { try await source.stage(skill) }
    }

    @Test func stagesTarAndZipArchives() async throws {
        let source = try WellKnownSource(address: "example.com", transport: standardSite())
        let skills = try await source.list().skills
        let tar = try await source.stage(skills[1])
        #expect(tar.manifest.name == "wrangler")
        let paths = tar.inventory.entries.map(\.path)
        #expect(paths.contains("scripts/run.sh"))
        #expect(!paths.contains("._SKILL.md"))
        #expect(tar.inventory.entries.first { $0.path == "scripts/run.sh" }?.isExecutable == true)
        let zipped = try await source.stage(skills[2])
        #expect(zipped.manifest.name == "zipped")
    }

    @Test func fallsBackToTheOlderLayoutWithAWarning() async throws {
        let transport = site([
            "https://example.com/.well-known/skills/index.json": json(["skills": [
                ["name": "legacy", "description": "Old layout", "files": ["SKILL.md", "references/notes.md"]],
                ["name": "escape", "files": ["SKILL.md", "../secret"]],
            ]]),
            "https://example.com/.well-known/skills/legacy/SKILL.md": Data(skillText("legacy").utf8),
            "https://example.com/.well-known/skills/legacy/references/notes.md": Data("notes".utf8),
        ])
        let source = try WellKnownSource(address: "example.com", transport: transport)
        let listing = try await source.list()
        #expect(listing.skills.map(\.name) == ["legacy"])
        #expect(listing.warnings.contains { $0.contains("no checksums") })
        let staged = try await source.stage(listing.skills[0])
        #expect(staged.inventory.entries.map(\.path).contains("references/notes.md"))
        #expect(staged.provenance.contentHash == nil)
    }

    @Test func readsAnUnversionedIndexByTheShapeOfItsEntries() async throws {
        let transport = site([
            index: json(["skills": [["name": "code-review", "type": "skill-md", "url": "code-review/SKILL.md", "digest": digest(skillFile)]]]),
            "https://example.com/.well-known/agent-skills/code-review/SKILL.md": skillFile,
        ])
        let listing = try await WellKnownSource(address: "example.com", transport: transport).list()
        #expect(listing.skills.map(\.name) == ["code-review"])
        #expect(listing.warnings.isEmpty)
    }

    @Test func reportsMissingAndUnknownIndexes() async throws {
        await #expect(throws: AtlasError.self) { try await WellKnownSource(address: "example.com", transport: site([:])).list() }
        let future = site([index: json(["$schema": "https://schemas.agentskills.io/discovery/9.0.0/schema.json", "skills": []])])
        await #expect(throws: AtlasError.self) { try await WellKnownSource(address: "example.com", transport: future).list() }
        // A pasted index link is used as given, with no fallback.
        let pasted = site([index: json(["$schema": schema, "skills": []])])
        let source = try WellKnownSource(address: index, transport: pasted)
        #expect(try await source.list().skills.isEmpty)
        #expect(pasted.requests.map { $0.url!.absoluteString } == [index])
    }
}

struct TarArchiveTests {
    @Test func readsAnArchiveMadeByTheSystemTar() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "tar-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = root.appending(path: "skill")
        try FileManager.default.createDirectory(at: folder.appending(path: "scripts"), withIntermediateDirectories: true)
        try Data(skillText("system").utf8).write(to: folder.appending(path: "SKILL.md"))
        try Data("echo\n".utf8).write(to: folder.appending(path: "scripts/run.sh"))
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.appending(path: "scripts/run.sh").path)
        let output = root.appending(path: "skill.tar.gz")
        let result = try await ProcessRunner.run(URL(fileURLWithPath: "/usr/bin/tar"), arguments: ["-czf", output.path, "-C", folder.path, "."],
                                                 environment: ["PATH": "/usr/bin:/bin"])
        #expect(result.status == 0, "\(result.errorOutput)")
        let archive = try TarArchive(gzip: Data(contentsOf: output))
        #expect(archive.entries.map(\.path) == ["SKILL.md", "scripts", "scripts/run.sh"])
        #expect(archive.entries.last?.isExecutable == true)
        #expect(try archive.contents(of: archive.entries[0]) == Data(skillText("system").utf8))
    }

    @Test func readsPaxAndLongNames() throws {
        let long = String(repeating: "a", count: 120)
        let pax = "path=\(long)/SKILL.md\n"
        // The length prefix counts its own digits too: "<length> <record>".
        var length = pax.utf8.count + 2
        while String(length).count + 1 + pax.utf8.count != length { length += 1 }
        let record = "\(length) \(pax)"
        let archive = try TarArchive(tar: TarBuilder.tar([
            .init(name: "PaxHeader", data: Data(record.utf8), type: UInt8(ascii: "x")),
            .init(name: "ignored", data: Data("x".utf8)),
            .init(name: "././@LongLink", data: Data("\(long)/notes.md\0".utf8), type: UInt8(ascii: "L")),
            .init(name: "truncated", data: Data("y".utf8)),
        ]))
        #expect(archive.entries.map(\.path) == ["\(long)/SKILL.md", "\(long)/notes.md"])
        // A pax size belongs to the next real entry, not to a long-name record in between.
        let sized = "size=1\n"
        let sizedRecord = "\(sized.utf8.count + 3) \(sized)"
        let mixed = try TarArchive(tar: TarBuilder.tar([
            .init(name: "PaxHeader", data: Data(sizedRecord.utf8), type: UInt8(ascii: "x")),
            .init(name: "././@LongLink", data: Data("\(long)/README.md\0".utf8), type: UInt8(ascii: "L")),
            .init(name: "short", data: Data("z".utf8)),
        ]))
        #expect(mixed.entries.map(\.path) == ["\(long)/README.md"])
    }

    @Test func rejectsUnsafeEntries() throws {
        let unsafe: [[TarBuilder.Item]] = [
            [.init(name: "link", type: UInt8(ascii: "2"), link: "/etc/passwd")],
            [.init(name: "hard", type: UInt8(ascii: "1"), link: "SKILL.md")],
            [.init(name: "fifo", type: UInt8(ascii: "6"))],
            [.init(name: "../escape")],
            [.init(name: "/absolute")],
            [.init(name: "SKILL.md"), .init(name: "skill.md")],
            [.init(name: "a"), .init(name: "a/b")],
        ]
        for items in unsafe {
            #expect(throws: AtlasError.self) { try TarArchive(gzip: TarBuilder.tarGz(items)) }
        }
        // Hostile pax records are refused, never trapped on: a size near Int.max, and lengths too
        // small to hold their own prefix or past the end of the record block.
        for record in ["30 size=9223372036854775807\n", "1 path=a\n", "99999999999 path=a\n"] {
            let items: [TarBuilder.Item] = [.init(name: "PaxHeader", data: Data(record.utf8), type: UInt8(ascii: "x")), .init(name: "SKILL.md")]
            #expect(throws: AtlasError.self) { try TarArchive(tar: TarBuilder.tar(items)) }
        }
        var corrupt = TarBuilder.tar([.init(name: "SKILL.md", data: Data("x".utf8))])
        corrupt[0] = UInt8(ascii: "Z")
        #expect(throws: AtlasError.self) { try TarArchive(tar: corrupt) }
    }

    @Test func stopsAGzipBombAndChecksTheTrailer() throws {
        let big = TarBuilder.tarGz([.init(name: "SKILL.md", data: Data(count: 200_000))])
        let small = ArchiveLimits(archiveBytes: 1_000_000, entries: 10, expandedBytes: 50_000)
        #expect(throws: AtlasError.self) { try TarArchive(gzip: big, limits: small) }
        var damaged = TarBuilder.tarGz([.init(name: "SKILL.md", data: Data("x".utf8))])
        damaged[damaged.count - 5] ^= 0xFF
        #expect(throws: AtlasError.self) { try TarArchive(gzip: damaged) }
    }
}

struct WellKnownLiveTests {
    /// Lists and stages a real published index. Opt in with `ATLAS_NETWORK=1`.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["ATLAS_NETWORK"] == "1"))
    func readsALiveIndex() async throws {
        let source = try WellKnownSource(address: "docs.langchain.com")
        let listing = try await source.list()
        #expect(!listing.skills.isEmpty)
        let staged = try await source.stage(listing.skills[0])
        #expect(staged.provenance.kind == .wellKnown)
        print("well-known live: \(listing.skills.count) skills, staged \(staged.manifest.name), \(staged.inventory.files.count) files")
    }
}
