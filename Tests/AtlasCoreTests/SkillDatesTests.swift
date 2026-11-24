import Foundation
import Testing
@testable import AtlasCore

struct SkillDatesTests {
    @Test func readsDeclaredDatesOnly() throws {
        func manifest(_ fields: String) throws -> SkillManifest {
            try SkillManifest.read(Data("---\nname: dates\ndescription: Check dates\n\(fields)\n---\nRead.".utf8), fallback: "dates")
        }
        let dates = try manifest("published_at: 2024-02-29\nmetadata:\n  last-updated: 2025-06-08")
        #expect(dates.publishedDate == "2024-02-29")
        #expect(dates.updatedDate == "2025-06-08")
        let invalid = try manifest("created: 2020-01-01\npublished: 2025-02-29\nupdated: yesterday")
        #expect(invalid.publishedDate == nil)
        #expect(invalid.updatedDate == nil)
    }

    @Test func resolvesRootByInstructionContentsWithoutGuessingFromRepositoryName() async throws {
        let text = "---\nname: paint\ndescription: Paint a scene\n---\n"
        let repo = FakeGitHub(["SKILL.md": text, "tools/other/SKILL.md": "Other"])
        let transport = StubTransport { repo.reply($0) }
        let file = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        try Data(text.utf8).write(to: file)
        let source = SkillHistorySource(reference: GitHubReference("octo/skills")!, pathKnown: false, name: "paint", file: file)
        let history = try await source.history(using: GitHubClient(transport: transport))
        #expect(history.url == URL(string: "https://github.com/octo/skills"))
        #expect(history.updated != nil)
        #expect(history.instructionsOnly)
        for request in transport.requests where request.url?.path.hasSuffix("/commits") == true {
            let query = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems
            #expect(query?.first(where: { $0.name == "path" })?.value == "SKILL.md")
        }
    }

    @Test func refreshesOldCachedHistoryThatDidNotRecordPagination() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let repo = FakeGitHub(["SKILL.md": "Test"])
        let transport = StubTransport { request in
            let reply = repo.reply(request)
            return (reply.status, ["ETag": "sample"], reply.body)
        }
        let target = GitHubReference("octo/skills")!
        let first = GitHubClient(transport: transport, cacheDirectory: directory)
        #expect(try await first.firstInstructionCommit(target)?.date != nil)
        let cacheFile = try #require(FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil).first)
        var legacy = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: cacheFile)) as? [String: Any])
        legacy["lastPage"] = nil
        try JSONSerialization.data(withJSONObject: legacy).write(to: cacheFile)
        let second = GitHubClient(transport: transport, cacheDirectory: directory)
        #expect(try await second.firstInstructionCommit(target)?.date != nil)
        #expect(transport.requests.count == 2)
        #expect(transport.requests.last?.value(forHTTPHeaderField: "If-None-Match") == nil)
    }

    @Test func readsInstructionHistoryAndLatestPackageChangeAtTheRecordedRef() async throws {
        let transport = StubTransport { request in
            let query = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
            func item(_ name: String) -> String? { query.first { $0.name == name }?.value }
            guard item("sha") == "feature", request.url?.host == "api.github.com" else { return (400, [:], Data()) }
            var headers: [String: String] = [:]
            let date: String
            if item("path") == "skills/pdf/SKILL.md", item("page") == "1" {
                headers["Link"] = #"<https://api.github.com/repos/octo/skills/commits?page=4>; rel="last""#
                date = "2025-01-01"
            } else if item("path") == "skills/pdf/SKILL.md", item("page") == "4" {
                date = "2020-01-01"
            } else if item("path") == "skills/pdf", item("page") == nil {
                date = "2026-06-01"
            } else { return (400, [:], Data()) }
            let data = Data("[{\"sha\":\"sample\",\"commit\":{\"committer\":{\"date\":\"\(date)T12:00:00Z\"}}}]".utf8)
            return (200, headers, data)
        }
        let source = SkillHistorySource(reference: GitHubReference(owner: "octo", repo: "skills", ref: "feature", path: "skills/pdf")!,
                                        pathKnown: true, name: "pdf")
        let history = try await source.history(using: GitHubClient(transport: transport))
        #expect(history.added == (try Date("2020-01-01T12:00:00Z", strategy: .iso8601)))
        #expect(history.updated == (try Date("2026-06-01T12:00:00Z", strategy: .iso8601)))
        #expect(transport.requests.count == 3)
    }
}
