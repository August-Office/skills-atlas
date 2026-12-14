import Foundation
import Yams

/// Update checks for copies `gh skill install` put on this Mac, following `gh skill update`
/// (cli/cli `pkg/cmd/skills/update`):
/// - Pinned copies (`github-pinned`) are skipped.
/// - The rest follow the latest release, or the default branch when the repository has none, whatever
///   ref they were installed from. An update is available when the folder's tree SHA there differs
///   from `github-tree-sha`.
/// - A recorded `github-repo-id` must still be the repository's ID, so a reused owner/name isn't trusted.
///
/// gh rewrites SKILL.md's frontmatter on install, so the copy never matches the upstream bytes. Local
/// edits are found by removing the injected keys and comparing tree SHAs offline; failing that, when an
/// update is available, by comparing the other files' blob SHAs and SKILL.md's body and frontmatter
/// values with the installed tree. Anything it can't settle stays `unknown`.
extension UpdateChecker {
    struct GitHubCLIRepository {
        let id: String
        /// `refs/tags/<tag>` or `refs/heads/<branch>`, as gh records `github-ref`.
        let ref: String
    }

    /// Statuses that need no tree call (pinned, or the repository lookup failed), the ref each other
    /// gh copy follows, and the rate-limit message if GitHub stopped answering.
    func resolveGitHubCLI(_ candidates: [UpdateCandidate]) async -> (settled: [UpdateStatus], refs: [String: String], stop: String?) {
        var settled: [UpdateStatus] = []
        var refs: [String: String] = [:]
        var repositories: [String: Result<GitHubCLIRepository, any Error>] = [:]
        var stop: String?
        for candidate in candidates {
            guard let record = candidate.gitHubCLI else { continue }
            if let pinned = record.pinned {
                settled.append(UpdateStatus(candidate: candidate, state: .pinned(GitHubCLIRecord.shortRef(pinned)), remotePath: nil,
                                            remoteTree: nil, localModifications: Self.localModifications(candidate)))
                continue
            }
            if let stop {
                settled.append(failed(candidate, stop))
                continue
            }
            let reference = candidate.reference
            let key = "\(reference.owner)/\(reference.repo)".lowercased()
            if repositories[key] == nil {
                do {
                    repositories[key] = .success(try await gitHubCLIRepository(owner: reference.owner, repo: reference.repo))
                } catch {
                    repositories[key] = .failure(error)
                    if error is GitHubRateLimitError { stop = error.localizedDescription }
                }
            }
            switch repositories[key]! {
            case .failure(let error):
                settled.append(failed(candidate, error.localizedDescription))
            case .success(let repository):
                if let recorded = record.repoID, recorded != repository.id {
                    settled.append(failed(candidate, "\(reference.owner)/\(reference.repo) is now a different repository from the one this skill came from, so Atlas won’t update it."))
                } else {
                    refs[candidate.id] = repository.ref
                }
            }
        }
        return (settled, refs, stop)
    }

    /// The repository's ID and the ref gh would update from: the latest release, else the default branch.
    private func gitHubCLIRepository(owner: String, repo: String) async throws -> GitHubCLIRepository {
        let details = try await client.repository(owner: owner, repo: repo)
        if let tag = try await client.latestReleaseTag(owner: owner, repo: repo) {
            return GitHubCLIRepository(id: details.id, ref: "refs/tags/" + tag)
        }
        guard let branch = details.defaultBranch else { throw AtlasError("GitHub didn’t report the default branch of \(owner)/\(repo).") }
        return GitHubCLIRepository(id: details.id, ref: "refs/heads/" + branch)
    }

    /// Settles an `unknown` gh copy with an update available against the tree gh installed. Throws
    /// only when GitHub's rate limit stops it, so the check can stop asking.
    func refineGitHubCLI(_ status: UpdateStatus) async throws(GitHubRateLimitError) -> UpdateStatus {
        let candidate = status.candidate
        guard let record = candidate.gitHubCLI, let tree = record.tree, status.state == .updateAvailable,
              status.localModifications == .unknown else { return status }
        let state: LocalModificationState
        do {
            state = try await installedModifications(candidate, record: record, tree: tree)
        } catch let limit as GitHubRateLimitError {
            throw limit
        } catch {
            state = .unknown
        }
        var refined = UpdateStatus(candidate: candidate, state: status.state, remotePath: status.remotePath,
                                   remoteTree: status.remoteTree, localModifications: state)
        refined.resolvedRef = status.resolvedRef
        return refined
    }

