import Foundation

/// Skills in a public GitHub repository.
///
/// Listing costs one REST call: a recursive trees request, filtered to `SKILL.md` paths. Manifests
/// for the listing come from raw.githubusercontent.com, which isn't counted against the REST quota.
/// Staging a skill adds one commits call (for the commit SHA and the last-updated date) and one raw
/// download per file. Every downloaded file is checked against its git blob SHA from the tree.
public struct GitHubSource: SkillSource {
    public let reference: GitHubReference
    public let client: GitHubClient
    /// Most manifests to download while listing. Skills past this are listed by folder name only.
    public var manifestLimit = 60
    public static let maxFiles = 1_000
    public static let maxBytes: Int64 = 32 * 1024 * 1024

    public init(reference: GitHubReference, client: GitHubClient) {
        self.reference = reference
        self.client = client
    }

    public var displayName: String { "\(reference.owner)/\(reference.repo)" }

    public func list() async throws -> RemoteListing {
        let tree = try await client.tree(reference)
        var warnings: [String] = []
        if tree.truncated {
            warnings.append("This repository is too large for GitHub to list in one request, so some skills may be missing. Open a link to the folder that holds the skills instead.")
        }
        let prefix = reference.path.isEmpty ? "" : reference.path + "/"
        let folders = tree.tree.compactMap { entry -> (folder: String, blob: String)? in
            guard entry.type == "blob" else { return nil }
            if entry.path == prefix + "SKILL.md" { return (reference.path, entry.sha) }
            guard entry.path.hasPrefix(prefix), entry.path.hasSuffix("/SKILL.md") else { return nil }
            return (String(entry.path.dropLast("/SKILL.md".count)), entry.sha)
        }
        if folders.count > manifestLimit {
            warnings.append("Showing details for the first \(manifestLimit) of \(folders.count) skills.")
        }

        let ref = reference.ref ?? "HEAD"
        let skills = await withTaskGroup(of: (Int, RemoteSkill).self) { group in
            var results: [(Int, RemoteSkill)] = []
            var next = 0
            func add(_ index: Int) {
                let (folder, blob) = folders[index]
                var skill = remoteSkill(folder: folder, tree: tree.sha(of: folder))
                let fetch = index < manifestLimit
                group.addTask {
                    if fetch, let data = try? await client.raw(reference, ref: ref, path: folder.isEmpty ? "SKILL.md" : folder + "/SKILL.md", limit: 2_000_000),
                       GitHash.blob(data) == blob, let manifest = try? SkillManifest.read(data, fallback: skill.name) {
                        skill.apply(manifest)
                    }
                    return (index, skill)
                }
            }
            while next < min(6, folders.count) { add(next); next += 1 }
            for await result in group {
                results.append(result)
                if next < folders.count { add(next); next += 1 }
            }
            return results.sorted { $0.0 < $1.0 }.map(\.1)
        }
        return RemoteListing(skills: skills, warnings: warnings, revision: tree.sha)
    }

    func remoteSkill(folder: String, tree: String?) -> RemoteSkill {
        let name = folder.split(separator: "/").last.map(String.init) ?? reference.repo
        let narrowed = GitHubReference(owner: reference.owner, repo: reference.repo, ref: reference.ref, path: folder)!
        return RemoteSkill(
            id: "github.com/\(reference.owner)/\(reference.repo)/\(folder)", name: name, author: reference.owner,
            repository: reference.repositoryURL.absoluteString, origin: .github(narrowed),
            provenance: ProvenanceRecord(kind: .github, repository: reference.repositoryURL.absoluteString,
                                         path: folder, ref: reference.ref, tree: tree)
        )
    }

    public func stage(_ skill: RemoteSkill) async throws -> StagedPackage {
        guard case .github(let target) = skill.origin else { throw AtlasError("This skill doesn’t come from GitHub.") }
        return try await Self.stage(target, client: client, remote: skill)
    }

    /// Downloads the folder `target.path` at `target.ref` into a staging folder.
    static func stage(_ target: GitHubReference, client: GitHubClient, remote: RemoteSkill? = nil) async throws -> StagedPackage {
        let tree = try await client.tree(target)
        guard let folderSHA = tree.sha(of: target.path) else {
            throw AtlasError("GitHub can’t find the folder “\(target.path)” in \(target.owner)/\(target.repo).")
        }
        let entries = tree.entries(in: target.path)
        if let link = entries.first(where: { $0.mode == "120000" }) {
            throw AtlasError("“\(link.path)” is a link. Atlas installs regular files and folders only.")
        }
        if let module = entries.first(where: { $0.type == "commit" }) {
            throw AtlasError("“\(module.path)” is a git submodule. Atlas doesn’t download submodules.")
        }
        let blobs = entries.filter { $0.type == "blob" }
        guard blobs.contains(where: { $0.path == "SKILL.md" }) else {
            throw AtlasError("The folder “\(target.path)” has no SKILL.md.")
        }
        guard blobs.count <= maxFiles else { throw AtlasError("This skill has more than \(maxFiles) files.") }
        guard blobs.reduce(0, { $0 + ($1.size ?? 0) }) <= maxBytes else {
            throw AtlasError("This skill is larger than \(ByteCountFormatter.string(fromByteCount: maxBytes, countStyle: .file)).")
        }

        let commit = try await client.lastCommit(target, path: target.path)
        let pinned = commit?.sha ?? target.ref ?? "HEAD"
        var remote = remote ?? GitHubSource(reference: target, client: client).remoteSkill(folder: target.path, tree: folderSHA)
        remote.lastUpdated = commit?.date ?? remote.lastUpdated
        remote.provenance.commit = commit?.sha
        remote.provenance.tree = folderSHA
        let provenance = ProvenanceRecord(
            kind: .github, repository: target.repositoryURL.absoluteString, path: target.path, ref: target.ref,
            commit: commit?.sha, tree: folderSHA
        )
        let origin = target.webURL(ref: pinned).absoluteString
        return try await StagedPackage.make(provenance: provenance, origin: origin, remote: remote) { folder in
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
            try await withThrowingTaskGroup(of: (GitTree.Entry, Data).self) { group in
                var next = 0
                func add() {
                    let entry = blobs[next]
                    next += 1
                    let path = target.path.isEmpty ? entry.path : target.path + "/" + entry.path
                    group.addTask {
                        let limit = Int(min(entry.size ?? maxBytes, maxBytes))
                        return (entry, try await client.raw(target, ref: pinned, path: path, limit: limit))
                    }
                }
                while next < min(6, blobs.count) { add() }
                for try await (entry, data) in group {
                    guard GitHash.blob(data) == entry.sha else {
                        throw AtlasError("“\(entry.path)” changed on GitHub while Atlas was downloading it. Try again.")
                    }
                    try writeContained(data, path: entry.path, under: folder, executable: entry.mode == "100755")
                    if next < blobs.count { add() }
                }
            }
        }
    }
}
