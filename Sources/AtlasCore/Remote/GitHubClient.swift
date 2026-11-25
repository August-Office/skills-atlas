import CryptoKit
import Foundation

/// GitHub's REST quota as of the last response.
public struct GitHubRateLimit: Hashable, Sendable {
    public let limit: Int
    public let remaining: Int
    public let reset: Date
    public let resource: String?

    init?(_ response: HTTPURLResponse) {
        guard let limit = response.value(forHTTPHeaderField: "x-ratelimit-limit").flatMap(Int.init),
              let remaining = response.value(forHTTPHeaderField: "x-ratelimit-remaining").flatMap(Int.init),
              let reset = response.value(forHTTPHeaderField: "x-ratelimit-reset").flatMap(TimeInterval.init)
        else { return nil }
        self.limit = limit
        self.remaining = remaining
        self.reset = Date(timeIntervalSince1970: reset)
        resource = response.value(forHTTPHeaderField: "x-ratelimit-resource")
    }

    public init(limit: Int, remaining: Int, reset: Date, resource: String? = nil) {
        self.limit = limit
        self.remaining = remaining
        self.reset = reset
        self.resource = resource
    }
}

/// GitHub refused a request because the hourly quota is used up.
public struct GitHubRateLimitError: LocalizedError, Sendable {
    public let rateLimit: GitHubRateLimit?
    public let retryAfter: TimeInterval?
    public let authenticated: Bool

    public var errorDescription: String? {
        var text = "GitHub’s request limit is used up"
        if let rateLimit { text += " (\(rateLimit.remaining) of \(rateLimit.limit) left)" }
        if let reset = rateLimit?.reset {
            text += ". It resets at \(reset.formatted(date: .omitted, time: .shortened))."
        } else if let retryAfter {
            text += ". Try again in \(Int(retryAfter.rounded(.up))) seconds."
        } else {
            text += ". Try again later."
        }
        if !authenticated { text += " Adding a GitHub token in Updates raises the limit from 60 to 5,000 requests an hour." }
        return text
    }
}

/// Supplies an optional GitHub token. Atlas stores it in the Keychain only.
public protocol GitHubTokenProvider: Sendable {
    func token() -> String?
}

public struct NoGitHubToken: GitHubTokenProvider {
    public init() {}
    public func token() -> String? { nil }
}

/// A Git tree listing from `GET /repos/{owner}/{repo}/git/trees/{ref}?recursive=1`.
public struct GitTree: Sendable, Decodable {
    public struct Entry: Sendable, Decodable, Hashable {
        public let path: String
        public let mode: String
        /// `blob`, `tree` or `commit` (a submodule).
        public let type: String
        public let sha: String
        public let size: Int64?
    }

    public let sha: String
    public let truncated: Bool
    public let tree: [Entry]

    /// Tree SHA of `folder` (`""` is the root).
    public func sha(of folder: String) -> String? {
        folder.isEmpty ? sha : tree.first { $0.type == "tree" && $0.path == folder }?.sha
    }

    /// Entries strictly inside `folder`, with paths relative to it.
    public func entries(in folder: String) -> [Entry] {
        let prefix = folder.isEmpty ? "" : folder + "/"
        return tree.compactMap { entry in
            guard entry.path.hasPrefix(prefix), entry.path.count > prefix.count else { return nil }
            return Entry(path: String(entry.path.dropFirst(prefix.count)), mode: entry.mode, type: entry.type,
                         sha: entry.sha, size: entry.size)
        }
    }
}

