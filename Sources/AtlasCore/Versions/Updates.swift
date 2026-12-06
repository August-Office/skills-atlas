import Foundation

/// A copy Atlas can check for updates, with what it knows about the copy's origin.
public struct UpdateCandidate: Identifiable, Sendable {
    public var id: String { location.id }
    public let location: SkillLocation
    /// Repository and ref. `path` is empty when the folder inside the repository isn't recorded;
    /// the checker then looks for a single folder with the skill's name.
    public let reference: GitHubReference
    public let pathKnown: Bool
    /// Tree SHA recorded at install: from an Atlas receipt or the `skills` CLI's `skillFolderHash`.
    public let recordedTree: String?
    public let installedFingerprint: String?
    public let lockEntry: SkillsCLILockEntry?
    /// What `gh skill install` wrote into SKILL.md, when GitHub CLI installed the copy.
    public var gitHubCLI: GitHubCLIRecord? = nil
}

public enum LocalModificationState: Sendable, Hashable {
    case unmodified
    case modified
    /// Atlas has no record of what was installed, so it can't tell. Treated like `modified`.
    case unknown
}

public struct UpdateStatus: Identifiable, Sendable {
    public enum State: Sendable, Hashable {
        case upToDate
        case updateAvailable
        /// The repository no longer has this skill at the recorded place.
        case notFound
        case failed(String)
        /// Installed with `gh skill install --pin`. Not checked, like `gh skill update` does.
        case pinned(String)
    }

    public var id: String { candidate.id }
    public let candidate: UpdateCandidate
    public let state: State
    public let remotePath: String?
    public let remoteTree: String?
    public let localModifications: LocalModificationState
    /// For a GitHub CLI copy: the ref checked, as gh records it (`refs/tags/v2`, `refs/heads/main`).
    public internal(set) var resolvedRef: String? = nil

    /// What Update All Without Local Changes installs: a newer version for a copy known to be unedited.
    public var isUpdateWithoutLocalChanges: Bool { state == .updateAvailable && localModifications == .unmodified }
}

/// A reviewed update: the staged new version, what changes, and whether local edits are at stake.
public struct UpdatePlan: Sendable {
    public let status: UpdateStatus
    public let staged: StagedPackage
    /// Current copy → new version, file by file and line by line.
    public let difference: PackageDifference
    public let localFingerprint: String
    public let localModifications: LocalModificationState
    /// True for a `gh skill` copy whose SKILL.md metadata Atlas can't edit line by line. The update then
    /// lands without gh's keys, so gh no longer recognises the copy and Atlas manages its updates.
    public let dropsGitHubCLIMetadata: Bool

    public var location: SkillLocation { status.candidate.location }
    /// True when applying needs `.overwriteLocalChanges` or `.keepBoth`.
    public var requiresDecision: Bool { localModifications != .unmodified }
    /// Keep a permanent backup whenever the current copy may contain local changes.
    public var decisionPreservingLocalChanges: UpdateDecision { requiresDecision ? .keepBoth : .update }
}

/// A reviewed update from either kind of source, so one review sheet and one apply path serve both.
public enum ReviewedUpdate: Sendable {
    case github(UpdatePlan)
    case website(WellKnownUpdatePlan)

    public var location: SkillLocation {
        switch self {
        case .github(let plan): plan.location
        case .website(let plan): plan.location
        }
    }
    public var staged: StagedPackage {
        switch self {
        case .github(let plan): plan.staged
        case .website(let plan): plan.staged
        }
    }
    public var difference: PackageDifference {
        switch self {
        case .github(let plan): plan.difference
        case .website(let plan): plan.difference
        }
    }
    public var localFingerprint: String {
        switch self {
        case .github(let plan): plan.localFingerprint
        case .website(let plan): plan.localFingerprint
        }
    }
    public var localModifications: LocalModificationState {
        switch self {
        case .github(let plan): plan.localModifications
        case .website(let plan): plan.localModifications
        }
    }
    /// `owner/repo`, or the site's host.
    public var sourceName: String {
        switch self {
        case .github(let plan): "\(plan.status.candidate.reference.owner)/\(plan.status.candidate.reference.repo)"
        case .website(let plan): plan.status.candidate.siteName
        }
    }
    public var dropsGitHubCLIMetadata: Bool {
        if case .github(let plan) = self { plan.dropsGitHubCLIMetadata } else { false }
    }
    public var requiresDecision: Bool { localModifications != .unmodified }
    public var decisionPreservingLocalChanges: UpdateDecision { requiresDecision ? .keepBoth : .update }
}

public enum UpdateDecision: Sendable {
    /// Only allowed when the copy has no local modifications.
    case update
    /// Back up the modified copy (pruned like any backup) and replace it.
    case overwriteLocalChanges
    /// Keep the modified copy as a pinned backup that's never pruned, then replace it. The edits
    /// stay available to compare with and restore.
    case keepBoth
}