    private func installedModifications(_ candidate: UpdateCandidate, record: GitHubCLIRecord, tree: String) async throws -> LocalModificationState {
        let reference = candidate.reference
        guard let installedTree = GitHubReference(owner: reference.owner, repo: reference.repo, ref: tree) else { return .unknown }
        let installed = try await client.tree(installedTree)
        guard !installed.truncated, installed.sha == tree else { return .unknown }
        let remote = Dictionary(installed.tree.filter { $0.type == "blob" }.map { ($0.path, $0.sha) }, uniquingKeysWith: { first, _ in first })
        let folder = candidate.location.folder
        guard let local = try GitHubCLIFrontmatter.blobs(of: folder) else { return .unknown }
        // gh writes every file 0644, so modes can't be compared; contents can.
        guard Set(local.keys) == Set(remote.keys) else { return .modified }
        for (path, sha) in remote where path != "SKILL.md" && local[path] != sha { return .modified }
        guard let skill = remote["SKILL.md"] else { return .unknown }
        let localText = try String(contentsOf: folder.appending(path: "SKILL.md"), encoding: .utf8)
        let upstream = try await client.blob(owner: reference.owner, repo: reference.repo, sha: skill, limit: PackageFileReader.manifestLimit)
        guard let upstreamText = String(data: upstream, encoding: .utf8) else { return .unknown }
        return GitHubCLIFrontmatter.compareInstalled(local: localText, upstream: upstreamText)
    }

    /// The staged package with gh's metadata written into its SKILL.md, so a later `gh skill update`
    /// sees the new version. When the SKILL.md can't be edited line by line the package comes back
    /// unchanged and `dropped` is true: it then carries none of gh's keys.
    static func withGitHubCLIMetadata(
        _ staged: StagedPackage, record: GitHubCLIRecord, ref: String?, path: String
    ) async throws -> (staged: StagedPackage, dropped: Bool) {
        guard let repository = record.repositoryURL, let tree = staged.provenance.tree else { return (staged, true) }
        let file = staged.folder.appending(path: "SKILL.md")
        guard let text = GitHubCLIFrontmatter.text(try Data(contentsOf: file)) else { return (staged, true) }
        var values: [(key: String, value: String)] = [("github-repo", repository)]
        var removing: Set<String> = ["github-owner", "github-sha", "github-pinned"]
        if let id = record.repoID { values.append(("github-repo-id", id)) } else { removing.insert("github-repo-id") }
        if let ref = ref ?? record.ref { values.append(("github-ref", ref)) }
        values.append(("github-tree-sha", tree))
        values.append(("github-path", record.path ?? path))
        guard let rewritten = GitHubCLIFrontmatter.rewriting(text, set: values, removing: removing) else { return (staged, true) }
        guard rewritten != text else { return (staged, false) }
        let updated = try await StagedPackage.make(provenance: staged.provenance, origin: staged.origin, remote: staged.remote) { folder in
            try FileManager.default.copyItem(at: staged.folder, to: folder)
            try Data(rewritten.utf8).write(to: folder.appending(path: "SKILL.md"))
        }
        staged.discard()
        return (updated, false)
    }
}

extension GitHubCLIFrontmatter {
    /// UTF-8 text with any byte order mark kept: `String(data:encoding:)` drops it, and writing the
    /// text back without it would change more than the metadata lines.
    static func text(_ data: Data) -> String? {
        guard let text = String(data: data, encoding: .utf8) else { return nil }
        let bom = data.starts(with: [0xEF, 0xBB, 0xBF]) && !text.hasPrefix("\u{FEFF}")
        return bom ? "\u{FEFF}" + text : text
    }

