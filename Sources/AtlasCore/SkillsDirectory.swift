import Foundation

public struct DirectorySkill: Decodable, Identifiable, Sendable {
    public let id: String
    public let name: String
    public let source: String
    public let installs: Int?

    public init?(page: URL) {
        guard let components = URLComponents(url: page, resolvingAgainstBaseURL: false),
              components.scheme?.lowercased() == "https",
              let host = components.host?.lowercased(), SkillsDirectory.hosts.contains(host),
              components.user == nil, components.password == nil, components.port == nil
        else { return nil }
        let path = components.percentEncodedPath.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let parts = path.components(separatedBy: "/")
        // A two-part GitHub path is a repository page. Well-known skills use a domain and slug.
        guard (2...3).contains(parts.count), parts.count == 3 || parts[0].contains("."),
              let slug = parts.last else { return nil }
        self.init(source: parts.dropLast().joined(separator: "/"), slug: slug)
    }

    init?(source: String, slug: String) {
        let parts = source.components(separatedBy: "/") + [slug]
        guard Self.validRoute(parts) else { return nil }
        id = parts.joined(separator: "/")
        name = slug
        self.source = source
        installs = nil
    }

    public var page: URL? {
        route.map { SkillsDirectory.baseURL.appending(path: $0.joined(separator: "/")) }
    }

    public var canDownload: Bool { route?.count == 3 }

    var route: [String]? {
        let parts = id.components(separatedBy: "/")
        guard Self.validRoute(parts), parts.dropLast().joined(separator: "/") == source
        else { return nil }
        return parts
    }

    private static func validRoute(_ parts: [String]) -> Bool {
        (2...3).contains(parts.count) && parts.allSatisfy { part in
            // 1 to 128 of A-Z a-z 0-9 _ . -, checked as bytes: a scan asks this for every copy.
            part != "." && part != ".." && (1...128).contains(part.utf8.count) && part.utf8.allSatisfy { byte in
                (0x30...0x39).contains(byte) || (0x41...0x5A).contains(byte) || (0x61...0x7A).contains(byte)
                    || byte == 0x5F || byte == 0x2E || byte == 0x2D
            }
        }
    }
}

public enum SkillsDirectory {
    static let baseURL = URL(string: "https://skills.sh")!
    static let hosts: Set<String> = ["skills.sh", "www.skills.sh"]

    private struct SearchResults: Decodable {
        let skills: [DirectorySkill]
    }

    public static func search(_ query: String) async throws -> [DirectorySkill] {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (2...160).contains(query.count) else {
            throw AtlasError("Enter between 2 and 160 characters to search Skills.sh.")
        }
        var url = URLComponents(url: baseURL.appending(path: "api/search"), resolvingAgainstBaseURL: false)!
        url.queryItems = [URLQueryItem(name: "q", value: query), URLQueryItem(name: "limit", value: "30")]
        let data = try await fetch(url.url!, limit: 1_048_576)
        let response = try JSONDecoder().decode(SearchResults.self, from: data)
        var seen = Set<String>()
        return response.skills.filter { $0.route != nil && seen.insert($0.id).inserted }.prefix(30).map { $0 }
    }