public struct UpdateOutcome: Sendable {
    public let backup: BackupVersion
    public let receipt: InstallReceipt?
    /// What happened to the `skills` CLI lock entry for this copy.
    public let lock: SkillsCLILockSync
    /// The copy was a `gh skill` install and now lacks gh's metadata, so gh no longer recognises it.
    public let droppedGitHubCLIMetadata: Bool
}

/// Checks GitHub-sourced copies for updates. Only runs when the person asks.
///
/// `check` costs one REST call per repository and ref, however many skills come from it, and stops
/// at the first rate-limit error (the rest are marked failed with the reset time). `plan` downloads
/// one skill for review. Nothing is applied here; `Library.applyUpdate` does that.
public struct UpdateChecker: Sendable {
    public let client: GitHubClient

    public init(client: GitHubClient) { self.client = client }

    public func check(
        _ candidates: [UpdateCandidate],
        didCheck: @Sendable ([UpdateStatus]) async -> Void = { _ in },
        didFetchTree: @Sendable (GitHubReference, Result<GitTree, Error>) -> Void = { _, _ in }
    ) async -> [UpdateStatus] {
        var results: [String: UpdateStatus] = [:]
        // GitHub CLI copies follow the ref gh would, which costs a lookup per repository first.
        let (settled, refs, limited) = await resolveGitHubCLI(candidates)
        for result in settled { results[result.id] = result }
        if !settled.isEmpty { await didCheck(settled) }
        func reference(_ candidate: UpdateCandidate) -> GitHubReference {
            guard let ref = refs[candidate.id] else { return candidate.reference }
            let base = candidate.reference
            return GitHubReference(owner: base.owner, repo: base.repo, ref: GitHubCLIRecord.shortRef(ref), path: base.path) ?? base
        }
        let groups = Dictionary(grouping: candidates.filter { results[$0.id] == nil }) { candidate in
            let reference = reference(candidate)
            let repository = "\(reference.owner)/\(reference.repo)".lowercased()
            return "\(repository)@\(reference.ref ?? "")"
        }
        var stop = limited
        for key in groups.keys.sorted() {
            let members = groups[key]!
            var batch: [UpdateStatus]
            if let stop {
                batch = members.map { failed($0, stop) }
            } else {
                do {
                    let tree = try await client.tree(reference(members[0]))
                    didFetchTree(reference(members[0]), .success(tree))
                    batch = members.map { status($0, tree: tree) }
                    for index in batch.indices where batch[index].candidate.gitHubCLI != nil {
                        batch[index].resolvedRef = refs[batch[index].id]
                        // Past the rate limit a copy keeps `unknown`, and later groups aren't requested.
                        guard stop == nil else { continue }
                        do {
                            batch[index] = try await refineGitHubCLI(batch[index])
                        } catch {
                            stop = error.localizedDescription
                        }
                    }
                } catch {
                    didFetchTree(reference(members[0]), .failure(error))
                    let message = error.localizedDescription
                    if error is GitHubRateLimitError { stop = message }
                    batch = members.map { failed($0, message) }
                }
            }
            for result in batch { results[result.id] = result }
            await didCheck(batch)
        }
        return candidates.compactMap { results[$0.id] }
    }

    func failed(_ candidate: UpdateCandidate, _ message: String) -> UpdateStatus {
        UpdateStatus(candidate: candidate, state: .failed(message), remotePath: nil, remoteTree: nil,
                     localModifications: Self.localModifications(candidate))
    }

    func status(_ candidate: UpdateCandidate, tree: GitTree) -> UpdateStatus {
        let local = Self.localModifications(candidate)
        let path: String?
        if candidate.pathKnown {
            path = candidate.reference.path
        } else {
            let name = candidate.lockEntry?.skillName ?? candidate.location.manifest.name
            let matches = tree.tree.filter { $0.type == "blob" && ($0.path == name + "/SKILL.md" || $0.path.hasSuffix("/" + name + "/SKILL.md")) }
            path = matches.count == 1 ? String(matches[0].path.dropLast("/SKILL.md".count)) : nil
        }
        guard let path, let remote = tree.sha(of: path) else {
            return UpdateStatus(candidate: candidate, state: .notFound, remotePath: path, remoteTree: nil, localModifications: local)
        }
        let baseline = candidate.recordedTree ?? (try? GitHash.tree(of: candidate.location.folder)) ?? nil
        return UpdateStatus(candidate: candidate, state: baseline == remote ? .upToDate : .updateAvailable,
                            remotePath: path, remoteTree: remote, localModifications: local)
    }

