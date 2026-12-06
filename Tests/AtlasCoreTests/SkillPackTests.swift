import Foundation
import Testing
@testable import AtlasCore

/// A skills.sh pack served through `StubTransport`, keyed by absolute URL. Anything else is a 404.
private func pack(_ files: [String: Data]) -> StubTransport {
    StubTransport { request in
        if let body = files[request.url!.absoluteString] { return (200, [:], body) }
        return (404, [:], Data())
    }
}

private let packID = "abc"
private let packIndex = "https://skills.sh/p/abc/.well-known/skills/index.json"
private let treeHash = String(repeating: "a", count: 64)

/// A legacy-layout index with one skill, which may carry a `source` pointer.
private func packIndexData(source: Any? = nil, name: String? = nil) -> Data {
    var entry: [String: Any] = ["name": "stageshow", "description": "Faux product UI", "files": ["SKILL.md"]]
    if let source { entry["source"] = source }
    var index: [String: Any] = ["skills": [entry]]
    if let name { index["name"] = name }
    return try! JSONSerialization.data(withJSONObject: index)
}

private func validSource(repo: String = "octo/skills", skill: String = "stageshow", treeHash: String = treeHash) -> [String: Any] {
    ["repo": repo, "skill": skill, "treeHash": treeHash]
}

private func listPack(_ index: Data, address: String = "https://skills.sh/p/abc") async throws -> (RemoteListing, StubTransport) {
    let transport = pack([packIndex: index])
    let source = try WellKnownSource(address: address, transport: transport)
    return (try await source.list(), transport)
}

struct SkillPackRoutingTests {
    @Test func packLinksRouteToWebsites() throws {
        for text in ["https://skills.sh/p/abc", "https://skills.sh/p/abc/", "https://skills.sh/p/abc?ref=x",
                     "https://skills.sh/p/abc/#top", "https://www.skills.sh/p/abc"] {
            #expect(WellKnownSource.matches(text), "\(text)")
            #expect(try SourceAddress(text) == .website(text), "\(text)")
        }
        #expect(try SkillsCLICommand("npx skills add https://skills.sh/p/abc").source == .website("https://skills.sh/p/abc"))
    }

    @Test func normalSkillsShLinksAreUnchanged() throws {
        for text in ["https://skills.sh/owner/repo/skill", "https://skills.sh/p", "https://skills.sh/p/a/b",
                     "https://skills.sh/p/.."] {
            #expect(!WellKnownSource.matches(text), "\(text)")
        }
        #expect(try SourceAddress("https://skills.sh/owner/repo/skill") == .git("https://skills.sh/owner/repo/skill"))
    }

    @Test func packsKeepTheirIdAndDisplayName() throws {
        let source = try WellKnownSource(address: "https://skills.sh/p/abc/")
        #expect(source.packID == "abc")
        #expect(source.displayName == "skills.sh/p/abc")
        #expect(try WellKnownSource(address: "https://example.com").packID == nil)
    }
}

struct SkillPackListingTests {
    @Test func indexIsReadFromTheLegacyLayoutUnderThePack() async throws {
        let (listing, transport) = try await listPack(packIndexData())
        #expect(transport.requests.map { $0.url!.absoluteString } == [packIndex])
        #expect(listing.skills.count == 1)
        guard case .wellKnown(let artifact) = listing.skills[0].origin else {
            Issue.record("expected a website skill")
            return
        }
        // Files are read from the pack's own folder, not the site root.
        #expect(artifact.url.absoluteString == "https://skills.sh/p/abc/.well-known/skills/stageshow/")
        #expect(artifact.origin == "https://skills.sh/p/abc/.well-known/skills/index.json#stageshow")
    }

    @Test func rootRelativeEntriesStayInsideThePack() async throws {
        let index = try JSONSerialization.data(withJSONObject: ["skills": [[
            "name": "stageshow", "description": "d", "files": ["SKILL.md"]
        ]]])
        let (listing, _) = try await listPack(index)
        guard case .wellKnown(let artifact) = listing.skills[0].origin else {
            Issue.record("expected a website skill")
            return
        }
        #expect(artifact.url.path.hasPrefix("/p/abc/"))
    }

    @Test func packIndexNameBecomesTitle() async throws {
        let (named, _) = try await listPack(packIndexData(name: "Stage Pack"))
        #expect(named.title == "Stage Pack")
        let (unnamed, _) = try await listPack(packIndexData())
        #expect(unnamed.title == nil)
    }