    public static func download(_ skill: DirectorySkill) async throws -> DirectoryPackage {
        guard let route = skill.route, route.count == 3, let page = skill.page else {
            throw AtlasError("Open this skill on Skills.sh for download options.")
        }
        let url = baseURL.appending(path: "api/download/" + route.joined(separator: "/"))
        let data = try await fetch(url, limit: 32 * 1024 * 1024)
        return try DirectoryPackage(data: data, page: page, fallbackName: skill.name)
    }

    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 15
        configuration.timeoutIntervalForResource = 35
        return URLSession(configuration: configuration, delegate: Redirects(), delegateQueue: nil)
    }()

    private final class Redirects: NSObject, URLSessionTaskDelegate, Sendable {
        func urlSession(
            _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
            newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void
        ) {
            let url = request.url
            completionHandler(url?.scheme == "https" && hosts.contains(url?.host ?? "") ? request : nil)
        }
    }

    private static func fetch(_ url: URL, limit: Int) async throws -> Data {
        try FixtureMode.requireNetwork()
        var request = URLRequest(url: url)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (bytes, response) = try await session.bytes(for: request)
        guard let response = response as? HTTPURLResponse else {
            throw AtlasError("Atlas couldn’t read the reply from Skills.sh. Try again.")
        }
        switch response.statusCode {
        case 200: break
        case 404: throw AtlasError("Skills.sh doesn’t have a download for this copy.")
        case 429: throw AtlasError("Skills.sh received too many requests. Try again shortly.")
        default: throw AtlasError("Skills.sh is unavailable right now (HTTP \(response.statusCode)).")
        }
        let sizeError = AtlasError("The response from Skills.sh is too large.")
        guard response.expectedContentLength <= Int64(limit) else { throw sizeError }
        var data = Data()
        data.reserveCapacity(Int(max(response.expectedContentLength, 0)))
        for try await byte in bytes {
            guard data.count < limit else { throw sizeError }
            data.append(byte)
        }
        try Task.checkCancellation()
        return data
    }
}

public struct DirectoryPackage: Sendable {
    public let page: URL
    public let manifest: SkillManifest
    public let instructions: SkillInstructions
    /// The skills.sh content hash (same algorithm as the `skills` CLI's `computedHash`), when sent.
    public let hash: String?
    /// Downloaded packages hold text files only, so every entry is a regular, non-executable file.
    public var entries: [PackageEntry] {
        files.map { PackageEntry(path: $0.path, kind: .file, size: Int64($0.contents.utf8.count), isExecutable: false, linkTarget: nil) }
    }
    private let files: [File]

    private struct File: Decodable, Sendable {
        let path: String
        let contents: String
    }

    private struct Download: Decodable {
        let files: [File]
        let hash: String?
    }

    init(data: Data, page: URL, fallbackName: String) throws {
        let download = try JSONDecoder().decode(Download.self, from: data)
        let files = download.files.sorted { $0.path < $1.path }
        guard files.count <= 10_000 else { throw AtlasError("The skill contains too many files.") }
        var paths = Set<String>()
        for file in files {
            let parts = file.path.split(separator: "/", omittingEmptySubsequences: false)
            guard !file.path.isEmpty, !file.path.utf8.contains(0), file.path.utf8.count <= 1024,
                  parts.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." && $0.lowercased() != ".git" }),
                  paths.insert(Self.normalized(file.path)).inserted
            else { throw AtlasError("The downloaded skill contains an invalid or duplicate file path.") }
        }
        for file in files {
            var parent = ""
            for part in file.path.split(separator: "/").dropLast() {
                parent = parent.isEmpty ? String(part) : parent + "/" + part
                guard !paths.contains(Self.normalized(parent)) else {
                    throw AtlasError("A downloaded skill path is both a file and a folder.")
                }
            }
        }
        guard let body = files.first(where: { $0.path == "SKILL.md" })?.contents, body.utf8.count <= PackageFileReader.manifestLimit else {
            throw AtlasError("The skill download needs a SKILL.md under 2 MB.")
        }
        let document = Data(body.utf8)
        self.page = page
        self.files = files
        hash = download.hash.flatMap { $0.wholeMatch(of: /[0-9a-f]{64}/) == nil ? nil : $0 }
        manifest = try SkillManifest.read(document, fallback: fallbackName)
        instructions = try SkillInstructions.read(document)
    }

    func write(to folder: URL) throws {
        let manager = FileManager.default
        try manager.createDirectory(at: folder, withIntermediateDirectories: false)
        for file in files {
            let target = folder.appending(path: file.path)
            try manager.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(file.contents.utf8).write(to: target, options: .withoutOverwriting)
        }
    }

    private static func normalized(_ path: String) -> String {
        path.precomposedStringWithCanonicalMapping.lowercased()
    }
}