    static func localModifications(_ candidate: UpdateCandidate, fingerprint: String? = nil) -> LocalModificationState {
        if let installed = candidate.installedFingerprint, let current = fingerprint ?? candidate.location.fingerprint {
            return installed == current ? .unmodified : .modified
        }
        // gh rewrites SKILL.md, so its tree only matches without the keys gh added.
        if let record = candidate.gitHubCLI {
            guard let tree = record.tree else { return .unknown }
            return GitHubCLIFrontmatter.matchesWithoutMetadata(candidate.location.folder, tree: tree) ? .unmodified : .unknown
        }
        if let recorded = candidate.recordedTree, let local = try? GitHash.tree(of: candidate.location.folder) {
            return recorded == local ? .unmodified : .modified
        }
        if let recorded = candidate.lockEntry?.computedHash, !recorded.isEmpty,
           let local = try? SkillsCLILock.computedHash(of: candidate.location.folder) {
            return recorded == local ? .unmodified : .modified
        }
        return .unknown
    }

    /// Downloads the new version and compares it with the current copy.
    public func plan(_ status: UpdateStatus) async throws -> UpdatePlan {
        let candidate = status.candidate
        guard let path = status.remotePath, status.state == .updateAvailable || status.state == .upToDate else {
            throw AtlasError("There’s no newer version to download.")
        }
        guard let target = GitHubReference(owner: candidate.reference.owner, repo: candidate.reference.repo,
                                           ref: status.resolvedRef.map(GitHubCLIRecord.shortRef) ?? candidate.reference.ref, path: path)
        else { throw AtlasError("The recorded source isn’t a valid GitHub location.") }
        var staged = try await GitHubSource.stage(target, client: client)
        var dropsMetadata = false
        if let record = candidate.gitHubCLI {
            // Keep gh's record in step, so `gh skill update` sees the new version. Part of the reviewed diff.
            (staged, dropsMetadata) = try await Self.withGitHubCLIMetadata(staged, record: record, ref: status.resolvedRef, path: path)
        }
        let inventory = try PackageScanner.inventory(of: candidate.location.folder)
        guard let fingerprint = inventory.fingerprint else { throw AtlasError("Atlas can’t fingerprint the current copy.") }
        try inventory.validateReplacementTarget()
        let difference = try PackageComparison.compare(old: candidate.location.folder, new: staged.folder)
        var local = Self.localModifications(candidate, fingerprint: fingerprint)
        // The check may have settled a gh copy online. It still holds while the files are the ones scanned.
        if local == .unknown, candidate.gitHubCLI != nil, fingerprint == candidate.location.fingerprint {
            local = status.localModifications
        }
        return UpdatePlan(status: status, staged: staged, difference: difference, localFingerprint: fingerprint,
                          localModifications: local, dropsGitHubCLIMetadata: dropsMetadata)
    }
}

extension Library {
    /// Installs a staged package after review. The fingerprint is checked again while copying.
    public func install(_ staged: StagedPackage, agent: Agent, project: URL?) throws -> String {
        try install(manifest: staged.manifest, agent: agent, project: project, origin: staged.origin,
                    reviewedFingerprint: staged.fingerprint, provenance: staged.provenance) { staging in
            try FileManager.default.copyItem(at: staged.folder, to: staging)
            try PackageScanner.removeExcludedEntries(in: staging)
        }
    }