    /// Offline: true when the folder, with gh's keys taken out of SKILL.md, has the recorded tree SHA.
    static func matchesWithoutMetadata(_ folder: URL, tree: String) -> Bool {
        guard let data = try? Data(contentsOf: folder.appending(path: "SKILL.md")),
              let text = text(data), let stripped = stripped(text),
              let local = try? GitHash.tree(of: folder, replacing: ["SKILL.md": Data(stripped.utf8)])
        else { return false }
        return local == tree
    }

    /// Git blob SHAs of every file, by path, skipping Atlas's excluded names. Nil past 10,000 files.
    static func blobs(of folder: URL) throws -> [String: String]? {
        let manager = FileManager.default
        var result: [String: String] = [:]
        func walk(_ directory: URL, prefix: String, depth: Int) throws -> Bool {
            guard depth < 32 else { return false }
            for name in try manager.contentsOfDirectory(atPath: directory.path) where !PackageScanner.excludedNames.contains(name) {
                let url = directory.appending(path: name, directoryHint: .notDirectory)
                let path = prefix + name
                switch try manager.attributesOfItem(atPath: url.path)[.type] as? FileAttributeType {
                case .typeDirectory?:
                    guard try walk(url, prefix: path + "/", depth: depth + 1) else { return false }
                case .typeRegular?:
                    result[path] = GitHash.blob(try Data(contentsOf: url))
                case .typeSymbolicLink?:
                    result[path] = GitHash.blob(Data(try manager.destinationOfSymbolicLink(atPath: url.path).utf8))
                default:
                    continue
                }
                guard result.count <= 10_000 else { return false }
            }
            return true
        }
        return try walk(folder, prefix: "", depth: 0) ? result : nil
    }

    /// Port of gh's `frontmatter.Parse` split: the YAML between the delimiters and the body after them.
    static func ghParts(_ content: String) -> (yaml: String?, body: String) {
        let bytes = Array(content.utf8)
        func skipNewlines(_ index: Int) -> Int {
            var index = index
            while index < bytes.count, bytes[index] == 10 || bytes[index] == 13 { index += 1 }
            return index
        }
        var start = skipNewlines(0)
        guard bytes[start...].starts(with: Array("---".utf8)) else { return (nil, content) }
        start = skipNewlines(start + 3)
        let marker = Array("\n---".utf8)
        guard let end = (start..<max(start, bytes.count - marker.count + 1)).first(where: { bytes[$0...].starts(with: marker) })
        else { return (nil, content) }
        let body = skipNewlines(end + marker.count)
        return (String(decoding: bytes[start..<end], as: UTF8.self), String(decoding: bytes[body...], as: UTF8.self))
    }

    /// Compares a gh-installed SKILL.md with the upstream one it was made from. gh keeps the body and
    /// re-serialises the frontmatter values, so the body must match exactly and the values (without
    /// gh's keys) must be equal. A value difference can come from that rewrite, so it's `unknown`.
    static func compareInstalled(local: String, upstream: String) -> LocalModificationState {
        let installed = ghParts(local), original = ghParts(upstream)
        guard let localYAML = installed.yaml else { return .modified }
        let expectedBody = original.body.isEmpty || original.body.hasSuffix("\n") ? original.body : original.body + "\n"
        guard installed.body == expectedBody else { return .modified }
        guard let left = values(localYAML), let right = values(original.yaml ?? "") else { return .unknown }
        return equal(withoutGitHubCLIKeys(left), withoutGitHubCLIKeys(right)) ? .unmodified : .unknown
    }

    /// Frontmatter values, with timestamps left as text: gh's YAML library keeps them as strings.
    /// Nil when the YAML doesn't parse to a map. A document with only comments has no values.
    static func values(_ yaml: String) -> [String: Any]? {
        if yaml.allSatisfy(\.isWhitespace) { return [:] }
        let parsed: Node?
        do { parsed = try Yams.compose(yaml: yaml, Resolver.default.removing(.timestamp)) } catch { return nil }
        guard let node = parsed else { return [:] }
        return SafeYAML.construct(node) as? [String: Any]
    }

