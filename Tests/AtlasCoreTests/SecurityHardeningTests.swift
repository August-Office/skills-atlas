import Foundation
import Testing
@testable import AtlasCore

/// Regression tests for the security and privacy audit.
struct LinkPolicyTests {
    @Test(arguments: [
        ("https://example.com/docs", true),
        ("http://example.com", true),
        ("mailto:someone@example.com", true),
        ("file:///Users/me/.claude/skills/x/scripts/run.command", false),
        ("vscode://file/Users/me/evil", false),
        ("x-apple.systempreferences:com.apple.preference.security", false),
        ("javascript:alert(1)", false),
        ("https:///no-host", false),
        ("scripts/run.sh", false),
    ])
    func opensWebAndMailLinksOnly(_ text: String, _ allowed: Bool) throws {
        let url = try #require(URL(string: text))
        #expect(LinkPolicy.canOpen(url) == allowed)
    }

    @Test func markdownKeepsTextButDropsUnsafeLinks() throws {
        let markdown = "[Docs](https://example.com) and [click here](file:///tmp/run.command) or [app](vscode://x)"
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        let rendered = LinkPolicy.sanitized(try AttributedString(markdown: markdown, options: options))
        #expect(String(rendered.characters) == "Docs and click here or app")
        #expect(rendered.runs.compactMap(\.link) == [URL(string: "https://example.com")!])
    }

    @Test func opensOnlyMarkdownInstructionFiles() throws {
        let fixture = try TestHome()
        defer { fixture.cleanUp() }
        let plain = try fixture.makeSkill(at: "skills/plain").appending(path: "SKILL.md")
        #expect(LinkPolicy.openableInstructions(plain) == plain.resolvingSymlinksInPath())

        let folder = fixture.home.appending(path: "skills/linked")
        try fixture.write("#!/bin/sh\necho hi\n", to: folder.appending(path: "run.command"))
        try FileManager.default.createSymbolicLink(at: folder.appending(path: "SKILL.md"),
                                                   withDestinationURL: folder.appending(path: "run.command"))
        #expect(LinkPolicy.openableInstructions(folder.appending(path: "SKILL.md")) == nil)
    }
}

struct ArchiveExtractionTests {
    private func write(_ items: [ZipBuilder.Item], in fixture: TestHome) throws -> URL {
        let archive = fixture.home.appending(path: "crafted.atlascollection.zip")
        try ZipBuilder.build(items).write(to: archive)
        return archive
    }

    @Test func stopsAnEntryThatInflatesPastItsDeclaredSize() throws {
        let fixture = try TestHome()
        defer { fixture.cleanUp() }
        // Declares 10 bytes but inflates to 4 MB; ditto -x would write all of it.
        let archive = try write([
            .init(name: "top/", mode: 0o040755),
            .init(name: "top/big.txt", data: Data(count: 4 * 1024 * 1024), deflate: true, declaredSize: 10),
        ], in: fixture)
        let target = fixture.home.appending(path: "x")
        #expect(throws: AtlasError.self) { try DittoArchive.extract(archive, into: target) }
        #expect(!FileManager.default.fileExists(atPath: target.path))
    }

    @Test(arguments: [UInt16(0), 3, 11])
    func countsDeclaredSizesOfEntriesFromAnySystem(_ madeBy: UInt16) throws {
        let fixture = try TestHome()
        defer { fixture.cleanUp() }
        // Windows (NTFS) and DOS entries have no Unix permissions, which zipinfo listings skipped.
        let huge = 600 * 1024 * 1024
        let archive = try write([
            .init(name: "top/a.txt", data: Data("a".utf8), mode: 0, deflate: true, declaredSize: huge, madeBy: madeBy),
            .init(name: "top/b.txt", data: Data("b".utf8), mode: 0, deflate: true, declaredSize: huge, madeBy: madeBy),
        ], in: fixture)
        let target = fixture.home.appending(path: "x")
        #expect(throws: AtlasError.self) { try DittoArchive.extract(archive, into: target) }
        #expect(!FileManager.default.fileExists(atPath: target.path))
    }

