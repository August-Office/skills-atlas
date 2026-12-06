import Foundation

/// Where one skill from a website's discovery index lives.
public struct WellKnownArtifact: Sendable, Hashable {
    enum Kind: Sendable, Hashable {
        /// A single SKILL.md.
        case skillFile(digest: String)
        /// A `.zip` or `.tar.gz` with SKILL.md at its root.
        case archive(digest: String)
        /// The older v0.1 layout: files listed by path, relative to `url`, with no checksums.
        case files([String])
    }

    let kind: Kind
    /// The SKILL.md, the archive, or for `.files` the folder the files sit in.
    let url: URL
    /// `<index URL>#<name>`, using the index URL Atlas asked for rather than wherever it was
    /// redirected. Stored in the receipt, and the source of the provenance key. A skill whose pack
    /// pointer names its original GitHub repo uses `https://github.com/owner/repo#<name>` instead.
    let origin: String

    /// `sha256:<64 hex>`, or nil for the v0.1 layout.
    var digest: String? {
        switch kind {
        case .skillFile(let digest), .archive(let digest): digest
        case .files: nil
        }
    }
}

/// Skills a website publishes at `/.well-known/agent-skills/index.json`, following the Agent Skills
/// Discovery RFC v0.2.0 (github.com/cloudflare/agent-skills-discovery-rfc).
///
/// Listing costs one request, since the index already names and describes every skill. Staging
/// downloads one artifact, a SKILL.md or an archive, and refuses it unless its SHA-256 matches the
/// digest in the index. Sites still on the v0.1 layout (`/.well-known/skills/`, a file list without
/// digests) are read too, with a warning that Atlas can't check the files.
public struct WellKnownSource: SkillSource {
    static let indexPath = "/.well-known/agent-skills/index.json"
    static let legacyIndexPath = "/.well-known/skills/index.json"
    static let schema = "https://schemas.agentskills.io/discovery/0.2.0/schema.json"
    static let indexLimit = 1_000_000
    static let skillFileLimit = 2_000_000
    /// No credentials are ever sent, and the index can already name any host, so redirects may go to
    /// any HTTPS host. One shared session, so listing a site doesn't create another.
    public static let sharedTransport = URLSessionTransport(redirects: .anyHTTPS)

    /// `https://host[:port]`.
    public let site: URL
    /// `/p/<id>` for a skills.sh skill pack, whose files sit under that path. Empty for a site root.
    let basePath: String
    /// The index the person pasted, if they named one. Otherwise Atlas tries the standard path, then the v0.1 one.
    let explicitIndex: URL?
    let transport: any HTTPTransport

    public init(address: String, transport: any HTTPTransport = WellKnownSource.sharedTransport) throws {
        guard let url = Self.url(address), let host = url.host()?.lowercased() else {
            throw AtlasError("Enter a website that starts with https://, such as https://example.com.")
        }
        var site = URLComponents()
        site.scheme = "https"
        site.host = host
        site.port = url.port
        self.site = site.url!
        basePath = Self.packPath(url) ?? ""
        // A link to /.well-known/ itself (a pack's included) names no index, so Atlas looks in the usual places.
        if url.path.contains("/.well-known/"), url.path != basePath + "/.well-known/" {
            explicitIndex = url.path.hasSuffix(".json") ? url : url.appending(path: "index.json")
        } else {
            explicitIndex = nil
        }
        self.transport = transport
    }

    /// True for a site address (`example.com`, `https://example.com`) or a link to a discovery index.
    /// Other paths are left to the git source, since `https://host/owner/repo` is usually a repository.
    public static func matches(_ text: String) -> Bool {
        guard let url = url(text) else { return false }
        return url.path.isEmpty || url.path == "/" || url.path.contains("/.well-known") || packPath(url) != nil
    }

    /// `/p/<id>` for a skills.sh pack link, with or without a trailing slash, or for an index inside the
    /// pack (`/p/<id>/.well-known/…`, the origin Atlas records). Nil for any other path.
    static func packPath(_ url: URL) -> String? {
        guard let host = url.host()?.lowercased(), SkillsDirectory.hosts.contains(host) else { return nil }
        let parts = url.path.split(separator: "/")
        guard parts.count == 2 || (parts.count > 2 && parts[2] == ".well-known"), parts[0] == "p",
              let id = parts.dropFirst().first.map(String.init),
              id != ".", id != "..", id.wholeMatch(of: /[A-Za-z0-9._-]+/) != nil
        else { return nil }
        return "/p/" + id
    }

