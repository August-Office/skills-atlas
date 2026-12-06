import Foundation

/// What changed in the repositories an update check just read, beyond updates to installed copies:
/// copies whose skill was deleted upstream, skills that moved, and skills the repository has that
/// aren't installed here.
///
/// Everything comes from the listing the update check already fetched (one recursive trees call per
/// repository and ref), plus manifests from raw.githubusercontent.com, which doesn't count against
/// the REST quota. Nothing here calls the REST API again.
///
/// A skill counts as removed only when it's verified, following the Skills CLI's `--prune` rule: the
/// repository listing was read in full, the recorded folder is gone, and no skill with the same
/// name exists anywhere else in the repository. A rate limit, network error, missing repository or
/// ref, truncated listing or ambiguous name never counts as removed; those copies go to `unverified`.
public struct UpstreamChanges: Sendable {
    /// A copy whose skill is gone from its repository.
    public struct Removed: Identifiable, Sendable {
        public var id: String { candidate.id }
        public let candidate: UpdateCandidate
        /// The folder the copy was installed from.
        public let path: String
        /// Root tree SHA of the repository when it was checked. It changes with any commit, so a
        /// dismissal keyed on `keepKey` ends at the next change upstream.
        public let revision: String
        public var keepKey: String { "\(candidate.id)@\(revision)" }
        public var repository: String { "\(candidate.reference.owner)/\(candidate.reference.repo)" }
        /// Why Atlas is sure, in one sentence.
        public var evidence: String {
            "\(path.isEmpty ? "The repository root" : path) is no longer in \(repository), and no skill there has this name."
        }

        public init(candidate: UpdateCandidate, path: String, revision: String) {
            self.candidate = candidate
            self.path = path
            self.revision = revision
        }
    }

    /// A copy whose recorded folder is gone, but a skill with the same name exists at `newPath`.
    public struct Moved: Identifiable, Sendable {
        public var id: String { candidate.id }
        public let candidate: UpdateCandidate
        public let oldPath: String
        public let newPath: String
        public var repository: String { "\(candidate.reference.owner)/\(candidate.reference.repo)" }
    }

    /// A copy Atlas couldn't confirm either way.
    public struct Unverified: Identifiable, Sendable {
        public var id: String { candidate.id }
        public let candidate: UpdateCandidate
        public let reason: String
    }

    /// A skill the repository has that isn't installed on this Mac.
    public struct NewSkill: Identifiable, Sendable {
        public var id: String { remote.id }
        public let folder: String
        public let name: String
        public let description: String?
        /// Repository and ref, with no path.
        public let repository: GitHubReference
        public let remote: RemoteSkill

        public init(folder: String, name: String, description: String?, repository: GitHubReference, remote: RemoteSkill) {
            self.folder = folder
            self.name = name
            self.description = description
            self.repository = repository
            self.remote = remote
        }
    }

    public struct Repository: Identifiable, Sendable {
        public var id: String { "\(reference.owner)/\(reference.repo)".lowercased() + "@" + (reference.ref ?? "") }
        public let reference: GitHubReference
        public var name: String { "\(reference.owner)/\(reference.repo)" }
        public let newSkills: [NewSkill]
        /// The listing was cut off by GitHub, so the new skills may be incomplete.
        public let incomplete: Bool

        public init(reference: GitHubReference, newSkills: [NewSkill], incomplete: Bool) {
            self.reference = reference
            self.newSkills = newSkills
            self.incomplete = incomplete
        }
    }

    public var removed: [Removed] = []
    public var moved: [Moved] = []
    public var unverified: [Unverified] = []
    public var repositories: [Repository] = []

    public init() {}

    public var isEmpty: Bool { removed.isEmpty && moved.isEmpty && repositories.allSatisfy { $0.newSkills.isEmpty } }

    /// Same grouping as `UpdateChecker.check`.
    /// The reference the check read: a GitHub CLI copy follows the ref gh would, not the one it recorded.
    static func checkedReference(_ status: UpdateStatus) -> GitHubReference {
        let base = status.candidate.reference
        guard let ref = status.resolvedRef else { return base }
        return GitHubReference(owner: base.owner, repo: base.repo, ref: GitHubCLIRecord.shortRef(ref), path: base.path) ?? base
    }

    static func groupKey(_ reference: GitHubReference) -> String {
        "\(repositoryKey(reference))@\(reference.ref ?? "")"
    }

    static func repositoryKey(_ reference: GitHubReference) -> String {
        "\(reference.owner)/\(reference.repo)".lowercased()
    }