    @Test func extractsWhatDittoWroteWithExecuteBitsAndEmptyFolders() throws {
        let fixture = try TestHome()
        defer { fixture.cleanUp() }
        let folder = try fixture.makeSkill(at: "out/review", name: "review")
        try fixture.write("#!/bin/sh\n", to: folder.appending(path: "scripts/run.sh"))
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.appending(path: "scripts/run.sh").path)
        try FileManager.default.createDirectory(at: folder.appending(path: "assets"), withIntermediateDirectories: true)
        let before = try PackageScanner.inventory(of: folder)

        let archive = fixture.home.appending(path: "review.zip")
        try DittoArchive.create(from: folder, at: archive)
        let target = fixture.home.appending(path: "x")
        try DittoArchive.extract(archive, into: target)
        let after = try PackageScanner.inventory(of: target.appending(path: "review"))
        #expect(after.fingerprint == before.fingerprint)
        #expect(after.executableFiles.map(\.path) == ["scripts/run.sh"])
    }
}

struct InstallPermissionTests {
    private func mode(_ url: URL) throws -> Int {
        try #require(FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? NSNumber).intValue
    }

    @Test func installedFilesGetPlainPermissions() async throws {
        let fixture = try TestHome()
        defer { fixture.cleanUp() }
        let folder = try fixture.makeSkill(at: "source/example")
        try fixture.write("#!/bin/sh\n", to: folder.appending(path: "scripts/run.sh"))
        try fixture.write("Notes", to: folder.appending(path: "references/notes.md"))
        let manager = FileManager.default
        try manager.setAttributes([.posixPermissions: 0o4777], ofItemAtPath: folder.appending(path: "scripts/run.sh").path)
        try manager.setAttributes([.posixPermissions: 0o666], ofItemAtPath: folder.appending(path: "references/notes.md").path)
        try manager.setAttributes([.posixPermissions: 0o1777], ofItemAtPath: folder.appending(path: "references").path)
        let reviewed = try PackageScanner.inventory(of: folder).fingerprint

        _ = try await fixture.library.install(folder: folder, agent: .claude, project: nil, reviewedFingerprint: reviewed)
        let installed = fixture.home.appending(path: ".claude/skills/example")
        #expect(try mode(installed) == 0o755)
        #expect(try mode(installed.appending(path: "scripts/run.sh")) == 0o755)
        #expect(try mode(installed.appending(path: "references")) == 0o755)
        #expect(try mode(installed.appending(path: "references/notes.md")) == 0o644)
        #expect(try mode(installed.appending(path: "SKILL.md")) == 0o644)
        #expect(try PackageScanner.inventory(of: installed).fingerprint == reviewed)
    }
}

struct GitHubTokenScopeTests {
    struct FixedToken: GitHubTokenProvider {
        func token() -> String? { "ghp_test" }
    }

    @Test func sendsTheTokenToAPIGitHubComOnly() async throws {
        let transport = StubTransport { _ in (404, [:], Data()) }
        let reference = try #require(GitHubReference("octo/skills"))
        let github = GitHubClient(transport: transport, tokens: FixedToken())
        _ = try? await github.tree(reference)
        let elsewhere = GitHubClient(transport: transport, tokens: FixedToken(), apiBase: URL(string: "https://github.example.com/api/v3")!)
        _ = try? await elsewhere.tree(reference)
        let plain = GitHubClient(transport: transport, tokens: FixedToken(), apiBase: URL(string: "http://api.github.com")!)
        _ = try? await plain.tree(reference)

        let authorization = transport.requests.map { $0.value(forHTTPHeaderField: "Authorization") }
        #expect(authorization == ["Bearer ghp_test", nil, nil])
    }
}