    /// An HTTPS URL with a dotted host and no credentials. A bare host gets `https://`.
    static func url(_ text: String) -> URL? {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !text.contains(where: \.isWhitespace) else { return nil }
        guard var components = URLComponents(string: text.contains("://") ? text : "https://" + text),
              components.scheme?.lowercased() == "https", let host = components.host, host.contains("."),
              components.user == nil, components.password == nil
        else { return nil }
        components.fragment = nil
        return components.url
    }

    /// The host, with the port when there is one: two ports are two different sites. A pack adds its path.
    public var displayName: String {
        let host = Provenance.siteKey(site) ?? site.absoluteString
        return host + basePath
    }

    /// The `<id>` of a skills.sh pack, or nil for a site.
    public var packID: String? { basePath.isEmpty ? nil : String(basePath.dropFirst("/p/".count)) }

    // MARK: Listing

    public func list() async throws -> RemoteListing {
        let (data, requested, served) = try await fetchIndex()
        let index: Index
        // The pack's own name, when its index has a usable one. Read apart from Index so a bad name costs nothing else.
        let title = (try? JSONDecoder().decode(IndexTitle.self, from: data))?.name
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.flatMap { $0.isEmpty ? nil : $0 }
        do { index = try JSONDecoder().decode(Index.self, from: data) } catch {
            throw AtlasError("\(displayName) publishes a skills index Atlas can’t read.")
        }
        if let schema = index.schema, schema != Self.schema {
            throw AtlasError("\(displayName) uses a skills index format this version of Atlas doesn’t know (\(schema)).")
        }

        var skills: [RemoteSkill] = []
        var skipped: [String] = []
        var names = Set<String>()
        for (position, item) in index.skills.enumerated() {
            guard let entry = item.entry else {
                skipped.append("entry \(position + 1) is malformed")
                continue
            }
            do {
                let name = try Self.checkName(entry.name)
                // v0.1 only when the entry has that shape: an index without `$schema` but with
                // v0.2 entries is still read as v0.2.
                let legacy = index.schema == nil && entry.type == nil && entry.files != nil
                let kind = try legacy ? Self.legacyKind(entry) : Self.kind(entry)
                // Root-relative paths in a pack stay inside the pack.
                let relative = legacy ? name + "/" : entry.url.map { basePath.isEmpty || !$0.hasPrefix("/") ? $0 : basePath + $0 }
                let url = try Self.resolve(relative, against: served)
                guard names.insert(name).inserted else { throw AtlasError("is listed more than once") }
                // A valid pointer names the original GitHub copy, so this install groups with it. The files are still the pack's own.
                let original = basePath.isEmpty ? nil : item.pointer.flatMap { URL(string: "https://github.com/" + $0.repo) }
                var origin = URLComponents(url: original ?? requested, resolvingAgainstBaseURL: false)!
                origin.fragment = name
                skills.append(remoteSkill(name: name, description: entry.description,
                                          repository: original?.absoluteString ?? base.absoluteString,
                                          artifact: WellKnownArtifact(kind: kind, url: url, origin: origin.url!.absoluteString)))
            } catch {
                skipped.append("“\(entry.name ?? "entry \(position + 1)")” \(error.localizedDescription)")
            }
        }

        var warnings: [String] = []
        if skills.contains(where: { if case .wellKnown(let artifact) = $0.origin { artifact.digest == nil } else { false } }) {
            warnings.append("\(displayName) uses the older index format, which has no checksums. Atlas can’t confirm these are the files the site meant to publish, so review them closely.")
        }
        if !skipped.isEmpty {
            warnings.append("Skipped \(skipped.count == 1 ? "1 entry" : "\(skipped.count) entries"): \(skipped.joined(separator: "; ")).")
        }
        return RemoteListing(skills: skills, warnings: warnings, revision: sha256Digest(data), title: title)
    }

