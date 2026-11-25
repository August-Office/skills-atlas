import Foundation

/// A GitHub account's public profile, as `GET /users/{login}` returns it. Encodable too, so the app
/// can keep a copy on disk in GitHub's own shape.
public struct GitHubProfile: Sendable, Hashable, Codable {
    public let login: String
    public let name: String?
    public let bio: String?
    public let company: String?
    public let location: String?
    public let blog: String?
    public let publicRepos: Int?
    public let followers: Int?
    public let avatarURL: URL?
    public let profileURL: URL?
    let type: String?

    public var isOrganization: Bool { type == "Organization" }

    /// The display name when the account set one, otherwise the login.
    public var displayName: String {
        let trimmed = name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? login : trimmed
    }

    /// The account's website, when it set one. GitHub stores it without a scheme as often as with one.
    public var website: URL? {
        guard let blog = blog?.trimmingCharacters(in: .whitespacesAndNewlines), !blog.isEmpty else { return nil }
        let url = URL(string: blog.contains("://") ? blog : "https://" + blog)
        return ["http", "https"].contains(url?.scheme?.lowercased() ?? "") && url?.host != nil ? url : nil
    }

    /// The account's page on github.com. `html_url` comes from the reply or a file on disk, so it's used
    /// only when it is an HTTPS link on github.com itself; otherwise the page is built from the login.
    public var pageURL: URL? {
        if let url = profileURL, url.scheme?.lowercased() == "https", url.host?.lowercased() == "github.com",
           url.user == nil, url.password == nil, url.port == nil {
            return url
        }
        return Self.isValidLogin(login) ? URL(string: "https://github.com/\(login)") : nil
    }

    enum CodingKeys: String, CodingKey {
        case login, name, bio, company, location, blog, followers, type
        case publicRepos = "public_repos"
        case avatarURL = "avatar_url"
        case profileURL = "html_url"
    }

    /// GitHub's avatar host, the only place Atlas loads profile pictures from.
    public static let avatarHost = "avatars.githubusercontent.com"

    /// The profile picture at `size` pixels, or nil unless GitHub pointed at its own avatar host over
    /// HTTPS. The app loads it without a token: the URL is all an avatar request carries.
    public func avatarURL(size: Int) -> URL? {
        guard size > 0, let base = avatarURL, base.scheme?.lowercased() == "https",
              base.host?.lowercased() == Self.avatarHost, base.user == nil, base.password == nil,
              var components = URLComponents(url: base, resolvingAgainstBaseURL: false) else { return nil }
        components.queryItems = (components.queryItems ?? []).filter { $0.name != "s" } + [URLQueryItem(name: "s", value: String(size))]
        return components.url
    }

    /// GitHub logins: letters, digits and single hyphens, up to 39 characters.
    public static func isValidLogin(_ login: String) -> Bool {
        login.wholeMatch(of: /[A-Za-z0-9](?:[A-Za-z0-9-]{0,38})/) != nil
    }
}

extension GitHubClient {
    /// The public profile of a user or organisation. Goes through the same cache, token and rate-limit
    /// handling as every other GitHub request.
    public func profile(_ login: String) async throws -> GitHubProfile {
        guard GitHubProfile.isValidLogin(login) else { throw AtlasError("“\(login)” isn’t a GitHub account name.") }
        let data = try await api(apiBase.appending(path: "users/\(login)"), limit: 256 * 1024,
                                 notFound: "GitHub has no account named \(login).")
        do {
            return try JSONDecoder().decode(GitHubProfile.self, from: data)
        } catch {
            throw AtlasError("GitHub returned a profile Atlas couldn’t read.")
        }
    }
}
