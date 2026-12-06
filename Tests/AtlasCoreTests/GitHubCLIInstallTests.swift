import Foundation
import Testing
@testable import AtlasCore

/// SKILL.md as `gh skill install` writes it: gh's YAML library re-serialises the frontmatter with keys
/// sorted and the metadata map indented by four spaces.
private func ghSkillText(
    _ name: String, body: String = "# Instructions", repo: String = "https://github.com/octo/skills",
    tree: String, path: String = "skills/pdf", ref: String = "refs/heads/main", repoID: String? = "123", pinned: String? = nil
) -> String {
    var metadata = ["github-path: \(path)", "github-ref: \(ref)", "github-repo: \(repo)"]
    if let repoID { metadata.append("github-repo-id: \"\(repoID)\"") }
    metadata.append("github-tree-sha: \(tree)")
    if let pinned { metadata.insert("github-pinned: \(pinned)", at: 0) }
    return "---\ndescription: Test instructions\nmetadata:\n" + metadata.map { "    \($0)\n" }.joined()
        + "name: \(name)\n---\n\(body)\n"
}

private let someTree = String(repeating: "ab", count: 20)

struct GitHubCLIRecordTests {
    @Test func readsTheKeysGhWrites() throws {
        let manifest = try SkillManifest.read(Data(ghSkillText("pdf", tree: someTree, pinned: "v1.0").utf8), fallback: "pdf")
        let record = try #require(GitHubCLIRecord(metadata: manifest.metadata))
        #expect(record.host == "github.com" && record.owner == "octo" && record.repo == "skills")
        #expect(record.repoID == "123" && record.ref == "refs/heads/main" && record.tree == someTree)
        #expect(record.path == "skills/pdf" && record.pinned == "v1.0")
        #expect(record.github == GitHubReference(owner: "octo", repo: "skills", path: "skills/pdf"))
        #expect(record.provenanceKey == "github.com/octo/skills")
    }

    @Test func keepsOtherHostsDistinctAndUncheckable() throws {
        let record = try #require(GitHubCLIRecord(metadata: ["github-repo": "https://Acme.ghe.com/Octo/Skills", "github-tree-sha": someTree]))
        #expect(record.provenanceKey == "acme.ghe.com/octo/skills")
        #expect(record.github == nil)
        let short = try #require(GitHubCLIRecord(metadata: ["github-repo": "octo/skills.git", "github-tree-sha": someTree]))
        #expect(short.provenanceKey == "github.com/octo/skills")
    }

    @Test func readsALocalInstall() throws {
        let record = try #require(GitHubCLIRecord(metadata: ["local-path": "/Users/me/src/pdf"]))
        #expect(record.localPath == "/Users/me/src/pdf" && record.provenanceKey == nil && record.github == nil)
    }

    @Test(arguments: [
        ["github-repo": "https://github.com/octo/skills"],
        ["github-repo": "https://github.com/octo/skills", "github-tree-sha": "not-a-sha"],
        ["github-repo": "not a repository", "github-tree-sha": someTree],
        ["github-repo": "https://github.com/octo", "github-tree-sha": someTree],
        ["github-repo": "ftp://github.com/octo/skills", "github-tree-sha": someTree],
        ["github-tree-sha": someTree],
        ["local-path": "relative/path"],
    ])
    func ignoresIncompleteOrMalformedMetadata(_ metadata: [String: String]) {
        #expect(GitHubCLIRecord(metadata: metadata) == nil)
    }

    @Test func dropsUnsafeValuesButKeepsTheRecord() throws {
        let record = try #require(GitHubCLIRecord(metadata: [
            "github-repo": "https://github.com/octo/skills", "github-tree-sha": someTree,
            "github-path": "../escape", "github-repo-id": "abc",
        ]))
        #expect(record.path == nil && record.repoID == nil)
    }
}

struct GitHubCLIFrontmatterTests {
    let values: [(key: String, value: String)] = [
        ("github-repo", "https://github.com/octo/skills"), ("github-repo-id", "123"), ("github-ref", "refs/heads/main"),
        ("github-tree-sha", someTree), ("github-path", "skills/pdf"),
    ]