    /// The pasted index, or the standard path with the v0.1 path as a fallback when it's missing.
    /// Returns the URL Atlas asked for and the one that answered, which relative URLs resolve against.
    func fetchIndex() async throws -> (data: Data, requested: URL, served: URL) {
        // A pack is only in the legacy layout, under its own path.
        let paths = basePath.isEmpty ? [Self.indexPath, Self.legacyIndexPath] : [basePath + Self.legacyIndexPath]
        let candidates = explicitIndex.map { [$0] } ?? paths.map { URL(string: $0, relativeTo: site)!.absoluteURL }
        for candidate in candidates {
            let (data, response) = try await get(candidate, limit: Self.indexLimit, accept: "application/json")
            if response.statusCode == 404 || response.statusCode == 410 { continue }
            guard (200..<300).contains(response.statusCode) else {
                throw AtlasError("\(displayName) answered HTTP \(response.statusCode) for its skills index.")
            }
            return (data, candidate, response.url ?? candidate)
        }
        throw AtlasError("\(displayName) doesn’t publish agent skills. Atlas looked for \(explicitIndex?.path ?? paths[0]).")
    }

    static func kind(_ entry: Index.Entry) throws -> WellKnownArtifact.Kind {
        guard let digest = entry.digest, digest.wholeMatch(of: /sha256:[0-9a-f]{64}/) != nil else {
            throw AtlasError("has no valid sha256 digest")
        }
        switch entry.type {
        case "skill-md": return .skillFile(digest: digest)
        case "archive": return .archive(digest: digest)
        default: throw AtlasError("has a type Atlas doesn’t know (\(entry.type ?? "none"))")
        }
    }

    static func legacyKind(_ entry: Index.Entry) throws -> WellKnownArtifact.Kind {
        let files = entry.files ?? []
        guard files.contains("SKILL.md") else { throw AtlasError("doesn’t list a SKILL.md") }
        guard files.count <= PackageLimits.maxDownloadFiles else { throw AtlasError("lists too many files") }
        return .files(try files.map { file in
            guard let path = GitHubReference.normalizedPath(file), !path.isEmpty else { throw AtlasError("lists an unsafe path (\(file))") }
            return path
        })
    }

    /// 1–64 lowercase letters, digits and single hyphens, not at either end.
    static func checkName(_ name: String?) throws -> String {
        guard let name, name.count <= 64, name.wholeMatch(of: /[a-z0-9]+(-[a-z0-9]+)*/) != nil else {
            throw AtlasError("has an invalid name")
        }
        return name
    }

    /// Resolves a URL from the index (absolute, path-absolute or relative) against the index URL.
    static func resolve(_ text: String?, against index: URL) throws -> URL {
        guard let text, let url = URL(string: text, relativeTo: index)?.absoluteURL,
              RedirectPolicy.anyHTTPS.permits(from: index, to: url)
        else { throw AtlasError("needs an HTTPS URL without embedded credentials") }
        return url
    }

    /// The site, or the pack's URL, as the base for relative paths and the repository shown.
    var base: URL { basePath.isEmpty ? site : URL(string: basePath, relativeTo: site)!.absoluteURL }

    func remoteSkill(name: String, description: String?, repository: String, artifact: WellKnownArtifact) -> RemoteSkill {
        RemoteSkill(
            id: "\(displayName)/\(name)", name: name, description: description, repository: repository,
            origin: .wellKnown(artifact),
            provenance: ProvenanceRecord(kind: .wellKnown, repository: repository, path: name, contentHash: artifact.digest)
        )
    }

    // MARK: Staging

    public func stage(_ skill: RemoteSkill) async throws -> StagedPackage {
        guard case .wellKnown(let artifact) = skill.origin else { throw AtlasError("This skill doesn’t come from a website.") }
        let files: [(path: String, url: URL, limit: Int, digest: String?)]
        switch artifact.kind {
        case .archive(let digest):
            let archive = try openArchive(try await download(artifact.url, limit: ArchiveLimits.package.archiveBytes, digest: digest))
            return try await StagedPackage.make(provenance: skill.provenance, origin: artifact.origin, remote: skill) { folder in
                try archive.extract(path: "", into: folder)
            }
        case .skillFile(let digest):
            files = [("SKILL.md", artifact.url, Self.skillFileLimit, digest)]
        case .files(let paths):
            files = paths.map { ($0, URL(string: $0, relativeTo: artifact.url)!.absoluteURL, Int(PackageLimits.maxDownloadBytes), nil) }
        }
        return try await StagedPackage.make(provenance: skill.provenance, origin: artifact.origin, remote: skill) { folder in
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
            var total: Int64 = 0
            try await forEachConcurrently(files) { file in
                try await download(file.url, limit: file.limit, digest: file.digest)
            } each: { file, data in
                total += Int64(data.count)
                guard total <= PackageLimits.maxDownloadBytes else {
                    throw AtlasError("This skill is larger than \(ByteCountFormatter.string(fromByteCount: PackageLimits.maxDownloadBytes, countStyle: .file)).")
                }
                try writeContained(data, path: file.path, under: folder)
            }
        }
    }

