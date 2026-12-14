import Foundation

/// Keeps the `skills` CLI lock in step with the files Atlas puts on disk. Without this, `skills check`
/// compares the new files with the old lock entry and reports an update that was already applied.
///
/// None of this can fail an update or a restore. By the time it runs the folder has been swapped, so a
/// lock that can't be written only produces a note in the result.
extension Library {
    func cliLockTarget(for folder: URL) -> SkillsCLILockTarget? {
        SkillsCLILockWriter.locate(folder: folder, home: discovery.home, globalLock: discovery.globalSkillLock)
    }

    /// The lock fields of the copy at `folder`, to save with a backup.
    func cliLockSnapshot(for folder: URL) -> SkillsCLILockSnapshot? {
        cliLockTarget(for: folder).flatMap(SkillsCLILockWriter.snapshot)
    }

    /// After an update: the new folder hash (global) or file hash (project), the new commit and,
    /// in the global lock, the update time.
    func syncCLILock(afterUpdating folder: URL, plan: UpdatePlan) -> SkillsCLILockSync {
        guard let target = cliLockTarget(for: folder) else { return .notTracked }
        let reference = plan.status.candidate.reference
        return Self.writeCLILock(target, folder: folder, commit: plan.staged.provenance.commit,
                                 tree: plan.staged.provenance.tree ?? plan.status.remoteTree,
                                 noTree: "GitHub didn’t report a folder hash for the new version.",
                                 noHash: "Atlas couldn’t hash the new files.") { entry in
            Self.cliLockSourceProblem(entry, owner: reference.owner, repo: reference.repo)
        }
    }

    /// After a website update: the new digest in both locks, the update time in the global lock and the
    /// new file hash in a project lock. A website entry has no tree hash or commit, and keeps none, as
    /// the CLI writes it (`skillFolderHash: ""`).
    func syncCLILock(afterUpdating folder: URL, website plan: WellKnownUpdatePlan) -> SkillsCLILockSync {
        guard let target = cliLockTarget(for: folder) else { return .notTracked }
        guard let digest = plan.staged.provenance.contentHash else {
            return .skipped("The site listed no checksum for the new version.")
        }
        var changes: [(String, String?)]
        switch target.scope {
        case .global:
            changes = [("updatedAt", SkillsCLILockWriter.timestamp(Date())), ("wellKnownDigest", digest)]
        case .project:
            guard let hash = try? SkillsCLILock.computedHash(of: folder) else { return .skipped("Atlas couldn’t hash the new files.") }
            changes = [("computedHash", hash), ("wellKnownDigest", digest)]
        }
        let site = WellKnownSource.url(plan.status.candidate.address)?.host()?.lowercased()
        return SkillsCLILockWriter.edit(target, changes: changes) { entry in
            Self.cliLockWebsiteProblem(entry, site: site)
        }
    }

    /// Why Atlas shouldn't write a website digest into `entry`: it has to be a website entry for the same site.
    static func cliLockWebsiteProblem(_ entry: OrderedJSON, site: String?) -> String? {
        guard entry.string("sourceType") == "well-known" else {
            return "The Skills CLI lock lists this skill with a source type Atlas doesn’t update, so it was left alone."
        }
        let listed = (entry.string("sourceBaseUrl") ?? entry.string("sourceUrl")).flatMap { WellKnownSource.url($0)?.host()?.lowercased() }
        if let site, let listed, site != listed {
            return "The Skills CLI lock lists a different site for this skill than the one Atlas updated from, so it was left alone."
        }
        return nil
    }

    /// After a restore: the values saved with the backup, or, for a backup without them, values worked
    /// out from the restored files. A commit that can't be known is removed, as the CLI does.
    func syncCLILock(afterRestoring folder: URL, from version: BackupVersion) -> SkillsCLILockSync {
        guard let target = cliLockTarget(for: folder) else { return .notTracked }
        if let snapshot = version.lock, snapshot.scope == target.scope.rawValue {
            return SkillsCLILockWriter.edit(target, changes: SkillsCLILockWriter.changes(restoring: snapshot, scope: target.scope))
        }
        return Self.writeCLILock(target, folder: folder, commit: version.receipt?.provenance?.commit,
                                 tree: try? GitHash.tree(of: version.packageFolder),
                                 noTree: "Atlas couldn’t work out the folder hash of the restored files.",
                                 noHash: "Atlas couldn’t hash the restored files.")
    }

    /// Writes the lock fields for the files now at `folder`: the folder hash and update time in the
    /// global lock, the file hash in a project lock, and the commit in both. When the hash can't be
    /// worked out, nothing is written and the matching reason is returned.
    private static func writeCLILock(
        _ target: SkillsCLILockTarget, folder: URL, commit: String?, tree: @autoclosure () -> String?,
        noTree: String, noHash: String, check: (OrderedJSON) -> String? = { _ in nil }
    ) -> SkillsCLILockSync {
        let snapshot: SkillsCLILockSnapshot
        switch target.scope {
        case .global:
            guard let tree = tree() else { return .skipped(noTree) }
            snapshot = SkillsCLILockSnapshot(scope: target.scope.rawValue, name: target.name, skillFolderHash: tree,
                                             computedHash: nil, commit: commit, updatedAt: SkillsCLILockWriter.timestamp(Date()))
        case .project:
            guard let hash = try? SkillsCLILock.computedHash(of: folder) else { return .skipped(noHash) }
            snapshot = SkillsCLILockSnapshot(scope: target.scope.rawValue, name: target.name, skillFolderHash: nil,
                                             computedHash: hash, commit: commit, updatedAt: nil)
        }
        return SkillsCLILockWriter.edit(target, changes: SkillsCLILockWriter.changes(restoring: snapshot, scope: target.scope), check: check)
    }

    /// Why Atlas shouldn't write the new hashes into `entry`: it has to be a GitHub entry for the
    /// repository the update came from.
    static func cliLockSourceProblem(_ entry: OrderedJSON, owner: String, repo: String) -> String? {
        let wanted = "\(owner)/\(repo)".lowercased()
        let source = entry.string("source")?.lowercased() ?? ""
        var url = (entry.string("sourceUrl") ?? "").lowercased()
        // Only a trailing ".git" is a suffix. A repository such as `octo/site.github.io` has ".git" inside its name.
        while url.hasSuffix("/") { url.removeLast() }
        if url.hasSuffix(".git") { url.removeLast(4) }
        guard entry.string("sourceType") == "github" else {
            return "The Skills CLI lock lists this skill with a source type Atlas doesn’t update, so it was left alone."
        }
        guard source == wanted || url.hasSuffix("/" + wanted) else {
            return "The Skills CLI lock lists a different source for this skill than the one Atlas updated from, so it was left alone."
        }
        return nil
    }
}