/// Unauthenticated-first GitHub access with ETag caching and quota tracking.
///
/// Endpoints (all documented by GitHub):
/// - `GET /repos/{owner}/{repo}/git/trees/{ref}?recursive=1`: one call lists a whole repository.
/// - `GET /repos/{owner}/{repo}/commits?sha=&path=&per_page=1`: last commit for a folder.
/// - `https://raw.githubusercontent.com/{owner}/{repo}/{commit}/{path}`: file contents; not counted
///   against the REST quota, but GitHub applies unpublished limits to anonymous downloads.
///
/// Responses with an ETag are cached in memory and, when `cacheDirectory` is set, on disk. Repeat
/// requests send `If-None-Match`; a 304 reuses the cached body. GitHub only exempts 304s from the
/// quota for authenticated requests, so identical requests within `freshness` aren't sent at all.
public actor GitHubClient {
    let transport: any HTTPTransport
    let tokens: any GitHubTokenProvider
    let cacheDirectory: URL?
    let freshness: TimeInterval
    let apiBase: URL
    let rawBase: URL
    private var cache: [String: CachedResponse] = [:]
    public private(set) var rateLimit: GitHubRateLimit?

    struct CachedResponse: Codable {
        let etag: String
        let body: Data
        var fetchedAt: Date
        var lastPage: Int?
    }

    public init(
        transport: any HTTPTransport = URLSessionTransport(),
        tokens: any GitHubTokenProvider = NoGitHubToken(),
        cacheDirectory: URL? = nil,
        freshness: TimeInterval = 120,
        apiBase: URL = URL(string: "https://api.github.com")!,
        rawBase: URL = URL(string: "https://raw.githubusercontent.com")!
    ) {
        self.transport = transport
        self.tokens = tokens
        self.cacheDirectory = cacheDirectory
        self.freshness = freshness
        self.apiBase = apiBase
        self.rawBase = rawBase
    }

    public func tree(_ reference: GitHubReference) async throws -> GitTree {
        let url = apiBase.appending(path: "repos/\(reference.owner)/\(reference.repo)/git/trees/\(reference.ref ?? "HEAD")")
            .appending(queryItems: [URLQueryItem(name: "recursive", value: "1")])
        let data = try await api(url, limit: 16 * 1024 * 1024, notFound: "GitHub can’t find \(reference.owner)/\(reference.repo)\(reference.ref.map { " at “\($0)”" } ?? ""). Check the link; Atlas reads public repositories only.")
        do {
            return try JSONDecoder().decode(GitTree.self, from: data)
        } catch {
            throw AtlasError("GitHub returned a repository listing Atlas couldn’t read.")
        }
    }

    public struct Commit: Sendable, Hashable {
        public let sha: String
        public let date: Date?
    }

    /// The most recent commit at `reference.ref` that touched `path`.
    public func lastCommit(_ reference: GitHubReference, path: String) async throws -> Commit? {
        var items = [URLQueryItem(name: "per_page", value: "1")]
        if let ref = reference.ref { items.append(URLQueryItem(name: "sha", value: ref)) }
        if !path.isEmpty { items.append(URLQueryItem(name: "path", value: path)) }
        let url = apiBase.appending(path: "repos/\(reference.owner)/\(reference.repo)/commits").appending(queryItems: items)
        let data = try await api(url, limit: 2 * 1024 * 1024, notFound: "GitHub can’t find this repository or ref.")
        return try Self.decodeCommit(data)
    }

    private static func decodeCommit(_ data: Data) throws -> Commit? {
        struct Item: Decodable {
            struct Details: Decodable {
                struct Person: Decodable { let date: String? }
                let committer: Person?
            }
            let sha: String
            let commit: Details?
        }
        guard let item = try JSONDecoder().decode([Item].self, from: data).first else { return nil }
        let date = item.commit?.committer?.date.flatMap { try? Date($0, strategy: .iso8601) }
        return Commit(sha: item.sha, date: date)
    }

    /// The oldest commit for the current instruction path. GitHub history can start again after a rename.
    public func firstInstructionCommit(_ reference: GitHubReference) async throws -> Commit? {
        let file = reference.path.isEmpty ? "SKILL.md" : reference.path + "/SKILL.md"
        var items = [URLQueryItem(name: "per_page", value: "1"), URLQueryItem(name: "path", value: file)]
        if let ref = reference.ref { items.append(URLQueryItem(name: "sha", value: ref)) }
        let base = apiBase.appending(path: "repos/\(reference.owner)/\(reference.repo)/commits")
        func page(_ number: Int) -> URL { base.appending(queryItems: items + [URLQueryItem(name: "page", value: String(number))]) }
        let first = try await apiResponse(page(1), limit: 2 * 1024 * 1024, notFound: "GitHub couldn’t find the skill’s history.", requirePageInfo: true)
        guard let lastPage = first.lastPage else { return nil }
        let body = lastPage == 1 ? first.body : try await api(page(lastPage), limit: 2 * 1024 * 1024, notFound: "GitHub couldn’t find the skill’s history.")
        return try Self.decodeCommit(body)
    }

    /// One file from raw.githubusercontent.com. Pass a commit SHA as `ref` so the content is immutable.
    public func raw(_ reference: GitHubReference, ref: String, path: String, limit: Int) async throws -> Data {
        let url = rawBase.appending(path: "\(reference.owner)/\(reference.repo)/\(ref)/\(path)")
        var request = URLRequest(url: url)
        request.setValue(atlasUserAgent, forHTTPHeaderField: "User-Agent")
        let (data, response) = try await transport.send(request, limit: limit)
        switch response.statusCode {
        case 200: return data
        case 404: throw AtlasError("GitHub can’t find \(path) in \(reference.owner)/\(reference.repo).")
        case 403, 429:
            throw GitHubRateLimitError(rateLimit: nil, retryAfter: retryAfter(response), authenticated: false)
        default: throw AtlasError("GitHub is unavailable right now (HTTP \(response.statusCode)).")
        }
    }

    // MARK: - REST

    func api(_ url: URL, limit: Int, notFound: String) async throws -> Data {
        try await apiResponse(url, limit: limit, notFound: notFound).body
    }

    private func apiResponse(_ url: URL, limit: Int, notFound: String, requirePageInfo: Bool = false) async throws -> CachedResponse {
        let key = url.absoluteString
        if cache[key] == nil, let stored = loadCached(key) { cache[key] = stored }
        let reusable = cache[key].flatMap { !requirePageInfo || $0.lastPage != nil ? $0 : nil }
        if let cached = reusable, Date().timeIntervalSince(cached.fetchedAt) < freshness {
            return cached
        }

        var request = URLRequest(url: url)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
        request.setValue(atlasUserAgent, forHTTPHeaderField: "User-Agent")
        // The token only ever goes to api.github.com over HTTPS, whatever base URL the client was given.
        let token = Self.sendsToken(to: url) ? tokens.token() : nil
        if let token { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        if let etag = reusable?.etag, !etag.isEmpty { request.setValue(etag, forHTTPHeaderField: "If-None-Match") }

        let (data, response) = try await transport.send(request, limit: limit)
        if let limit = GitHubRateLimit(response) { rateLimit = limit }
        switch response.statusCode {
        case 200:
            let etag = response.value(forHTTPHeaderField: "ETag") ?? ""
            let link = response.value(forHTTPHeaderField: "Link")
            let entry = CachedResponse(etag: etag, body: data, fetchedAt: Date(), lastPage: Self.lastPage(in: link))
            if !etag.isEmpty {
                cache[key] = entry
                storeCached(entry, key: key)
            }
            return entry
        case 304:
            guard var cached = reusable else { throw AtlasError("GitHub returned an unexpected reply. Try again.") }
            cached.fetchedAt = Date()
            cache[key] = cached
            return cached
        case 403, 429:
            let limited = rateLimit?.remaining == 0 || response.statusCode == 429 || retryAfter(response) != nil
            if limited {
                throw GitHubRateLimitError(rateLimit: GitHubRateLimit(response), retryAfter: retryAfter(response),
                                           authenticated: token != nil)
            }
            throw AtlasError("GitHub refused the request (HTTP 403). The repository may be private or blocked.")
        case 401:
            throw AtlasError("GitHub rejected the saved token. Replace or remove it in Updates.")
        case 404:
            throw AtlasError(notFound)
        default:
            throw AtlasError("GitHub is unavailable right now (HTTP \(response.statusCode)).")
        }
    }

    static func sendsToken(to url: URL) -> Bool {
        url.scheme?.lowercased() == "https" && url.host?.lowercased() == "api.github.com" && url.port == nil && url.user == nil
    }

    private static func lastPage(in header: String?) -> Int? {
        guard let header else { return 1 }
        for part in header.split(separator: ",") where part.contains("rel=\"last\"") {
            guard let start = part.firstIndex(of: "<"), let end = part.firstIndex(of: ">"), start < end,
                  let url = URLComponents(string: String(part[part.index(after: start)..<end])),
                  let value = url.queryItems?.first(where: { $0.name == "page" })?.value,
                  let number = Int(value), number > 0 else { return nil }
            return number
        }
        return nil
    }

    private func retryAfter(_ response: HTTPURLResponse) -> TimeInterval? {
        response.value(forHTTPHeaderField: "retry-after").flatMap(TimeInterval.init)
    }

    private func cacheFile(_ key: String) -> URL? {
        cacheDirectory?.appending(path: SHA256.hash(data: Data(key.utf8)).hex + ".json")
    }

    private func loadCached(_ key: String) -> CachedResponse? {
        guard let file = cacheFile(key), let data = readSmallFile(file, limit: 24 * 1024 * 1024) else { return nil }
        return try? JSONDecoder().decode(CachedResponse.self, from: data)
    }

    private func storeCached(_ entry: CachedResponse, key: String) {
        guard let file = cacheFile(key), let directory = cacheDirectory else { return }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? JSONEncoder().encode(entry).write(to: file, options: .atomic)
    }
}
