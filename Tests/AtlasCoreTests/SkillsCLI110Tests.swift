import CryptoKit
import Foundation
import Testing
@testable import AtlasCore

// Skills CLI 1.10.x: migrated global locks, wellKnownDigest, sorted lock files and `add --rename`.
// The lock layouts follow vercel-labs/skills v1.10.1 (src/lock/global.ts, local.ts, file.ts).

private func digest(_ data: Data) -> String { "sha256:" + SHA256.hash(data: data).hex }
private let indexURL = "https://example.com/.well-known/agent-skills/index.json"
private let schemaURL = "https://schemas.agentskills.io/discovery/0.2.0/schema.json"

/// A website with one `skill-md` entry per `[name: file text]`.
private func site(_ skills: [String: String], schema: String? = schemaURL, url: String = indexURL) -> StubTransport {
    let entries = skills.sorted { $0.key < $1.key }.map { name, text -> [String: Any] in
        ["name": name, "type": "skill-md", "description": "Test", "url": "/.well-known/agent-skills/\(name)/SKILL.md",
         "digest": digest(Data(text.utf8))]
    }
    var body: [String: Any] = ["skills": entries]
    if let schema { body["$schema"] = schema }
    let data = try! JSONSerialization.data(withJSONObject: body)
    return StubTransport { request in
        if request.url?.absoluteString == url { return (200, [:], data) }
        if let path = request.url?.path, let name = skills.keys.first(where: { path == "/.well-known/agent-skills/\($0)/SKILL.md" }) {
            return (200, [:], Data(skills[name]!.utf8))
        }
        return (404, [:], Data())
    }
}

struct MigratedGlobalLockTests {
    let home: TestHome
    init() throws { home = try TestHome() }

    /// What the CLI's `migrateLock` accepts: no `skillFolderHash`, older shapes, any extra fields.
    func writeOldLock(version: Int) throws {
        try home.writeJSON([
            "version": version,
            "skills": [
                "pdf": [
                    "source": "octo/skills", "sourceType": "github", "sourceUrl": "https://github.com/octo/skills.git",
                    "skillPath": "skills/pdf/SKILL.md", "contentHash": "dropped-by-the-cli",
                    "installedAt": "2025-06-01T00:00:00.000Z", "updatedAt": "2025-06-02T00:00:00.000Z",
                ],
                "docs": ["source": "octo/skills", "sourceType": "github", "sourceUrl": "https://github.com/octo/skills.git",
                         "installedAt": "2025-06-01T00:00:00.000Z", "updatedAt": "2025-06-01T00:00:00.000Z"],
                "broken": ["sourceType": "github"],
            ],
        ], to: ".agents/.skill-lock.json")
    }

    @Test(arguments: [1, 2])
    func readsOlderGlobalLocksWithoutAFolderHash(_ version: Int) async throws {
        defer { home.cleanUp() }
        try writeOldLock(version: version)
        let entries = await home.library.skillsCLIEntries()
        // One damaged entry doesn't cost the others.
        #expect(entries.map(\.name) == ["docs", "pdf"])
        let pdf = try #require(entries.last)
        #expect(pdf.lockVersion == version)
        #expect(pdf.source == "octo/skills" && pdf.skillPath == "skills/pdf/SKILL.md")
        #expect(pdf.skillFolderHash == nil && pdf.provenance.tree == nil)
        #expect(pdf.provenance.github?.provenanceKey == "github.com/octo/skills")
        #expect(pdf.provenance.path == "skills/pdf")
        #expect(pdf.installedAt == Date(timeIntervalSince1970: 1_748_736_000))
        #expect(pdf.updatedAt == Date(timeIntervalSince1970: 1_748_822_400))
        // Nothing to compare the files with, so Atlas can't say whether they were edited.
        try home.makeSkill(at: ".agents/skills/pdf", name: "pdf")
        #expect(await home.library.skillsCLIHasLocalModifications(pdf) == nil)
    }