    func download(_ url: URL, limit: Int, digest: String?) async throws -> Data {
        let (data, response) = try await get(url, limit: limit, accept: "*/*")
        guard (200..<300).contains(response.statusCode) else {
            throw AtlasError("\(displayName) answered HTTP \(response.statusCode) for “\(url.lastPathComponent)”.")
        }
        if let digest, sha256Digest(data) != digest {
            throw AtlasError("“\(url.lastPathComponent)” doesn’t match the checksum \(displayName) published, so Atlas didn’t use it.")
        }
        return data
    }

    /// Every URL here is HTTPS already: `url(_:)` and `resolve(_:against:)` refuse anything else.
    func get(_ url: URL, limit: Int, accept: String) async throws -> (Data, HTTPURLResponse) {
        var request = URLRequest(url: url)
        request.setValue(accept, forHTTPHeaderField: "Accept")
        request.setValue(atlasUserAgent, forHTTPHeaderField: "User-Agent")
        return try await transport.send(request, limit: limit)
    }

    // MARK: Index format

    struct IndexTitle: Decodable {
        var name: String?
    }

    struct Index: Decodable {
        var schema: String?
        var skills: [Item]

        enum CodingKeys: String, CodingKey {
            case schema = "$schema"
            case skills
        }

        /// One entry. Unknown fields are ignored; a malformed entry is skipped, not fatal.
        struct Entry: Decodable {
            var name: String?
            var type: String?
            var description: String?
            var url: String?
            var digest: String?
            /// v0.1 only.
            var files: [String]?
        }

        struct Item: Decodable {
            let entry: Entry?
            /// Read apart from the entry, so a bad pointer costs only the pointer. Nil unless valid.
            let pointer: Pointer?

            init(from decoder: any Decoder) {
                entry = try? Entry(from: decoder)
                pointer = (try? decoder.container(keyedBy: SourceKey.self))
                    .flatMap { try? $0.decode(RawPointer.self, forKey: .source) }
                    .flatMap { Pointer(repo: $0.repo, skill: $0.skill, treeHash: $0.treeHash) }
            }

            private enum SourceKey: String, CodingKey { case source }
        }

        /// The pack's pointer to the original repo, as written. Checked by `Pointer.init`.
        struct RawPointer: Decodable {
            var repo: String?
            var skill: String?
            var treeHash: String?
        }

        /// A `source` pointer that passed the Skills CLI's checks (`getPackSkillPointer`), so the
        /// original repo is `github.com/<repo>`. Anything else returns nil, and the pack's own copy is used.
        struct Pointer: Equatable {
            let repo: String
            let skill: String
            let treeHash: String

            init?(repo: String?, skill: String?, treeHash: String?) {
                guard let repo, let skill, let treeHash else { return nil }
                // owner/repo: no URL, no extra segments, no `..`, and no `.` as the repo name.
                guard repo.wholeMatch(of: /[A-Za-z0-9][A-Za-z0-9-]*\/[A-Za-z0-9._-]+/) != nil, !repo.contains(".."),
                      !repo.hasSuffix("/.")
                else { return nil }
                // A plain skill id: no `/`, no `..`.
                guard skill.wholeMatch(of: /[A-Za-z0-9][A-Za-z0-9._-]*/) != nil, !skill.contains("..") else { return nil }
                // The skills.sh tree hash: 64 lowercase hex characters.
                guard treeHash.wholeMatch(of: /[0-9a-f]{64}/) != nil else { return nil }
                self.repo = repo
                self.skill = skill
                self.treeHash = treeHash
            }
        }
    }
}