    /// Skill names compare the way the Skills CLI compares them.
    public static func normalized(_ name: String) -> String {
        name.lowercased().replacing(/[\s_]+/, with: "-")
    }

    /// Most manifests read per repository and step, like `GitHubSource`.
    static let manifestLimit = 60

    public static func analyze(
        statuses: [UpdateStatus],
        trees: [String: Result<GitTree, Error>],
        client: GitHubClient
    ) async -> UpstreamChanges {
        var result = UpstreamChanges()
        let groups = Dictionary(grouping: statuses) { groupKey(checkedReference($0)) }
        let byRepository = Dictionary(grouping: statuses) { repositoryKey($0.candidate.reference) }
        for key in groups.keys.sorted() {
            let members = groups[key]!
            let reference = checkedReference(members[0])
            switch trees[key] {
            case .success(let tree)?:
                // A copy that shares the key but whose own check failed (a gh copy whose repository
                // lookup failed has no resolved ref) wasn't settled by this listing.
                for member in members {
                    if case .failed(let message) = member.state {
                        result.unverified.append(Unverified(candidate: member.candidate, reason: message))
                    }
                }
                await analyze(members, tree: tree, installed: byRepository[repositoryKey(reference)] ?? members,
                              client: client, into: &result)
            case .failure(let error)?:
                for member in members {
                    result.unverified.append(Unverified(candidate: member.candidate, reason: error.localizedDescription))
                }
            case nil:
                for member in members {
                    if case .failed(let message) = member.state {
                        result.unverified.append(Unverified(candidate: member.candidate, reason: message))
                    }
                }
            }
        }
        return result
    }