    @Test func attributesCopiesFromAnOlderLockToTheSkillsCLI() async throws {
        defer { home.cleanUp() }
        try writeOldLock(version: 2)
        try home.makeSkill(at: ".agents/skills/pdf", name: "pdf")
        try home.makeSkill(at: ".agents/skills/unrecorded", name: "unrecorded")
        let skills = await home.library.scan().skills
        let details = await home.library.installationDetails(for: skills.flatMap(\.locations))
        let attribution = Dictionary(uniqueKeysWithValues: skills.map { skill in
            (skill.manifest.name, details[skill.locations[0].id]?.attribution)
        })
        #expect(attribution["pdf"] == .skillsCLI)
        #expect(attribution["unrecorded"] == .some(nil))
        let pdf = try #require(skills.first { $0.manifest.name == "pdf" }?.locations.first)
        #expect(pdf.provenance == "github.com/octo/skills")
    }

    @Test func checksGitBackedEntriesWithoutAHashAgainstTheFilesOnDisk() async throws {
        defer { home.cleanUp() }
        let github = FakeGitHub(["skills/pdf/SKILL.md": skillText("pdf", body: "One")])
        let (client, _) = github.client()
        let staged = try await GitHubSource.stage(GitHubReference("https://github.com/octo/skills/tree/main/skills/pdf")!, client: client)
        let destination = await home.library.destination(for: "pdf", agent: .codex, project: nil)
        try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: staged.folder, to: destination)
        try writeOldLock(version: 2)

        func status() async throws -> UpdateStatus {
            let skills = await home.library.scan().skills
            let candidates = await home.library.updateCandidates(in: skills)
            let candidate = try #require(candidates.first)
            #expect(candidate.pathKnown && candidate.recordedTree == nil)
            return try #require(await UpdateChecker(client: client).check([candidate]).first)
        }
        let current = try await status()
        #expect(current.state == .upToDate)
        #expect(current.remotePath == "skills/pdf")
        // No recorded hash and no receipt: Atlas says nothing about local edits.
        #expect(current.localModifications == .unknown)

        github.set("skills/pdf/SKILL.md", skillText("pdf", body: "Two"))
        let newer = try await status()
        #expect(newer.state == .updateAvailable)
        #expect(newer.localModifications == .unknown)
    }

    @Test func aMigratedVersionThreeEntryWithAnEmptyHashHasNoTree() async throws {
        defer { home.cleanUp() }
        // After the CLI migrates a lock, or for a non-Git source, `skillFolderHash` is "".
        try home.writeSkillLock(["pdf": ["source": "octo/skills", "sourceType": "github", "skillFolderHash": ""]])
        let entry = try #require(await home.library.skillsCLIEntries().first)
        #expect(entry.skillFolderHash == "" && entry.provenance.tree == nil)
        try home.makeSkill(at: ".agents/skills/pdf", name: "pdf")
        #expect(await home.library.skillsCLIHasLocalModifications(entry) == nil)
    }

    @Test func versionZeroAndNewerGlobalLocksAreReadLikeTheCLIReadsThem() async throws {
        defer { home.cleanUp() }
        try home.writeJSON(["version": 4, "skills": ["pdf": ["source": "octo/skills", "sourceType": "github",
                                                             "skillFolderHash": String(repeating: "a", count: 40)]]],
                           to: ".agents/.skill-lock.json")
        #expect(await home.library.skillsCLIEntries().map(\.name) == ["pdf"])
        // A project lock still has to be version 1 or 2.
        let project = home.home.appending(path: "project")
        try home.writeJSON(["version": 3, "skills": ["pdf": ["source": "a/b", "sourceType": "github", "computedHash": ""]]],
                           to: "project/skills-lock.json")
        #expect(await home.library.skillsCLIEntries(project: project).filter { $0.scope == .project }.isEmpty)
    }
}