    private static func withoutGitHubCLIKeys(_ values: [String: Any]) -> [String: Any] {
        var values = values
        if var metadata = values["metadata"] as? [String: Any] {
            for key in GitHubCLIRecord.keys { metadata[key] = nil }
            values["metadata"] = metadata.isEmpty ? nil : metadata
        } else if values["metadata"] is NSNull {
            values["metadata"] = nil
        }
        return values
    }

    static func equal(_ left: Any, _ right: Any) -> Bool {
        switch (left, right) {
        case let (left as [String: Any], right as [String: Any]):
            return left.count == right.count && left.allSatisfy { key, value in right[key].map { equal(value, $0) } ?? false }
        case let (left as [Any], right as [Any]):
            return left.count == right.count && zip(left, right).allSatisfy(equal)
        case let (left as Bool, right as Bool):
            return left == right
        case let (left as String, right as String):
            return left == right
        case let (left as Int, right as Int):
            return left == right
        case (is Int, is Double), (is Double, is Int), (is Double, is Double):
            return Self.number(left) == Self.number(right)
        case (is NSNull, is NSNull):
            return true
        case let (left as Date, right as Date):
            return left == right
        case let (left as Data, right as Data):
            return left == right
        default:
            return false
        }
    }

    private static func number(_ value: Any) -> Double? {
        (value as? Double) ?? (value as? Int).map(Double.init)
    }
}

extension GitHubClient {
    /// `GET /repos/{owner}/{repo}`: the immutable ID and the default branch.
    func repository(owner: String, repo: String) async throws -> (id: String, defaultBranch: String?) {
        struct Repository: Decodable {
            let id: Int64
            let default_branch: String?
        }
        let url = apiBase.appending(path: "repos/\(owner)/\(repo)")
        let data = try await api(url, limit: 2 * 1024 * 1024, notFound: "GitHub can’t find \(owner)/\(repo). Atlas reads public repositories only.")
        guard let repository = try? JSONDecoder().decode(Repository.self, from: data), repository.id > 0 else {
            throw AtlasError("GitHub returned repository details Atlas couldn’t read.")
        }
        return (String(repository.id), repository.default_branch.flatMap { GitHubReference.isSafeRef($0) ? $0 : nil })
    }

    /// `GET /repos/{owner}/{repo}/releases/latest`: the tag, or nil when there's no release (404).
    func latestReleaseTag(owner: String, repo: String) async throws -> String? {
        struct Release: Decodable { let tag_name: String? }
        let noRelease = "No release in \(owner)/\(repo)."
        let url = apiBase.appending(path: "repos/\(owner)/\(repo)/releases/latest")
        do {
            let data = try await api(url, limit: 2 * 1024 * 1024, notFound: noRelease)
            guard let tag = try? JSONDecoder().decode(Release.self, from: data).tag_name, !tag.isEmpty else { return nil }
            guard GitHubReference.isSafeRef(tag) else { throw AtlasError("The latest release of \(owner)/\(repo) has a tag Atlas can’t use.") }
            return tag
        } catch let error as AtlasError where error.errorDescription == noRelease {
            return nil
        }
    }

    /// One blob through `GET /repos/{owner}/{repo}/git/blobs/{sha}`, checked against its SHA.
    func blob(owner: String, repo: String, sha: String, limit: Int) async throws -> Data {
        struct Blob: Decodable {
            let content: String
            let encoding: String
        }
        let url = apiBase.appending(path: "repos/\(owner)/\(repo)/git/blobs/\(sha)")
        let body = try await api(url, limit: limit * 2 + 64 * 1024, notFound: "GitHub can’t find a file in \(owner)/\(repo).")
        guard let blob = try? JSONDecoder().decode(Blob.self, from: body), blob.encoding == "base64",
              let data = Data(base64Encoded: blob.content, options: .ignoreUnknownCharacters), data.count <= limit,
              GitHash.blob(data) == sha
        else { throw AtlasError("GitHub returned a file Atlas couldn’t check.") }
        return data
    }
}