    private static func analyze(
        _ members: [UpdateStatus], tree: GitTree, installed: [UpdateStatus], client: GitHubClient,
        into result: inout UpstreamChanges
    ) async {
        let reference = checkedReference(members[0])
        let base = GitHubReference(owner: reference.owner, repo: reference.repo, ref: reference.ref, path: "")!
        let folders = skillFolders(in: tree)
        let source = GitHubSource(reference: base, client: client)
        var cache: [String: SkillManifest] = [:]

        /// Reads the manifests of up to `manifestLimit` folders not read yet.
        func read(_ wanted: [(folder: String, blob: String)]) async {
            let items = Array(wanted.filter { cache[$0.folder] == nil }.prefix(manifestLimit))
            let fetched = await withTaskGroup(of: (String, SkillManifest?).self) { group in
                var next = 0
                func add() {
                    guard next < items.count else { return }
                    let item = items[next]
                    next += 1
                    group.addTask {
                        let path = item.folder.isEmpty ? "SKILL.md" : item.folder + "/SKILL.md"
                        guard let data = try? await client.raw(base, ref: base.ref ?? "HEAD", path: path, limit: PackageFileReader.manifestLimit),
                              GitHash.blob(data) == item.blob,
                              let manifest = try? SkillManifest.read(data, fallback: item.folder.split(separator: "/").last.map(String.init) ?? base.repo)
                        else { return (item.folder, nil) }
                        return (item.folder, manifest)
                    }
                }
                for _ in 0..<min(6, items.count) { add() }
                var out: [String: SkillManifest] = [:]
                for await (folder, manifest) in group {
                    if let manifest { out[folder] = manifest }
                    add()
                }
                return out
            }
            cache.merge(fetched) { first, _ in first }
        }

        // Copies whose folder is gone.
        let gone = members.filter { $0.state == .notFound }
        if !gone.isEmpty {
            await read(folders)
            // Names are fully known only when every skill's manifest was read.
            let complete = folders.allSatisfy { cache[$0.folder] != nil }
            for status in gone {
                let candidate = status.candidate
                guard candidate.pathKnown else {
                    result.unverified.append(Unverified(candidate: candidate, reason: "Atlas never recorded which folder this skill came from."))
                    continue
                }
                // gh checks the latest release or default branch, whatever ref the copy came from. Missing
                // there doesn't mean missing from the ref it was installed from.
                if let record = candidate.gitHubCLI, record.ref != status.resolvedRef {
                    let checked = status.resolvedRef.map(GitHubCLIRecord.shortRef) ?? "the checked ref"
                    let installed = record.ref.map(GitHubCLIRecord.shortRef) ?? "an unrecorded ref"
                    result.unverified.append(Unverified(candidate: candidate, reason: "This skill isn’t in \(checked), but it was installed from \(installed), which Atlas didn’t check."))
                    continue
                }
                let path = candidate.reference.path
                if let reason = cannotVerifyDeletion(of: path, in: tree) {
                    result.unverified.append(Unverified(candidate: candidate, reason: reason))
                    continue
                }
                let wanted = normalized(candidate.lockEntry?.skillName ?? candidate.location.manifest.name)
                let matches = folders.map(\.folder).filter { folder in
                    let name = cache[folder]?.name ?? folder.split(separator: "/").last.map(String.init) ?? base.repo
                    return normalized(name) == wanted
                }
                if matches.count == 1 {
                    result.moved.append(Moved(candidate: candidate, oldPath: path, newPath: matches[0]))
                } else if matches.count > 1 {
                    result.unverified.append(Unverified(candidate: candidate, reason: "Several skills in the repository have this name, so Atlas can’t tell which one replaced it."))
                } else if !complete {
                    result.unverified.append(Unverified(candidate: candidate, reason: "Atlas couldn’t read every skill in the repository, so it can’t rule out a move."))
                } else {
                    result.removed.append(Removed(candidate: candidate, path: path, revision: tree.sha))
                }
            }
        }

        // Skills the repository has that aren't installed here.
        let installedFolders = Set(installed.compactMap { status -> String? in
            status.candidate.pathKnown ? status.candidate.reference.path : status.remotePath
        })
        let installedNames = Set(installed.map { normalized($0.candidate.lockEntry?.skillName ?? $0.candidate.location.manifest.name) })
        let open = folders.filter { !installedFolders.contains($0.folder) }
        await read(open)
        let fresh = open.compactMap { item -> NewSkill? in
            let manifest = cache[item.folder]
            let name = manifest?.name ?? item.folder.split(separator: "/").last.map(String.init) ?? base.repo
            guard !installedNames.contains(normalized(name)) else { return nil }
            var remote = source.remoteSkill(folder: item.folder, tree: tree.sha(of: item.folder))
            if let manifest { remote.apply(manifest) }
            return NewSkill(folder: item.folder, name: remote.name, description: remote.description, repository: base, remote: remote)
        }
        result.repositories.append(Repository(reference: base, newSkills: fresh.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending },
                                              incomplete: tree.truncated))
    }

    /// Folders with a `SKILL.md`, by the same rule `GitHubSource.list` uses (whole repository).
    static func skillFolders(in tree: GitTree) -> [(folder: String, blob: String)] {
        tree.tree.compactMap { entry in
            guard entry.type == "blob" else { return nil }
            if entry.path == "SKILL.md" { return ("", entry.sha) }
            guard entry.path.hasSuffix("/SKILL.md") else { return nil }
            return (String(entry.path.dropLast("/SKILL.md".count)), entry.sha)
        }
    }

    /// Why a missing folder may not really be deleted, or nil when the listing proves it is.
    static func cannotVerifyDeletion(of path: String, in tree: GitTree) -> String? {
        if tree.truncated {
            return "GitHub cut off this repository’s listing, so Atlas can’t tell what was deleted."
        }
        if tree.tree.contains(where: { $0.path == path }) {
            return "The folder is still there, but its SKILL.md isn’t."
        }
        // A link or submodule on the way to the folder hides what's inside it from the listing.
        var parts = path.split(separator: "/").map(String.init)
        while !parts.isEmpty {
            let prefix = parts.joined(separator: "/")
            if let entry = tree.tree.first(where: { $0.path == prefix }), entry.type == "commit" || entry.mode == "120000" {
                return "The folder sits behind a link or submodule, which Atlas can’t look inside."
            }
            parts.removeLast()
        }
        return nil
    }
}

/// Holds the trees an update check reads, so the analysis reuses them instead of fetching again.
final class TreeCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var trees: [String: Result<GitTree, Error>] = [:]

    func record(_ reference: GitHubReference, _ outcome: Result<GitTree, Error>) {
        lock.withLock { trees[UpstreamChanges.groupKey(reference)] = outcome }
    }

    var all: [String: Result<GitTree, Error>] { lock.withLock { trees } }
}

extension UpdateChecker {
    /// `check`, followed by the removed, moved and new skills in the repositories it read. Costs the
    /// same REST calls as `check`: the analysis reuses its listings.
    public func checkForChanges(
        _ candidates: [UpdateCandidate],
        didCheck: @Sendable ([UpdateStatus]) async -> Void = { _ in }
    ) async -> (statuses: [UpdateStatus], upstream: UpstreamChanges) {
        let collector = TreeCollector()
        let statuses = await check(candidates, didCheck: didCheck, didFetchTree: { collector.record($0, $1) })
        let upstream = await UpstreamChanges.analyze(statuses: statuses, trees: collector.all, client: client)
        return (statuses, upstream)
    }
}