struct SkillsCLILockFieldsTests {
    @Test func decodesWellKnownAndNewFieldsInBothLocks() async throws {
        let home = try TestHome()
        defer { home.cleanUp() }
        let hash = digest(Data("x".utf8))
        try home.writeJSON(["version": 3, "skills": ["review": [
            "source": "example.com", "sourceType": "well-known", "sourceUrl": "https://example.com/.well-known/agent-skills/review/SKILL.md",
            "skillFolderHash": "", "sourceBaseUrl": "https://example.com", "wellKnownDigest": hash, "pluginName": "bundle",
            "installedAt": "2026-12-01T00:00:00.000Z", "updatedAt": "2026-12-01T00:00:00.000Z",
        ]]], to: ".agents/.skill-lock.json")
        try home.writeJSON(["version": 2, "skills": ["notes": [
            "source": "example.com", "sourceType": "well-known", "sourceUrl": "https://example.com", "computedHash": "abc",
            "wellKnownDigest": hash, "via": ".", "subagents": ["", "reviewer"], "eveHash": "def",
        ]]], to: "project/skills-lock.json")
        let entries = await home.library.skillsCLIEntries(project: home.home.appending(path: "project"))
        let global = try #require(entries.first { $0.scope == .global })
        #expect(global.sourceBaseURL == "https://example.com" && global.wellKnownDigest == hash && global.pluginName == "bundle")
        let local = try #require(entries.first { $0.scope == .project })
        #expect(local.wellKnownDigest == hash && local.via == "." && local.subagents == ["", "reviewer"] && local.eveHash == "def")
        #expect(local.sourceBaseURL == nil && local.sourceURL == "https://example.com")
    }
}

/// A skill installed with `skills add owner/repo --skill pdf --rename pdf-mine`: the lock key and the
/// folder are the installed name, `skillName` is the upstream one, `skillPath` is the upstream folder.
struct RenamedSkillTests {
    let home: TestHome
    init() throws { home = try TestHome() }
    static let tree = String(repeating: "b", count: 40)

    func install(renamed name: String, upstreamBody: String = "Upstream") async throws -> (client: GitHubClient, github: FakeGitHub) {
        let github = FakeGitHub(["skills/pdf/SKILL.md": skillText("pdf", body: upstreamBody)])
        let (client, _) = github.client()
        // The CLI rewrites `name` in the renamed copy's SKILL.md.
        try home.makeSkill(at: ".agents/skills/\(name)", name: name, body: upstreamBody)
        try home.makeSkill(at: ".agents/skills/pdf", name: "pdf", body: upstreamBody)
        try home.write(skillText("pdf", body: upstreamBody), to: home.home.appending(path: ".claude/skills/pdf/SKILL.md"))
        try home.writeJSON(["version": 3, "skills": [
            name: ["source": "octo/skills", "sourceType": "github", "sourceUrl": "https://github.com/octo/skills.git",
                   "skillName": "pdf", "skillPath": "skills/pdf/SKILL.md", "skillFolderHash": Self.tree,
                   "installedAt": "2026-12-01T00:00:00.000Z", "updatedAt": "2026-12-01T00:00:00.000Z"],
            "pdf": ["source": "octo/skills", "sourceType": "github", "sourceUrl": "https://github.com/octo/skills.git",
                    "skillPath": "skills/pdf/SKILL.md", "skillFolderHash": Self.tree,
                    "installedAt": "2026-12-01T00:00:00.000Z", "updatedAt": "2026-12-01T00:00:00.000Z"],
        ]], to: ".agents/.skill-lock.json")
        return (client, github)
    }

