import Foundation
import Testing
@testable import AtlasCore

struct GitHubProfileTests {
    private static let octocat = Data("""
        {"login":"octocat","name":"The Octocat","bio":null,"company":"@github","location":"San Francisco",
         "blog":"github.blog","public_repos":8,"followers":21000,"type":"User",
         "avatar_url":"https://avatars.githubusercontent.com/u/583231?v=4","html_url":"https://github.com/octocat"}
        """.utf8)

    @Test func readsAProfileFromTheUsersEndpoint() async throws {
        let transport = StubTransport { _ in (200, ["ETag": "\"p1\""], Self.octocat) }
        let profile = try await GitHubClient(transport: transport, freshness: 0).profile("octocat")
        #expect(transport.apiRequests.first?.url?.path == "/users/octocat")
        #expect(profile.displayName == "The Octocat")
        #expect(profile.followers == 21000 && profile.publicRepos == 8)
        #expect(profile.website == URL(string: "https://github.blog"))
        #expect(!profile.isOrganization)
    }

    @Test(arguments: ["", "-leading", "has space", "a/b", String(repeating: "a", count: 40)])
    func refusesNamesThatArentGitHubLogins(_ login: String) async {
        let transport = StubTransport { _ in (200, [:], Self.octocat) }
        await #expect(throws: AtlasError.self) { try await GitHubClient(transport: transport).profile(login) }
        #expect(transport.requests.isEmpty)
    }

    @Test func buildsAvatarURLsOnlyForGitHubsAvatarHost() throws {
        let profile = try JSONDecoder().decode(GitHubProfile.self, from: Self.octocat)
        let url = try #require(profile.avatarURL(size: 96))
        #expect(url.host == "avatars.githubusercontent.com" && url.scheme == "https")
        #expect(url.query == "v=4&s=96")
        // The URL is the whole request: no credentials ride along in it.
        #expect(url.user == nil && url.password == nil)
        #expect(profile.avatarURL(size: 0) == nil)

        for elsewhere in ["https://example.com/a.png", "http://avatars.githubusercontent.com/u/1",
                          "https://evil.avatars.githubusercontent.com.example.com/u/1",
                          "https://user:secret@avatars.githubusercontent.com/u/1"] {
            let other = try JSONDecoder().decode(GitHubProfile.self, from: Data(
                #"{"login":"x","avatar_url":"\#(elsewhere)"}"#.utf8))
            #expect(other.avatarURL(size: 96) == nil, "\(elsewhere)")
        }
    }

    @Test func replacesAnExistingSizeParameter() throws {
        let profile = try JSONDecoder().decode(GitHubProfile.self, from: Data(
            #"{"login":"x","avatar_url":"https://avatars.githubusercontent.com/u/1?s=460&v=4"}"#.utf8))
        #expect(profile.avatarURL(size: 112)?.query == "v=4&s=112")
    }

    @Test func survivesAnEncodeDecodeRoundTrip() throws {
        let profile = try JSONDecoder().decode(GitHubProfile.self, from: Self.octocat)
        let copy = try JSONDecoder().decode(GitHubProfile.self, from: JSONEncoder().encode(profile))
        #expect(copy == profile)
    }

    @Test func linksOnlyToGitHubForTheProfilePage() throws {
        let profile = try JSONDecoder().decode(GitHubProfile.self, from: Self.octocat)
        #expect(profile.pageURL == URL(string: "https://github.com/octocat"))

        for elsewhere in ["https://evil.example/octocat", "http://github.com/octocat", "javascript:alert(1)",
                          "https://github.com.example.com/octocat", "https://user:pw@github.com/octocat",
                          "file:///etc/passwd"] {
            let other = try JSONDecoder().decode(GitHubProfile.self, from: Data(
                #"{"login":"octocat","html_url":"\#(elsewhere)"}"#.utf8))
            #expect(other.pageURL == URL(string: "https://github.com/octocat"), "\(elsewhere)")
        }
        let bogus = try JSONDecoder().decode(GitHubProfile.self, from: Data(#"{"login":"a/b","html_url":"https://x.test"}"#.utf8))
        #expect(bogus.pageURL == nil)
    }
}