    /// Copies Atlas can check for updates: those with a GitHub provenance in their receipt, legacy
    /// receipts from skills.sh or GitHub links, copies the `skills` CLI installed from GitHub, and
    /// copies GitHub CLI installed from github.com.
    public func updateCandidates(in skills: [Skill], project: URL? = nil) -> [UpdateCandidate] {
        let history = try? loadHistory()
        let locks = skillsCLIEntries(project: project)
        let locksByFolder = Dictionary(locks.map { ($0.folder.resolvingSymlinksInPath().standardizedFileURL.path, $0) },
                                       uniquingKeysWith: { _, project in project })
        var seenFolders = Set<String>()
        var candidates: [UpdateCandidate] = []
        for location in skills.flatMap(\.locations) where [.personal, .project].contains(location.scope) {
            let resolved = location.resolvedFolder.standardizedFileURL.path
            guard !location.linked, seenFolders.insert(resolved).inserted else { continue }
            let receipt = receipt(for: location, history: history)
            let lock = locksByFolder[resolved]
            // gh's record counts only when nothing ranked above it claims the copy, as in
            // `installAttribution`: an Atlas (or iCloud) install, or a Skills CLI lock entry that isn't
            // gh's own. A receipt from an Atlas update of a gh copy doesn't make it Atlas's.
            let gh = location.gitHubCLI.flatMap { record -> GitHubCLIRecord? in
                guard record.github != nil, receipt?.originalInstaller == nil else { return nil }
                if let lock, !record.recorded(by: lock) { return nil }
                return record
            }
            if let reference = receipt?.provenance?.github, gh == nil {
                candidates.append(UpdateCandidate(location: location, reference: reference, pathKnown: receipt?.provenance?.path != nil,
                                                  recordedTree: receipt?.provenance?.tree, installedFingerprint: receipt?.fingerprint,
                                                  lockEntry: nil))
            } else if let lock, gh == nil, let reference = lock.provenance.github {
                candidates.append(UpdateCandidate(location: location, reference: reference, pathKnown: lock.sourceFolder != nil,
                                                  recordedTree: lock.provenance.tree, installedFingerprint: nil, lockEntry: lock))
            } else if let gh, let reference = gh.github {
                // An Atlas receipt for the same version gives an exact fingerprint to compare.
                let fingerprint = receipt?.provenance?.tree == gh.tree ? receipt?.fingerprint : nil
                candidates.append(UpdateCandidate(location: location, reference: reference, pathKnown: gh.path != nil,
                                                  recordedTree: gh.tree, installedFingerprint: fingerprint, lockEntry: nil,
                                                  gitHubCLI: gh))
            } else if let key = location.provenance, key.hasPrefix("github.com/"),
                      // A source read only from a gh record that another installer outranks isn't one to update from.
                      receipt != nil || location.gitHubCLI == nil || location.origin != location.gitHubCLI?.origin,
                      let reference = GitHubReference(String(key.dropFirst("github.com/".count))) {
                candidates.append(UpdateCandidate(location: location, reference: reference, pathKnown: false,
                                                  recordedTree: nil, installedFingerprint: receipt?.fingerprint, lockEntry: nil))
            }
        }
        return candidates
    }

    /// Applies a reviewed update. The current package is backed up first, then the new version is
    /// staged next to it, checked against the reviewed fingerprint, and swapped in atomically. If
    /// anything fails, the current folder is untouched.
    @discardableResult
    public func applyUpdate(_ plan: UpdatePlan, decision: UpdateDecision, policy: BackupPolicy = .standard) throws -> UpdateOutcome {
        try applyUpdate(.github(plan), decision: decision, policy: policy)
    }

    /// The same for an update from a website.
    @discardableResult
    public func applyUpdate(_ plan: WellKnownUpdatePlan, decision: UpdateDecision, policy: BackupPolicy = .standard) throws -> UpdateOutcome {
        try applyUpdate(.website(plan), decision: decision, policy: policy)
    }

    @discardableResult
    public func applyUpdate(_ update: ReviewedUpdate, decision: UpdateDecision, policy: BackupPolicy = .standard) throws -> UpdateOutcome {
        if update.requiresDecision && decision == .update {
            throw AtlasError(update.localModifications == .modified
                ? "This copy has local changes. Choose Overwrite or Keep Both."
                : "Atlas can’t tell whether this copy has local changes. Choose Overwrite or Keep Both.")
        }
        let location = update.location
        let staged = update.staged
        let target = try replaceableFolder(location)
        let inventory = try PackageScanner.inventory(of: target)
        guard inventory.fingerprint == update.localFingerprint else {
            throw AtlasError("This copy changed after you reviewed the update. Check for updates again.")
        }
        try inventory.validateReplacementTarget()
        var history = try loadHistory()
        let key = target.appending(path: "SKILL.md").path
        let previous = history.locations[key]
        let installed = previous?.identity == FileIdentity(target) ? previous?.installation : nil
        let reason: BackupVersion.Reason = switch decision {
        case .update: .update
        case .overwriteLocalChanges: .overwrite
        case .keepBoth: .keepBoth
        }
        let backup = try backups.save(target, name: location.manifest.name, fingerprint: update.localFingerprint, reason: reason,
                                      pinned: decision == .keepBoth, receipt: installed.map(InstallReceipt.init),
                                      version: location.manifest.version, lock: cliLockSnapshot(for: target))
        let now = Date()
        let installation = Installation(
            date: installed?.date ?? now, source: staged.origin, fingerprint: staged.fingerprint,
            provenance: staged.provenance, updated: now, restoredFrom: nil,
            installer: installed.map(InstallReceipt.init)?.originalInstaller
        )
        try replacePackage(at: target, with: staged.folder, expectedNew: staged.fingerprint,
                           expectedOld: update.localFingerprint, installation: installation,
                           firstSeen: previous?.firstSeen ?? now, history: &history)
        let lock = switch update {
        case .github(let plan): syncCLILock(afterUpdating: target, plan: plan)
        case .website(let plan): syncCLILock(afterUpdating: target, website: plan)
        }
        backups.prune(policy, keeping: [backup.id])
        return UpdateOutcome(backup: backup, receipt: InstallReceipt(installation), lock: lock,
                             droppedGitHubCLIMetadata: update.dropsGitHubCLIMetadata)
    }
}