    @Test func isAttributedAndKeepsItsUpstreamName() async throws {
        defer { home.cleanUp() }
        _ = try await install(renamed: "pdf-mine")
        let entries = await home.library.skillsCLIEntries()
        let renamed = try #require(entries.first { $0.name == "pdf-mine" })
        #expect(renamed.skillName == "pdf" && renamed.upstreamName == "pdf")
        #expect(renamed.folder.lastPathComponent == "pdf-mine")
        #expect(renamed.sourceFolder == "skills/pdf")

        let skills = await home.library.scan().skills
        let mine = try #require(skills.first { $0.manifest.name == "pdf-mine" })
        let details = await home.library.installationDetails(for: mine.locations)
        #expect(details[mine.locations[0].id]?.attribution == .skillsCLI)
        #expect(mine.installers == [.skillsCLI])
    }

    @Test func sharesItsSourceWithCopiesOfTheUpstreamSkill() async throws {
        defer { home.cleanUp() }
        _ = try await install(renamed: "pdf-mine")
        let skills = await home.library.scan().skills
        let mine = try #require(skills.first { $0.manifest.name == "pdf-mine" }?.locations.first)
        let upstream = try #require(skills.first { $0.manifest.name == "pdf" }?.locations.first { $0.folder.lastPathComponent == "pdf" })
        #expect(mine.provenance == "github.com/octo/skills" && upstream.provenance == mine.provenance)
        // A renamed folder whose SKILL.md still says `pdf` joins the upstream skill, not a skill of its own.
        try home.makeSkill(at: ".agents/skills/pdf-mine", name: "pdf", body: "Edited")
        let regrouped = await home.library.scan().skills.filter { $0.manifest.name == "pdf" }
        #expect(regrouped.count == 1)
        #expect(Set(regrouped[0].locations.map(\.folder.lastPathComponent)).isSuperset(of: ["pdf", "pdf-mine"]))
    }

    @Test func isMatchedByItsSkillPathAndNotByItsFolderName() async throws {
        defer { home.cleanUp() }
        let (client, github) = try await install(renamed: "pdf-mine")
        // Nothing in the repository is called `pdf-mine`. The remote tree holds `skills/pdf`.
        let skills = await home.library.scan().skills
        let candidates = await home.library.updateCandidates(in: skills)
        let mine = try #require(candidates.first { $0.location.folder.lastPathComponent == "pdf-mine" })
        #expect(mine.pathKnown && mine.reference.path == "skills/pdf")
        #expect(mine.lockEntry?.skillName == "pdf")
        let status = try #require(await UpdateChecker(client: client).check([mine]).first)
        #expect(status.state == .updateAvailable && status.remotePath == "skills/pdf")
        #expect(status.remoteTree != nil)
        _ = github
    }

    @Test func fallsBackToTheUpstreamNameWhenTheLockHasNoPath() async throws {
        defer { home.cleanUp() }
        let (client, _) = try await install(renamed: "pdf-mine")
        // A lock without `skillPath` makes the checker look for a folder by name. After a rename that
        // name is `skillName`, because the folder name and the new `name` don't exist upstream.
        // Edited as JSON: removing the text `"skillPath":…,` missed it whenever it was the entry's last key.
        let lockURL = home.home.appending(path: ".agents/.skill-lock.json")
        var lock = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: lockURL)) as? [String: Any])
        let entries = try #require(lock["skills"] as? [String: [String: Any]])
        lock["skills"] = entries.mapValues { $0.filter { $0.key != "skillPath" } }
        try JSONSerialization.data(withJSONObject: lock).write(to: lockURL)
        let skills = await home.library.scan().skills
        let mine = try #require(await home.library.updateCandidates(in: skills).first { $0.location.folder.lastPathComponent == "pdf-mine" })
        #expect(!mine.pathKnown)
        let status = try #require(await UpdateChecker(client: client).check([mine]).first)
        #expect(status.remotePath == "skills/pdf")
    }
}