    @Test func validPointerGroupsWithTheOriginalRepo() async throws {
        let (listing, transport) = try await listPack(packIndexData(source: validSource()))
        let skill = try #require(listing.skills.first)
        #expect(skill.provenanceKey == "github.com/octo/skills")
        #expect(skill.provenance.repository == "https://github.com/octo/skills")
        // Only the pack is contacted. The installed files are the pack's own.
        #expect(transport.requests.allSatisfy { $0.url?.host == "skills.sh" })
        guard case .wellKnown(let artifact) = skill.origin else {
            Issue.record("expected a website skill")
            return
        }
        #expect(artifact.url.absoluteString == "https://skills.sh/p/abc/.well-known/skills/stageshow/")
    }

    @Test func invalidPointersAreIgnored() async throws {
        let invalid: [[String: Any]] = [
            ["repo": "https://evil.example/repo", "skill": "x", "treeHash": treeHash],
            ["repo": "../etc/passwd", "skill": "x", "treeHash": treeHash],
            ["repo": "owner/repo/extra", "skill": "x", "treeHash": treeHash],
            ["repo": "owner/..", "skill": "x", "treeHash": treeHash],
            ["repo": "owner/.", "skill": "x", "treeHash": treeHash],
            ["repo": "-flag/repo", "skill": "x", "treeHash": treeHash],
            ["repo": "owner", "skill": "x", "treeHash": treeHash],
            ["repo": "owner/repo", "skill": "../x", "treeHash": treeHash],
            ["repo": "owner/repo", "skill": "a/b", "treeHash": treeHash],
            ["repo": "owner/repo", "skill": "stageshow"],
            ["repo": "owner/repo", "skill": "stageshow", "treeHash": "abc"],
            ["repo": "owner/repo", "skill": "stageshow", "treeHash": String(repeating: "A", count: 64)],
            ["repo": 5, "skill": "stageshow", "treeHash": treeHash],
            ["repo": "owner/repo"],
        ]
        for source in invalid {
            let (listing, _) = try await listPack(packIndexData(source: source))
            let skill = try #require(listing.skills.first, "\(source)")
            #expect(listing.skills.count == 1, "\(source)")
            #expect(skill.provenanceKey == "skills.sh", "\(source)")
            #expect(!listing.warnings.contains { $0.hasPrefix("Skipped") }, "\(source)")
        }
    }

    /// The index URL inside a pack is the origin Atlas records for it, so opening it keeps the pack.
    @Test func anIndexLinkInsideThePackKeepsThePack() async throws {
        let source = try WellKnownSource(address: packIndex)
        #expect(source.packID == packID && source.displayName == "skills.sh/p/abc")
        #expect(try WellKnownSource(address: "https://skills.sh/p/abc/.well-known/").packID == packID)
        #expect(try WellKnownSource(address: "https://skills.sh/x/.well-known/skills/index.json").packID == nil)

        let index = try JSONSerialization.data(withJSONObject: ["skills": [[
            "name": "stageshow", "description": "d", "type": "skill-md", "url": "/stageshow/SKILL.md",
            "digest": "sha256:" + treeHash, "source": validSource(),
        ]]])
        let (listing, _) = try await listPack(index, address: packIndex)
        let skill = try #require(listing.skills.first)
        #expect(skill.provenanceKey == "github.com/octo/skills")
        guard case .wellKnown(let artifact) = skill.origin else {
            Issue.record("expected a website skill")
            return
        }
        #expect(artifact.url.absoluteString == "https://skills.sh/p/abc/stageshow/SKILL.md")
    }

    /// A pointer install records the GitHub repository, which publishes no website index: GitHub checks it.
    @Test func aPointerInstallIsNotCheckedAsAWebsite() {
        #expect(Library.wellKnownAddress(origin: "https://github.com/octo/skills#stageshow", site: "https://github.com/octo/skills") == nil)
        #expect(Library.wellKnownAddress(origin: packIndex + "#stageshow", site: "https://skills.sh/p/abc") == packIndex)
        #expect(Library.wellKnownAddress(origin: nil, site: "https://example.com") == "https://example.com")
    }

    @Test func missingPointerInstallsThePacksCopy() async throws {
        let (listing, _) = try await listPack(packIndexData())
        #expect(listing.skills.count == 1)
        #expect(listing.skills[0].provenanceKey == "skills.sh")
    }
}
