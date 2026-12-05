import Foundation
import Testing
@testable import AtlasCore

/// Skills removed from, moved within, or added to a repository since they were installed.
struct UpstreamChangesTests {
    let github = FakeGitHub([
        "skills/pdf/SKILL.md": skillText("pdf", body: "Version one"),
        "skills/pdf/notes.md": "Notes\n",
        "skills/ui/SKILL.md": skillText("ui", description: "Design interfaces"),
        "docs/writer/SKILL.md": skillText("Writer", description: "Write plainly"),
    ])
    let home: TestHome

    init() throws { home = try TestHome() }

    func installPdf(client: GitHubClient) async throws -> [UpdateCandidate] {
        let staged = try await GitHubSource.stage(GitHubReference("https://github.com/octo/skills/tree/main/skills/pdf")!, client: client)
        _ = try await home.library.install(staged, agent: .claude, project: nil)
        return await home.library.updateCandidates(in: home.library.scan().skills)
    }

    func removePdf() {
        github.set("skills/pdf/SKILL.md", nil)
        github.set("skills/pdf/notes.md", nil)
    }

    @Test func reportsASkillDeletedUpstream() async throws {
        defer { home.cleanUp() }
        let (client, transport) = github.client()
        let candidates = try await installPdf(client: client)
        removePdf()
        let before = transport.apiRequests.count

        let (statuses, changes) = await UpdateChecker(client: client).checkForChanges(candidates)

        #expect(statuses.first?.state == .notFound)
        let removed = try #require(changes.removed.first)
        #expect(changes.removed.count == 1)
        #expect(removed.path == "skills/pdf")
        #expect(removed.evidence.contains("octo/skills"))
        #expect(changes.moved.isEmpty)
        #expect(changes.unverified.isEmpty)
        // The check's single trees call was reused for the analysis.
        #expect(transport.apiRequests.count - before == 1)
    }

    @Test func keepKeyChangesWithTheRepository() async throws {
        defer { home.cleanUp() }
        let (client, _) = github.client()
        let candidates = try await installPdf(client: client)
        removePdf()
        let first = try #require(await UpdateChecker(client: client).checkForChanges(candidates).upstream.removed.first)
        github.set("skills/ui/SKILL.md", skillText("ui", description: "Changed"))
        let second = try #require(await UpdateChecker(client: client).checkForChanges(candidates).upstream.removed.first)
        #expect(first.keepKey != second.keepKey)
    }

    @Test func aRenamedFolderIsMovedNotRemoved() async throws {
        defer { home.cleanUp() }
        let (client, _) = github.client()
        let candidates = try await installPdf(client: client)
        removePdf()
        github.set("tools/documents/SKILL.md", skillText("pdf", body: "Moved"))

        let changes = await UpdateChecker(client: client).checkForChanges(candidates).upstream

        #expect(changes.removed.isEmpty)
        let moved = try #require(changes.moved.first)
        #expect(moved.oldPath == "skills/pdf")
        #expect(moved.newPath == "tools/documents")
        // A moved skill isn't also offered as new.
        #expect(changes.repositories.flatMap(\.newSkills).map(\.folder).sorted() == ["docs/writer", "skills/ui"])
    }

    @Test func twoSkillsWithTheSameNameAreNotCalledRemoved() async throws {
        defer { home.cleanUp() }
        let (client, _) = github.client()
        let candidates = try await installPdf(client: client)
        removePdf()
        github.set("a/pdf/SKILL.md", skillText("pdf"))
        github.set("b/pdf/SKILL.md", skillText("PDF"))

        let changes = await UpdateChecker(client: client).checkForChanges(candidates).upstream

        #expect(changes.removed.isEmpty)
        #expect(changes.moved.isEmpty)
        #expect(changes.unverified.count == 1)
    }

    @Test func aRateLimitIsNotARemoval() async throws {
        defer { home.cleanUp() }
        let (client, _) = github.client()
        let candidates = try await installPdf(client: client)
        removePdf()
        github.exhausted = true

        let (statuses, changes) = await UpdateChecker(client: client).checkForChanges(candidates)

        #expect(statuses.allSatisfy { if case .failed = $0.state { true } else { false } })
        #expect(changes.removed.isEmpty)
        #expect(changes.moved.isEmpty)
        #expect(changes.repositories.isEmpty)
        let reason = try #require(changes.unverified.first?.reason)
        #expect(reason.contains("request limit"))
    }

    @Test func aMissingRepositoryOrRefIsNotARemoval() async throws {
        defer { home.cleanUp() }
        let (client, _) = github.client()
        let candidates = try await installPdf(client: client)
        #expect(candidates.first?.reference.ref == "main")
        let gone = StubTransport { _ in (404, [:], Data(#"{"message":"Not Found"}"#.utf8)) }

        let (statuses, changes) = await UpdateChecker(client: GitHubClient(transport: gone)).checkForChanges(candidates)

        #expect(statuses.allSatisfy { if case .failed = $0.state { true } else { false } })
        #expect(changes.removed.isEmpty)
        #expect(changes.repositories.isEmpty)
        #expect(changes.unverified.count == 1)
        #expect(changes.unverified.first?.reason.contains("can’t find octo/skills") == true)
    }

    @Test func aTruncatedListingIsNotProofOfDeletion() async throws {
        defer { home.cleanUp() }
        let (client, _) = github.client()
        let candidates = try await installPdf(client: client)
        removePdf()
        let tree = try JSONSerialization.jsonObject(with: github.treeJSON()) as! [String: Any]
        var truncated = tree
        truncated["truncated"] = true
        let body = try JSONSerialization.data(withJSONObject: truncated)
        let transport = StubTransport { request in
            request.url?.path.contains("/git/trees/") == true ? (200, [:], body) : self.github.reply(request)
        }

        let changes = await UpdateChecker(client: GitHubClient(transport: transport)).checkForChanges(candidates).upstream

        #expect(changes.removed.isEmpty)
        #expect(changes.unverified.first?.reason.contains("cut off") == true)
        #expect(changes.repositories.first?.incomplete == true)
    }

    @Test func listsNewSkillsAndLeavesOutInstalledOnes() async throws {
        defer { home.cleanUp() }
        let (client, transport) = github.client()
        let candidates = try await installPdf(client: client)
        let before = transport.apiRequests.count

        let changes = await UpdateChecker(client: client).checkForChanges(candidates).upstream

        let repository = try #require(changes.repositories.first)
        #expect(changes.repositories.count == 1)
        #expect(repository.name == "octo/skills")
        #expect(repository.newSkills.map(\.name) == ["ui", "Writer"])
        #expect(repository.newSkills.map(\.description) == ["Design interfaces", "Write plainly"])
        #expect(repository.newSkills.first?.remote.provenance.path == "skills/ui")
        #expect(changes.removed.isEmpty)
        #expect(transport.apiRequests.count - before == 1)
    }

    @Test func oneListingCallPerRepositoryAndRef() async throws {
        defer { home.cleanUp() }
        let (client, transport) = github.client()
        var candidates = try await installPdf(client: client)
        // The same candidate twice: still one repository and ref.
        candidates.append(contentsOf: candidates)
        let before = transport.apiRequests.count

        _ = await UpdateChecker(client: client).checkForChanges(candidates)

        #expect(transport.apiRequests.count - before == 1)
        #expect(transport.apiRequests.dropFirst(before).allSatisfy { $0.url?.path.contains("/git/trees/") == true })
    }
}