struct LockFileFormatTests {
    @Test func sortsKeysAtEveryLevelLikeTheCLI() throws {
        let unsorted = """
        {
          "version": 3,
          "skills": {
            "zeta": { "updatedAt": "b", "source": "z/z", "list": [ {"b": 1, "a": 2}, "keep order" ] },
            "Alpha": { "sourceType": "github", "source": "a/a", "wellKnownDigest": "d", "skillFolderHash": "" },
            "10": { "x": 1 },
            "9": { "x": 2 }
          },
          "lastSelectedAgents": ["pi", "codex"],
          "dismissed": { "findSkillsPrompt": true }
        }
        """
        let sorted = try OrderedJSON.parse(Data(unsorted.utf8)).sortedForLock().serialized()
        #expect(sorted == """
        {
          "dismissed": {
            "findSkillsPrompt": true
          },
          "lastSelectedAgents": [
            "pi",
            "codex"
          ],
          "skills": {
            "9": {
              "x": 2
            },
            "10": {
              "x": 1
            },
            "Alpha": {
              "skillFolderHash": "",
              "source": "a/a",
              "sourceType": "github",
              "wellKnownDigest": "d"
            },
            "zeta": {
              "list": [
                {
                  "a": 2,
                  "b": 1
                },
                "keep order"
              ],
              "source": "z/z",
              "updatedAt": "b"
            }
          },
          "version": 3
        }
        """)
    }

    @Test func keysCompareByUTF16CodeUnit() throws {
        // U+FF5E (one unit, 0xFF5E) sorts before U+1F600 (surrogates 0xD83D…) in JavaScript but after it by scalar.
        let text = "{\"\\uff5e\": 1, \"\\ud83d\\ude00\": 2, \"b\": 3, \"B\": 4}"
        let keys = try OrderedJSON.parse(Data(text.utf8)).sortedForLock().members?.map(\.key)
        #expect(keys == ["B", "b", "😀", "\u{FF5E}"])
    }

    /// Matches what `skills@1.10.1 add <folder> --copy` wrote in a scratch project and HOME, with the
    /// machine-specific paths and times replaced.
    @Test func theRealCLIsFilesAreAlreadyInCanonicalForm() throws {
        let project = """
        {
          "skills": {
            "demo": {
              "computedHash": "83fa7943dc1d23f0c609d18cc23b2a07b1541225ced3108c26db154ab64a2167",
              "installMode": "copy",
              "source": "../src/demo",
              "sourceType": "local"
            }
          },
          "version": 2
        }

        """
        let global = """
        {
          "dismissed": {},
          "skills": {
            "demo": {
              "installMode": "copy",
              "installedAt": "2026-12-05T21:18:01.665Z",
              "skillFolderHash": "83fa7943dc1d23f0c609d18cc23b2a07b1541225ced3108c26db154ab64a2167",
              "source": "/tmp/src/demo",
              "sourceType": "local",
              "sourceUrl": "/tmp/src/demo",
              "updatedAt": "2026-12-05T21:18:01.665Z"
            }
          },
          "version": 3
        }

        """
        for text in [project, global] {
            let json = try OrderedJSON.parse(Data(text.utf8))
            #expect(json.sortedForLock().serialized() + "\n" == text)
        }
    }

    @Test func writesTheWholeFileSortedWithANewline() async throws {
        let home = try TestHome()
        defer { home.cleanUp() }
        // An older CLI wrote this global lock unsorted and without a final newline.
        let old = """
        {
          "version": 3,
          "skills": {
            "pdf": {
              "source": "octo/skills",
              "sourceType": "github",
              "skillFolderHash": "\(String(repeating: "1", count: 40))",
              "installedAt": "2026-01-01T00:00:00.000Z",
              "updatedAt": "2026-01-01T00:00:00.000Z"
            }
          },
          "dismissed": {}
        }
        """
        try home.write(old, to: home.home.appending(path: ".agents/.skill-lock.json"))
        let folder = home.home.appending(path: ".agents/skills/pdf")
        let target = try #require(SkillsCLILockWriter.locate(folder: folder, home: home.home, globalLock: home.home.appending(path: ".agents/.skill-lock.json")))
        let newTree = String(repeating: "2", count: 40)
        let result = SkillsCLILockWriter.edit(target, changes: [("skillFolderHash", newTree), ("commit", String(repeating: "c", count: 40)),
                                                                ("updatedAt", "2026-12-05T00:00:00.000Z")])
        #expect(result == .updated(lock: abbreviate(target.url.path)))
        let text = try String(contentsOf: target.url, encoding: .utf8)
        #expect(text == """
        {
          "dismissed": {},
          "skills": {
            "pdf": {
              "commit": "\(String(repeating: "c", count: 40))",
              "installedAt": "2026-01-01T00:00:00.000Z",
              "skillFolderHash": "\(newTree)",
              "source": "octo/skills",
              "sourceType": "github",
              "updatedAt": "2026-12-05T00:00:00.000Z"
            }
          },
          "version": 3
        }

        """)
    }
}

struct WellKnownUpdateTests {
    let home: TestHome
    let text = skillText("code-review", body: "One")
    init() throws { home = try TestHome() }

    /// Installs `code-review` the way Import does: list, stage, install.
    func installWithAtlas(project: URL? = nil) async throws -> SkillLocation {
        let source = try WellKnownSource(address: "https://example.com", transport: site(["code-review": text]))
        let skill = try #require(try await source.list().skills.first)
        let staged = try await source.stage(skill)
        _ = try await home.library.install(staged, agent: .codex, project: project)
        return try #require(await home.library.scan(project: project).skills.first?.locations.first)
    }

    func check(_ transport: StubTransport, project: URL? = nil) async throws -> [WellKnownUpdateStatus] {
        let skills = await home.library.scan(project: project).skills
        let candidates = await home.library.wellKnownUpdateCandidates(in: skills, project: project)
        return await WellKnownUpdateChecker(transport: transport).check(candidates)
    }

    @Test func checksAnAtlasInstallByTheDigestInItsReceipt() async throws {
        defer { home.cleanUp() }
        let location = try await installWithAtlas()
        let receipt = try #require(await home.library.receipt(for: location))
        #expect(receipt.provenance?.kind == .wellKnown)
        #expect(receipt.provenance?.contentHash == digest(Data(text.utf8)))

        let same = site(["code-review": text])
        let current = try #require(try await check(same).first)
        #expect(current.state == .upToDate && current.localModifications == .unmodified)
        #expect(current.candidate.sourceName == "code-review")
        #expect(same.requests.count == 1, "one request per site")

        let changed = try #require(try await check(site(["code-review": skillText("code-review", body: "Two")])).first)
        #expect(changed.state == .updateAvailable)
        #expect(changed.remoteDigest == digest(Data(skillText("code-review", body: "Two").utf8)))

        try home.write("edited", to: location.folder.appending(path: "notes.md"))
        let edited = try #require(try await check(same).first)
        #expect(edited.state == .upToDate && edited.localModifications == .modified)
    }

    @Test func reportsRemovedSkillsAndSitesThatAreDown() async throws {
        defer { home.cleanUp() }
        _ = try await installWithAtlas()
        let gone = try #require(try await check(site(["other": skillText("other")])).first)
        #expect(gone.state == .notFound)
        let down = try #require(try await check(StubTransport { _ in (500, [:], Data()) }).first)
        guard case .failed(let message) = down.state else { Issue.record("Expected a failure"); return }
        #expect(message.contains("HTTP 500"))
        let unknown = try #require(try await check(site(["code-review": text], schema: "https://schemas.agentskills.io/discovery/9.0.0/schema.json")).first)
        guard case .failed = unknown.state else { Issue.record("Expected a failure"); return }
    }

    @Test func checksCLIInstallsFromTheGlobalLockByWellKnownDigest() async throws {
        defer { home.cleanUp() }
        try home.makeSkill(at: ".agents/skills/review-mine", name: "review-mine")
        try home.makeSkill(at: ".agents/skills/untracked", name: "untracked")
        let recorded = digest(Data(text.utf8))
        try home.writeJSON(["version": 3, "skills": [
            // Installed with `--rename review-mine`: the site calls it `code-review`.
            "review-mine": ["source": "example.com", "sourceType": "well-known", "skillName": "code-review", "skillFolderHash": "",
                            "sourceUrl": "https://example.com/.well-known/agent-skills/code-review/SKILL.md",
                            "sourceBaseUrl": "https://example.com", "wellKnownDigest": recorded],
            // The CLI skips entries without a digest or a site, and so does Atlas.
            "untracked": ["source": "example.com", "sourceType": "well-known", "skillFolderHash": "",
                          "sourceBaseUrl": "https://example.com"],
        ]], to: ".agents/.skill-lock.json")
        let statuses = try await check(site(["code-review": text]))
        #expect(statuses.map(\.candidate.location.folder.lastPathComponent) == ["review-mine"])
        #expect(statuses.first?.state == .upToDate)
        #expect(statuses.first?.localModifications == .unknown)
        let newer = try await check(site(["code-review": skillText("code-review", body: "Two")]))
        #expect(newer.first?.state == .updateAvailable)
    }

    @Test func checksProjectLockInstallsAndKnowsWhenTheyWereEdited() async throws {
        defer { home.cleanUp() }
        let project = home.home.appending(path: "project")
        let folder = try home.makeSkill(at: "project/.agents/skills/code-review", name: "code-review")
        let recorded = digest(Data(text.utf8))
        try home.writeJSON(["version": 2, "skills": ["code-review": [
            "source": "example.com", "sourceType": "well-known", "sourceUrl": "https://example.com",
            "computedHash": try SkillsCLILock.computedHash(of: folder), "wellKnownDigest": recorded,
        ]]], to: "project/skills-lock.json")
        let clean = try #require(try await check(site(["code-review": text]), project: project).first)
        #expect(clean.state == .upToDate && clean.localModifications == .unmodified)
        try home.write("edited", to: folder.appending(path: "notes.md"))
        let edited = try #require(try await check(site(["code-review": text]), project: project).first)
        #expect(edited.localModifications == .modified)
    }

    @Test func aSiteWithTheOlderIndexFormatCannotBeChecked() async throws {
        defer { home.cleanUp() }
        try home.makeSkill(at: ".agents/skills/legacy", name: "legacy")
        try home.writeJSON(["version": 3, "skills": ["legacy": [
            "source": "example.com", "sourceType": "well-known", "skillFolderHash": "", "sourceBaseUrl": "https://example.com",
            "wellKnownDigest": digest(Data("x".utf8)),
        ]]], to: ".agents/.skill-lock.json")
        let legacy = StubTransport { request in
            if request.url?.path == "/.well-known/skills/index.json" {
                return (200, [:], try! JSONSerialization.data(withJSONObject: ["skills": [["name": "legacy", "files": ["SKILL.md"]]]]))
            }
            return (404, [:], Data())
        }
        let status = try #require(try await check(legacy).first)
        guard case .failed(let message) = status.state else { Issue.record("Expected a failure"); return }
        #expect(message.contains("older index format"))
    }

    @Test func oneRequestPerSiteHoweverManySkillsComeFromIt() async throws {
        defer { home.cleanUp() }
        let other = skillText("other", body: "x")
        for name in ["code-review", "other"] { try home.makeSkill(at: ".agents/skills/\(name)", name: name) }
        try home.writeJSON(["version": 3, "skills": Dictionary(uniqueKeysWithValues: [("code-review", text), ("other", other)].map { name, body in
            (name, ["source": "example.com", "sourceType": "well-known", "skillFolderHash": "", "sourceBaseUrl": "https://example.com",
                    "wellKnownDigest": digest(Data(body.utf8))])
        })], to: ".agents/.skill-lock.json")
        let transport = site(["code-review": text, "other": other])
        let statuses = try await check(transport)
        #expect(statuses.count == 2 && statuses.allSatisfy { $0.state == .upToDate })
        #expect(transport.requests.count == 1)
    }
}