    @Test func rewritesOnlyTheMetadataLinesItChanges() throws {
        let text = """
        ---
        # Kept: a comment before everything
        name: 'pdf'   # trailing comment
        description: "Reads PDFs: carefully"
        metadata:
          # who to ask
          owner: { team: docs, chat: "#pdf" }
          github-tree-sha: 0000000000000000000000000000000000000000
          nested:
            deep: [1, 2]
            text: |
              line one
              # not a comment
          github-pinned: v0.9
          "github-ref": old
        allowed-tools: [Read]
        ---
        Body stays.

        """
        let rewritten = try #require(GitHubCLIFrontmatter.rewriting(text, set: values, removing: ["github-pinned", "github-owner"]))
        #expect(rewritten == """
        ---
        # Kept: a comment before everything
        name: 'pdf'   # trailing comment
        description: "Reads PDFs: carefully"
        metadata:
          # who to ask
          owner: { team: docs, chat: "#pdf" }
          github-tree-sha: "\(someTree)"
          nested:
            deep: [1, 2]
            text: |
              line one
              # not a comment
          github-ref: "refs/heads/main"
          github-repo: "https://github.com/octo/skills"
          github-repo-id: "123"
          github-path: "skills/pdf"
        allowed-tools: [Read]
        ---
        Body stays.

        """)
        // The result is still valid YAML that Atlas and gh read the same way.
        let manifest = try SkillManifest.read(Data(rewritten.utf8), fallback: "x")
        #expect(manifest.name == "pdf" && manifest.description == "Reads PDFs: carefully")
        #expect(GitHubCLIRecord(metadata: manifest.metadata)?.tree == someTree)
        #expect(manifest.metadata["github-pinned"] == nil && manifest.metadata["owner"] == nil)
    }

    @Test func addsAMetadataMapWhenThereIsNoneAndStrippingUndoesIt() throws {
        let text = "---\r\nname: pdf\r\ndescription: Reads PDFs\r\n---\r\n# PDF\r\n"
        let rewritten = try #require(GitHubCLIFrontmatter.rewriting(text, set: values))
        #expect(rewritten.hasPrefix("---\r\nname: pdf\r\ndescription: Reads PDFs\r\nmetadata:\r\n  github-repo: "))
        #expect(rewritten.hasSuffix("  github-path: \"skills/pdf\"\r\n---\r\n# PDF\r\n"))
        #expect(GitHubCLIFrontmatter.stripped(rewritten) == text)

        let withMap = "---\nname: pdf\nmetadata:\n    author: me\ndescription: x\n---\nBody\n"
        let added = try #require(GitHubCLIFrontmatter.rewriting(withMap, set: values))
        #expect(added.contains("    author: me\n    github-repo: \"https://github.com/octo/skills\"\n"))
        #expect(GitHubCLIFrontmatter.stripped(added) == withMap)
    }

    @Test(arguments: [
        "---\nname: pdf\nmetadata: {author: me}\n---\n",
        "---\nname: pdf\nmetadata: &m\n  a: b\n---\n",
        "---\nmetadata:\n  a: b\nmetadata:\n  c: d\n---\n",
        "---\nmetadata:\n\ta: b\n---\n",
        "---\nmetadata:\n  - a\n  - b\n---\n",
        "---\nmetadata:\n    a: b\n  c: d\n---\n",
        "---\nmetadata:\n  github-ref: a\n  github-ref: b\n---\n",
    ])
    func refusesMetadataItCantEditLineByLine(_ text: String) {
        #expect(GitHubCLIFrontmatter.rewriting(text, set: values) == nil)
        #expect(GitHubCLIFrontmatter.stripped(text) == nil)
    }

    /// Layouts where a line edit would change what the frontmatter means, or where it starts.
    @Test(arguments: [
        // A root map indented by two spaces: a new `metadata:` at column 0 breaks the YAML.
        "---\n  name: pdf\n  description: d\n---\nBody\n",
        // A sequence at the key's own indent: keys added under `metadata:` would land beside it.
        "---\nname: pdf\nmetadata:\n- a\n---\nBody\n",
        // Lone carriage returns end lines for agents, so this file has a frontmatter already.
        "---\rname: pdf\rdescription: d\r---\rBody\r",
        // An opening `---` that never closes.
        "---\nname: pdf\ndescription: d\nBody\n",
        "---\nname: pdf\nmetadata: {}\n---\n",
    ])
    func refusesLayoutsLineEditsWouldBreak(_ text: String) {
        #expect(GitHubCLIFrontmatter.rewriting(text, set: values) == nil)
    }

    @Test func keepsAByteOrderMarkFirst() throws {
        let withFrontmatter = "\u{FEFF}---\nname: pdf\ndescription: d\n---\nBody\n"
        let edited = try #require(GitHubCLIFrontmatter.rewriting(withFrontmatter, set: values))
        #expect(edited.hasPrefix("\u{FEFF}---\nname: pdf\ndescription: d\nmetadata:\n  github-repo: "))
        #expect(GitHubCLIFrontmatter.stripped(edited) == withFrontmatter)

        let bare = "\u{FEFF}# Body\n"
        let added = try #require(GitHubCLIFrontmatter.rewriting(bare, set: values))
        #expect(added.hasPrefix("\u{FEFF}---\nmetadata:\n  github-repo: "))
        #expect(added.hasSuffix("---\n# Body\n"))
        #expect(added.unicodeScalars.filter { $0 == "\u{FEFF}" }.count == 1)

        // Reading the file keeps the mark too, so writing it back changes only the metadata lines.
        let data = Data([0xEF, 0xBB, 0xBF]) + Data("---\nname: pdf\n---\n".utf8)
        #expect(GitHubCLIFrontmatter.text(data) == "\u{FEFF}---\nname: pdf\n---\n")
    }

    @Test func editsLayoutsItCanReadBack() throws {
        // Quoted `metadata` key with a comment, a `metadata:` line in the body, a comment-only frontmatter.
        let quoted = "---\nname: pdf\n\"metadata\": # gh\n  author: me\n---\nmetadata:\n  not: frontmatter\n"
        let edited = try #require(GitHubCLIFrontmatter.rewriting(quoted, set: values))
        #expect(edited.hasPrefix("---\nname: pdf\n\"metadata\": # gh\n  author: me\n  github-repo: "))
        #expect(edited.hasSuffix("---\nmetadata:\n  not: frontmatter\n"))
        let manifest = try SkillManifest.read(Data(edited.utf8), fallback: "x")
        #expect(manifest.metadata["author"] == "me" && GitHubCLIRecord(metadata: manifest.metadata)?.tree == someTree)

        let commentOnly = try #require(GitHubCLIFrontmatter.rewriting("---\n# nothing yet\n---\nBody\n", set: values))
        #expect(commentOnly.hasPrefix("---\n# nothing yet\nmetadata:\n"))
    }

    @Test func refusesValuesThatDontFitOnOneLine() {
        #expect(GitHubCLIFrontmatter.rewriting("---\nname: a\n---\n", set: [("github-ref", "a\nb")]) == nil)
    }

    @Test func comparesAnInstalledCopyWithItsUpstreamFile() {
        let upstream = "---\nname: pdf\n# a comment gh drops\ndescription: 'Reads PDFs'\nversion: 1.10\ncreated: 2024-01-01\n---\n\n# PDF\nUse it.\n"
        let installed = "---\ncreated: \"2024-01-01\"\ndescription: Reads PDFs\nmetadata:\n    github-repo: https://github.com/octo/skills\n    github-tree-sha: \(someTree)\nname: pdf\nversion: 1.1\n---\n# PDF\nUse it.\n"
        #expect(GitHubCLIFrontmatter.compareInstalled(local: installed, upstream: upstream) == .unmodified)
        let editedBody = installed.replacingOccurrences(of: "Use it.", with: "Use it with care.")
        #expect(GitHubCLIFrontmatter.compareInstalled(local: editedBody, upstream: upstream) == .modified)
        let editedValue = installed.replacingOccurrences(of: "description: Reads PDFs", with: "description: Reads every PDF")
        #expect(GitHubCLIFrontmatter.compareInstalled(local: editedValue, upstream: upstream) == .unknown)
    }
}

/// Scan attribution, identity and update checks for copies GitHub CLI installed.
struct GitHubCLIInstallTests {
    let github = FakeGitHub([
        "skills/pdf/SKILL.md": skillText("pdf", body: "Version one"),
        "skills/pdf/notes.md": "Notes\n",
    ])
    let home: TestHome

    init() throws { home = try TestHome() }

    private func attributions() async throws -> [String: SkillInstallAttribution?] {
        let found = await home.library.scan().skills.flatMap(\.locations)
        let details = await home.library.installationDetails(for: found)
        var result: [String: SkillInstallAttribution?] = [:]
        for location in found {
            #expect(location.attribution == details[location.id]?.attribution, "\(location.folder.path)")
            result[location.folder.lastPathComponent] = location.attribution
        }
        return result
    }

    @Test func attributionPrefersAtlasThenTheSkillsCLIThenGitHubCLI() async throws {
        defer { home.cleanUp() }
        // Atlas installed a folder that happens to carry gh metadata: the receipt wins.
        let source = home.home.appending(path: "source/atlas-skill")
        try home.write(ghSkillText("atlas-skill", tree: someTree), to: source.appending(path: "SKILL.md"))
        _ = try await home.library.install(folder: source, agent: .claude, project: nil)
        // A Skills CLI lock entry for another version: the lock wins.
        try home.write(ghSkillText("cli-skill", tree: someTree), to: home.home.appending(path: ".agents/skills/cli-skill/SKILL.md"))
        // gh's own entry in the shared lock matches its SKILL.md record.
        try home.write(ghSkillText("gh-lock", tree: someTree, path: "skills/gh-lock"),
                       to: home.home.appending(path: ".agents/skills/gh-lock/SKILL.md"))
        try home.writeSkillLock([
            "cli-skill": ["source": "octo/skills", "sourceType": "github", "skillPath": "skills/pdf/SKILL.md",
                          "skillFolderHash": String(repeating: "cd", count: 20)],
            "gh-lock": ["source": "octo/skills", "sourceType": "github", "skillPath": "skills/gh-lock/SKILL.md",
                        "skillFolderHash": someTree],
        ])
        try home.write(ghSkillText("gh-skill", tree: someTree), to: home.home.appending(path: ".claude/skills/gh-skill/SKILL.md"))
        try home.write("---\nname: gh-local\ndescription: d\nmetadata:\n    local-path: /Users/me/src/gh-local\n---\nBody\n",
                       to: home.home.appending(path: ".copilot/skills/gh-local/SKILL.md"))
        try home.makeSkill(at: ".cursor/skills/plain", name: "plain")
        // Malformed metadata is ignored, not guessed at.
        try home.write("---\nname: broken\ndescription: d\nmetadata: github-repo https://github.com/octo/skills\n---\n",
                       to: home.home.appending(path: ".claude/skills/broken/SKILL.md"))
        try home.write("---\nname: bad-sha\ndescription: d\nmetadata:\n  github-repo: https://github.com/octo/skills\n  github-tree-sha: main\n---\n",
                       to: home.home.appending(path: ".claude/skills/bad-sha/SKILL.md"))

        let result = try await attributions()
        #expect(result["atlas-skill"] == .some(.atlas))
        #expect(result["cli-skill"] == .some(.skillsCLI))
        #expect(result["gh-lock"] == .some(.githubCLI))
        #expect(result["gh-skill"] == .some(.githubCLI))
        #expect(result["gh-local"] == .some(.githubCLI))
        #expect(result["plain"] == .some(nil))
        #expect(result["broken"] == .some(nil))
        #expect(result["bad-sha"] == .some(nil))

        let skill = try #require(await home.library.scan().skills.first { $0.manifest.name == "gh-skill" })
        #expect(skill.installers.map(\.name) == ["GitHub CLI"])
        #expect([SkillInstaller.atlas, .githubCLI, .skillsCLI].sorted() == [.skillsCLI, .githubCLI, .atlas])
    }

    @Test func groupsWithACopyFromTheSameRepositoryAndKeepsOtherHostsApart() async throws {
        defer { home.cleanUp() }
        let (client, _) = github.client()
        let staged = try await GitHubSource.stage(GitHubReference("https://github.com/octo/skills/tree/main/skills/pdf")!, client: client)
        _ = try await home.library.install(staged, agent: .codex, project: nil)
        try home.write(ghSkillText("pdf", body: "An edited copy", tree: someTree), to: home.home.appending(path: ".claude/skills/pdf/SKILL.md"))
        let ghes = ghSkillText("pdf", body: "Another company's", repo: "https://acme.ghe.com/octo/skills", tree: someTree)
        try home.write(ghes, to: home.home.appending(path: ".copilot/skills/pdf/SKILL.md"))

        let skills = await home.library.scan().skills.filter { $0.manifest.name == "pdf" }
        #expect(skills.count == 2)
        let github = try #require(skills.first { $0.qualifier == "github.com/octo/skills" })
        #expect(github.locations.count == 2)
        #expect(github.locations.compactMap(\.attribution).map(\.installer).sorted() == [.githubCLI, .atlas])
        let other = try #require(skills.first { $0.qualifier == "acme.ghe.com/octo/skills" })
        #expect(other.locations.map(\.attribution) == [.githubCLI])
        // Atlas can't reach that host, so only github.com copies are update candidates.
        let candidates = await home.library.updateCandidates(in: skills)
        #expect(candidates.count == 2)
        #expect(candidates.allSatisfy { $0.location.folder.path.contains(".copilot") == false })
    }

    // MARK: - Updates

    /// The files gh installed, kept to answer the installed-tree and blob requests.
    struct Installed {
        let tree: String
        let files: [String: Data]
    }

    final class Repository: @unchecked Sendable {
        let lock = NSLock()
        var id = 123
        var release: String?
        var installed: Installed?
        /// Answers the installed-tree request with GitHub's rate-limit reply.
        var limitInstalledTree = false
    }

    /// FakeGitHub plus the repository, release, installed-tree and blob endpoints gh copies need.
    func client(_ repository: Repository) -> (GitHubClient, StubTransport) {
        let transport = StubTransport { [github] request in
            let path = request.url!.path
            let (id, release, installed, limited) = repository.lock.withLock {
                (repository.id, repository.release, repository.installed, repository.limitInstalledTree)
            }
            if path == "/repos/octo/skills" {
                return (200, [:], Data(#"{"id": \#(id), "default_branch": "main"}"#.utf8))
            }
            if path == "/repos/octo/skills/releases/latest" {
                return release.map { (200, [:], Data(#"{"tag_name": "\#($0)"}"#.utf8)) } ?? (404, [:], Data())
            }
            if let installed, path == "/repos/octo/skills/git/trees/\(installed.tree)" {
                if limited {
                    let reset = "\(Int(Date().timeIntervalSince1970) + 1800)"
                    return (403, ["x-ratelimit-limit": "60", "x-ratelimit-remaining": "0", "x-ratelimit-reset": reset],
                            Data(#"{"message":"API rate limit exceeded"}"#.utf8))
                }
                let entries = installed.files.map { ["path": $0.key, "mode": "100644", "type": "blob", "sha": GitHash.blob($0.value)] }
                return (200, [:], try! JSONSerialization.data(withJSONObject: ["sha": installed.tree, "truncated": false, "tree": entries]))
            }
            if let installed, path.hasPrefix("/repos/octo/skills/git/blobs/") {
                let sha = String(path.split(separator: "/").last!)
                guard let data = installed.files.values.first(where: { GitHash.blob($0) == sha }) else { return (404, [:], Data()) }
                return (200, [:], try! JSONSerialization.data(withJSONObject: ["content": data.base64EncodedString(), "encoding": "base64"]))
            }
            return github.reply(request)
        }
        return (GitHubClient(transport: transport, freshness: 0), transport)
    }

    /// Installs `pdf` the way gh does: upstream files, with SKILL.md's frontmatter rewritten.
    @discardableResult
    func installWithGh(_ repository: Repository, pinned: String? = nil, folder: String = ".claude/skills/pdf",
                       ref: String = "refs/heads/main") async throws -> URL {
        let (client, _) = github.client()
        let staged = try await GitHubSource.stage(GitHubReference("https://github.com/octo/skills/tree/main/skills/pdf")!, client: client)
        let tree = try #require(try GitHash.tree(of: staged.folder))
        let destination = home.home.appending(path: folder)
        try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: staged.folder, to: destination)
        try home.write(ghSkillText("pdf", body: "Version one", tree: tree, ref: ref, pinned: pinned), to: destination.appending(path: "SKILL.md"))
        let files = try ["SKILL.md", "notes.md"].reduce(into: [String: Data]()) { $0[$1] = try Data(contentsOf: staged.folder.appending(path: $1)) }
        repository.lock.withLock { repository.installed = Installed(tree: tree, files: files) }
        return destination
    }

    func check(_ client: GitHubClient) async throws -> UpdateStatus {
        let skills = await home.library.scan().skills
        let candidates = await home.library.updateCandidates(in: skills)
        #expect(candidates.count == 1)
        return try #require(await UpdateChecker(client: client).check(candidates).first)
    }

    @Test func upToDateUntilTheFolderChangesUpstream() async throws {
        defer { home.cleanUp() }
        let repository = Repository()
        try await installWithGh(repository)
        let (client, transport) = client(repository)

        let current = try await check(client)
        #expect(current.state == .upToDate)
        #expect(current.candidate.gitHubCLI?.repoID == "123")
        #expect(current.resolvedRef == "refs/heads/main")
        #expect(transport.apiRequests.contains { $0.url!.path == "/repos/octo/skills/git/trees/main" })

        github.set("skills/pdf/SKILL.md", skillText("pdf", body: "Version two"))
        let newer = try await check(client)
        #expect(newer.state == .updateAvailable)
        // Settled against the installed tree: the body and values match what gh installed.
        #expect(newer.localModifications == .unmodified)
    }

    @Test func followsTheLatestReleaseLikeGh() async throws {
        defer { home.cleanUp() }
        let repository = Repository()
        repository.release = "v2.0"
        try await installWithGh(repository)
        let (client, transport) = client(repository)
        let status = try await check(client)
        #expect(status.resolvedRef == "refs/tags/v2.0")
        #expect(transport.apiRequests.contains { $0.url!.path == "/repos/octo/skills/git/trees/v2.0" })
    }

    @Test func pinnedCopiesAreReportedAndNotChecked() async throws {
        defer { home.cleanUp() }
        let repository = Repository()
        try await installWithGh(repository, pinned: "v1.0")
        github.set("skills/pdf/SKILL.md", skillText("pdf", body: "Version two"))
        let (client, transport) = client(repository)
        let status = try await check(client)
        #expect(status.state == .pinned("v1.0"))
        #expect(transport.requests.isEmpty)
        await #expect(throws: (any Error).self) { try await UpdateChecker(client: client).plan(status) }
    }

    @Test func refusesARepositoryNameThatNowBelongsToAnotherRepository() async throws {
        defer { home.cleanUp() }
        let repository = Repository()
        repository.id = 999
        try await installWithGh(repository)
        let (client, _) = client(repository)
        let status = try await check(client)
        guard case .failed(let reason) = status.state else { Issue.record("expected a failure"); return }
        #expect(reason.contains("different repository"))
    }

    @Test(arguments: ["SKILL.md", "notes.md", "added.md"])
    func findsLocalEditsWithGhsKeysStripped(_ file: String) async throws {
        defer { home.cleanUp() }
        let repository = Repository()
        let folder = try await installWithGh(repository)
        let url = folder.appending(path: file)
        let old = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
        try home.write(old.replacingOccurrences(of: "Version one", with: "Version one, edited") + "More\n", to: url)
        github.set("skills/pdf/SKILL.md", skillText("pdf", body: "Version two"))
        let (client, _) = client(repository)
        let status = try await check(client)
        #expect(status.state == .updateAvailable)
        #expect(status.localModifications == .modified)
    }

    @Test func offlineCheckMatchesWhenOnlyGhsKeysWereAdded() async throws {
        defer { home.cleanUp() }
        let repository = Repository()
        let folder = try await installWithGh(repository)
        let tree = try #require(repository.installed?.tree)
        // Upstream text with gh's keys added line by line, as Atlas writes them.
        let upstream = skillText("pdf", body: "Version one")
        let edited = try #require(GitHubCLIFrontmatter.rewriting(upstream, set: [
            ("github-repo", "https://github.com/octo/skills"), ("github-tree-sha", tree), ("github-path", "skills/pdf"),
        ]))
        try home.write(edited, to: folder.appending(path: "SKILL.md"))
        let candidate = try #require(await home.library.updateCandidates(in: home.library.scan().skills).first)
        #expect(UpdateChecker.localModifications(candidate) == .unmodified)
        try home.write(edited + "Edited\n", to: folder.appending(path: "SKILL.md"))
        let edits = try #require(await home.library.updateCandidates(in: home.library.scan().skills).first)
        #expect(UpdateChecker.localModifications(edits) == .unknown)
    }

    @Test func applyingAnUpdateRewritesGhsRecord() async throws {
        defer { home.cleanUp() }
        let repository = Repository()
        let folder = try await installWithGh(repository, folder: ".agents/skills/pdf")
        let oldTree = try #require(repository.installed?.tree)
        // gh records its installs in the Skills CLI's global lock too.
        try home.writeSkillLock(["pdf": ["source": "octo/skills", "sourceType": "github", "sourceUrl": "https://github.com/octo/skills.git",
                                         "skillPath": "skills/pdf/SKILL.md", "skillFolderHash": oldTree,
                                         "installedAt": "2026-01-01T00:00:00Z", "updatedAt": "2026-01-01T00:00:00Z"]])
        #expect(try await attributions()["pdf"] == .some(.githubCLI))
        github.set("skills/pdf/SKILL.md", skillText("pdf", body: "Version two"))
        let (client, _) = client(repository)
        let status = try await check(client)
        #expect(status.candidate.lockEntry == nil)
        let newTree = try #require(status.remoteTree)

        let plan = try await UpdateChecker(client: client).plan(status)
        #expect(plan.localModifications == .unmodified)
        // The reviewed diff shows the metadata change along with the new body.
        #expect(plan.difference.modified.map(\.path) == ["SKILL.md"])
        let staged = try String(contentsOf: plan.staged.folder.appending(path: "SKILL.md"), encoding: .utf8)
        #expect(staged == """
        ---
        name: pdf
        description: Test instructions
        metadata:
          github-repo: "https://github.com/octo/skills"
          github-repo-id: "123"
          github-ref: "refs/heads/main"
          github-tree-sha: "\(newTree)"
          github-path: "skills/pdf"
        ---
        Version two

        """)

        try await home.library.applyUpdate(plan, decision: .update)
        let written = try String(contentsOf: folder.appending(path: "SKILL.md"), encoding: .utf8)
        #expect(written == staged)
        // Still gh's copy, now in step: the lock has the new tree too, and the next check is up to date.
        #expect(try await attributions()["pdf"] == .some(.githubCLI))
        let entry = try #require(await home.library.skillsCLIEntries().first)
        #expect(entry.skillFolderHash == newTree)
        let after = try await check(client)
        #expect(after.state == .upToDate)
        #expect(after.candidate.gitHubCLI?.tree == newTree)
        #expect(after.localModifications == .unmodified)
    }

    // MARK: - Review regressions

    /// gh keys in a published skill don't make Atlas update a copy that another installer owns from
    /// the repository the keys name.
    @Test func ghKeysInACopyAnotherInstallerOwnsAreNotFollowed() async throws {
        defer { home.cleanUp() }
        // Atlas installed it from a folder that carries gh keys for octo/skills.
        let source = home.home.appending(path: "source/atlas-skill")
        try home.write(ghSkillText("atlas-skill", tree: someTree), to: source.appending(path: "SKILL.md"))
        _ = try await home.library.install(folder: source, agent: .claude, project: nil)
        // The Skills CLI installed it from a website, and its files carry gh keys too.
        try home.write(ghSkillText("site-skill", tree: someTree), to: home.home.appending(path: ".agents/skills/site-skill/SKILL.md"))
        try home.writeSkillLock(["site-skill": [
            "source": "example.com", "sourceType": "well-known", "sourceUrl": "https://example.com/.well-known/agent-skills/index.json",
            "sourceBaseUrl": "https://example.com", "skillPath": "site-skill/SKILL.md",
            "wellKnownDigest": "sha256:" + String(repeating: "0", count: 64),
        ]])
        // gh's own copy is still followed.
        try home.write(ghSkillText("gh-skill", tree: someTree), to: home.home.appending(path: ".claude/skills/gh-skill/SKILL.md"))

        let result = try await attributions()
        #expect(result["atlas-skill"] == .some(.atlas))
        #expect(result["site-skill"] == .some(.skillsCLI))
        let candidates = await home.library.updateCandidates(in: home.library.scan().skills)
        #expect(candidates.map(\.location.folder.lastPathComponent) == ["gh-skill"])
        #expect(candidates.allSatisfy { $0.gitHubCLI != nil })
    }

    func checkForChanges(_ client: GitHubClient) async -> (statuses: [UpdateStatus], upstream: UpstreamChanges) {
        let candidates = await home.library.updateCandidates(in: home.library.scan().skills)
        return await UpdateChecker(client: client).checkForChanges(candidates)
    }

    /// gh follows the latest release, but the copy came from a branch: missing from the release isn't removed.
    @Test func aSkillMissingFromTheReleaseIsNotRemovedWhenItCameFromABranch() async throws {
        defer { home.cleanUp() }
        let repository = Repository()
        repository.release = "v2.0"
        try await installWithGh(repository)
        github.set("skills/other/SKILL.md", skillText("other"))
        github.set("skills/pdf/SKILL.md", nil)
        github.set("skills/pdf/notes.md", nil)
        let (client, _) = client(repository)

        let (statuses, changes) = await checkForChanges(client)

        #expect(statuses.first?.state == .notFound)
        #expect(changes.removed.isEmpty)
        let reason = try #require(changes.unverified.first?.reason)
        #expect(reason.contains("v2.0") && reason.contains("main"))
    }

    @Test func aSkillMissingFromTheRefItCameFromIsRemoved() async throws {
        defer { home.cleanUp() }
        let repository = Repository()
        repository.release = "v2.0"
        try await installWithGh(repository, ref: "refs/tags/v2.0")
        github.set("skills/other/SKILL.md", skillText("other"))
        github.set("skills/pdf/SKILL.md", nil)
        github.set("skills/pdf/notes.md", nil)
        let (client, _) = client(repository)

        let changes = await checkForChanges(client).upstream

        #expect(changes.removed.map(\.path) == ["skills/pdf"])
        #expect(changes.unverified.isEmpty)
    }

    /// A rate limit while settling a gh copy's local edits stops the check, like one on a trees call.
    @Test func aRateLimitWhileSettlingLocalEditsStopsTheCheck() async throws {
        defer { home.cleanUp() }
        let repository = Repository()
        try await installWithGh(repository)
        // A copy from another ref of the same repository, checked after the gh copy.
        let (plain, _) = github.client()
        let staged = try await GitHubSource.stage(GitHubReference("https://github.com/octo/skills/tree/v9/skills/pdf")!, client: plain)
        _ = try await home.library.install(staged, agent: .codex, project: nil)
        github.set("skills/pdf/SKILL.md", skillText("pdf", body: "Version two"))
        repository.lock.withLock { repository.limitInstalledTree = true }
        let (client, transport) = client(repository)

        let statuses = await checkForChanges(client).statuses

        #expect(statuses.count == 2)
        let gh = try #require(statuses.first { $0.candidate.gitHubCLI != nil })
        #expect(gh.state == .updateAvailable && gh.localModifications == .unknown)
        let other = try #require(statuses.first { $0.candidate.gitHubCLI == nil })
        guard case .failed(let reason) = other.state else { Issue.record("expected the later group to stop"); return }
        #expect(reason.contains("request limit"))
        #expect(!transport.apiRequests.contains { $0.url!.path == "/repos/octo/skills/git/trees/v9" })
    }

    /// A gh copy whose repository check failed shares its key with a listing that succeeded; it's still unverified.
    @Test func aFailedGhCopyInASuccessfulGroupIsUnverified() async throws {
        defer { home.cleanUp() }
        let repository = Repository()
        repository.id = 999
        try await installWithGh(repository)
        // A Skills CLI copy from the same repository with no ref, so its listing has the same key.
        github.set("skills/ui/SKILL.md", skillText("ui"))
        try home.write(skillText("ui"), to: home.home.appending(path: ".agents/skills/ui/SKILL.md"))
        try home.writeSkillLock(["ui": ["source": "octo/skills", "sourceType": "github", "skillPath": "skills/ui/SKILL.md",
                                        "skillFolderHash": someTree]])
        let (client, _) = client(repository)

        let (statuses, changes) = await checkForChanges(client)

        #expect(statuses.count == 2)
        let gh = try #require(statuses.first { $0.candidate.gitHubCLI != nil })
        guard case .failed = gh.state else { Issue.record("expected the gh copy to fail"); return }
        let unverified = try #require(changes.unverified.first { $0.candidate.gitHubCLI != nil })
        #expect(unverified.reason.contains("different repository"))
    }

    @Test func theMetadataFlagIsClearWhenAtlasCanKeepGhsRecord() async throws {
        defer { home.cleanUp() }
        let repository = Repository()
        try await installWithGh(repository, folder: ".agents/skills/pdf")
        github.set("skills/pdf/SKILL.md", skillText("pdf", body: "Version two"))
        let (client, _) = client(repository)
        let plan = try await UpdateChecker(client: client).plan(try await check(client))
        #expect(!plan.dropsGitHubCLIMetadata)
        let outcome = try await home.library.applyUpdate(plan, decision: .update)
        #expect(!outcome.droppedGitHubCLIMetadata)
    }

    @Test func theMetadataFlagIsSetWhenAtlasCantEditTheMetadataLineByLine() async throws {
        defer { home.cleanUp() }
        let repository = Repository()
        let folder = try await installWithGh(repository, folder: ".agents/skills/pdf")
        // The new SKILL.md keeps its metadata in a flow map, which can't be edited line by line.
        github.set("skills/pdf/SKILL.md", "---\nname: pdf\ndescription: Test instructions\nmetadata: {author: octo}\n---\nVersion two\n")
        let (client, _) = client(repository)
        let plan = try await UpdateChecker(client: client).plan(try await check(client))
        #expect(plan.localModifications == .unmodified)
        #expect(plan.dropsGitHubCLIMetadata)
        #expect(ReviewedUpdate.github(plan).dropsGitHubCLIMetadata)

        let outcome = try await home.library.applyUpdate(plan, decision: .update)
        #expect(outcome.droppedGitHubCLIMetadata)
        // Without gh's keys the copy is no longer gh's, which is what the flag warned about.
        let written = try String(contentsOf: folder.appending(path: "SKILL.md"), encoding: .utf8)
        #expect(!written.contains("github-tree-sha"))
        #expect(try await attributions()["pdf"] != .some(.githubCLI))
    }
}
