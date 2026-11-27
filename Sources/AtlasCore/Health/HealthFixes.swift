import Darwin
import Foundation

/// A fix that ran, with the copy of the folder taken first so it can be undone.
public struct AppliedHealthFix: Identifiable, Sendable {
    public var id: String { fix.id }
    public let fix: HealthFix
    /// The folder as it was before the fix. Nil for a broken link, which went to the Trash.
    public let backup: URL?
}

public struct HealthFixFailure: Identifiable, Sendable {
    public var id: String { folder.path }
    public let skillName: String
    public let folder: URL
    public let message: String
}

public struct HealthFixOutcome: Sendable {
    public let applied: [AppliedHealthFix]
    public let failures: [HealthFixFailure]
}

extension SkillLocation {
    /// Whether Health may edit this copy. Atlas fixes folders the person owns outright: personal and
    /// project copies that aren't links or plugin copies. Anything else would be overwritten by its
    /// source, or would change a folder shared with other copies. A copy that syncs through iCloud
    /// is fine: fixes edit files in place, and sync carries the edit to the other Macs.
    public var canBeFixedByAtlas: Bool {
        [.personal, .project].contains(scope) && !linked
    }
}

extension HealthItem {
    /// Whether Atlas may be able to fix this item, before planning anything. The plan itself, run
    /// on a trial copy, decides what is really offered.
    public func mayBeFixable(in skills: [Skill]) -> Bool {
        if kind == .brokenLink { return !paths.isEmpty }
        let locations = skills.lazy.flatMap(\.locations).filter { paths.contains($0.folder.path) && $0.canBeFixedByAtlas }
        if findings.contains(where: HealthFixPlanner.mayFix) { return !locations.isEmpty }
        return locations.contains { !scriptPins(in: $0).isEmpty }
    }
}

/// The last trial for each package folder, so checking Health again doesn't copy and re-check a
/// package that hasn't changed. One entry per folder keeps memory in step with the library.
final class HealthFixCache: @unchecked Sendable {
    struct Entry: Sendable {
        let key: String
        /// Nil when the trial found no safe fix.
        let fix: HealthFix?
    }

    private var entries: [String: Entry] = [:]
    private let lock = NSLock()

    /// The fingerprint covers every file and execute bit, so a trial stays valid while it matches.
    static func key(fingerprint: String, skillName: String, findingIDs: Set<String>) -> String {
        ([fingerprint, skillName] + findingIDs.sorted()).joined(separator: "|")
    }

    func value(for folder: URL, key: String) -> Entry? {
        lock.withLock { entries[folder.path].flatMap { $0.key == key ? $0 : nil } }
    }

    func store(_ fix: HealthFix?, for folder: URL, key: String) {
        lock.withLock { entries[folder.path] = Entry(key: key, fix: fix) }
    }
}

extension Library {
    static let maxFixablePackageBytes: Int64 = 64 * 1024 * 1024
    static let keptFixBackups = 30

    /// Plans fixes for `items`. Each package fix is first applied to a throwaway copy and checked
    /// again; only changes that clear a finding without adding a new warning are offered.
    nonisolated public func healthFixes(for items: [HealthItem], catalog: Catalog) -> [HealthFix] {
        healthFixes(for: items, catalog: catalog, downloadedPins: [:])
    }

    nonisolated func healthFixes(for items: [HealthItem], catalog: Catalog, downloadedPins: [HealthScriptPin: String]) -> [HealthFix] {
        var fixes: [HealthFix] = []
        var wanted: [String: (location: SkillLocation, name: String, findings: Set<String>)] = [:]
        let skills = Dictionary(catalog.skills.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var linksSeen: Set<String> = []
        for item in items {
            if item.kind == .brokenLink {
                for path in item.paths where Self.isBrokenLink(path) && linksSeen.insert(path).inserted {
                    let link = URL(fileURLWithPath: path)
                    var fix = HealthFix(target: .brokenLink, skillName: link.lastPathComponent, folder: link, fingerprint: nil,
                                        changes: ["Move the broken link `\((path as NSString).abbreviatingWithTildeInPath)` to the Trash"],
                                        operations: [], resolvedFindingIDs: [])
                    fix.resolvedItemIDs = [item.id]
                    fix.improvedItemIDs = [item.id]
                    fixes.append(fix)
                }
                continue
            }
            let ids = Set(item.findings.filter(HealthFixPlanner.mayFix).map(\.id))
            let pins = downloadedPins.keys.filter { $0.itemID == item.id }
            guard !ids.isEmpty || !pins.isEmpty else { continue }
            for skill in item.skillIDs.compactMap({ skills[$0] }) {
                for location in skill.locations where item.paths.contains(location.folder.path) && location.canBeFixedByAtlas {
                    let targets = ids.union(pins.filter { $0.folder == location.folder }.map(\.findingID))
                    guard !targets.isEmpty else { continue }
                    wanted[location.folder.path, default: (location, skill.displayName, [])].findings.formUnion(targets)
                }
            }
        }
        for (_, entry) in wanted.sorted(by: { $0.key < $1.key }) {
            let pins = downloadedPins.filter { $0.key.folder == entry.location.folder }
            guard var fix = Self.planPackageFix(folder: entry.location.folder, skillName: entry.name, findingIDs: entry.findings,
                                                cache: pins.isEmpty ? healthFixCache : nil, pins: pins) else { continue }
            let touched = items.filter { item in
                item.kind != .brokenLink && item.paths.contains(entry.location.folder.path)
                    && item.findings.contains { fix.resolvedFindingIDs.contains($0.id) }
            }
            fix.improvedItemIDs = Set(touched.map(\.id))
            fix.resolvedItemIDs = Set(touched.filter { $0.findings.allSatisfy { fix.resolvedFindingIDs.contains($0.id) } }.map(\.id))
            fixes.append(fix)
        }
        return fixes
    }

    /// Plans and trial-runs the fix for one package folder. With a cache, a package whose files
    /// haven't changed since its last trial isn't copied and checked again.
    nonisolated static func planPackageFix(folder: URL, skillName: String, findingIDs: Set<String>,
                                           cache: HealthFixCache? = nil, pins: [HealthScriptPin: String] = [:]) -> HealthFix? {
        guard let inventory = try? PackageScanner.inventory(of: folder), let fingerprint = inventory.fingerprint,
              inventory.totalBytes <= maxFixablePackageBytes else { return nil }
        let cacheKey = HealthFixCache.key(fingerprint: fingerprint, skillName: skillName, findingIDs: findingIDs)
        if let cached = cache?.value(for: folder, key: cacheKey) { return cached.fix }
        let currentPins = pins.filter { $0.key.fingerprint == fingerprint }
        let fix = planUncached(folder: folder, inventory: inventory, fingerprint: fingerprint, skillName: skillName,
                               findingIDs: findingIDs, pins: currentPins)
        cache?.store(fix, for: folder, key: cacheKey)
        return fix
    }

    private nonisolated static func planUncached(folder: URL, inventory: PackageInventory, fingerprint: String,
                                                 skillName: String, findingIDs: Set<String>,
                                                 pins: [HealthScriptPin: String]) -> HealthFix? {
        let before = PackageAnalysis.analyze(folder: folder, inventory: inventory)
        var targeted = before.findings.filter { findingIDs.contains($0.id) }

        // Compare what the checks say before and after, by kind of finding rather than by line,
        // since removing a comment moves every line below it.
        func signature(_ finding: Finding) -> String {
            let keysByEvidence: Set<FindingRule> = [.unrestrictedShell, .interpreterShell, .hiddenComment, .remotePipeToShell]
            let detail = keysByEvidence.contains(finding.rule) ? finding.evidence ?? "" : finding.title
            return "\(finding.rule.rawValue)|\(finding.file ?? "")|\(detail)"
        }
        let beforeCounts = Dictionary(grouping: before.findings, by: signature).mapValues(\.count)

        // A change that doesn't clear the finding it was planned for is dropped, and the rest are
        // planned again, so the list of changes only describes what the fix really does.
        var tried: (plan: HealthFixPlanner.Plan, resolved: Set<String>, pinFindings: [Finding])?
        let occupied = Set(inventory.entries.map { $0.path.lowercased() })
        for _ in 0..<3 {
            guard !targeted.isEmpty else { return nil }
            let plan = HealthFixPlanner.plan(root: folder, folderName: folder.lastPathComponent, findings: targeted,
                                             pins: pins, occupiedPaths: occupied)
            guard !plan.operations.isEmpty else { return nil }
            var resolved: Set<String>
            let pinFindings: [Finding]
            if let tried, tried.plan.operations == plan.operations {
                // Leaving out findings that had no change of their own plans the same edits.
                resolved = tried.resolved
                pinFindings = tried.pinFindings
            } else {
                guard let after = trial(plan.operations, on: folder) else { return nil }
                let addedPaths = Set(plan.operations.compactMap { operation -> String? in
                    if case .addScript(let path, _) = operation { return path }
                    return nil
                })
                guard addedPaths.isEmpty || (after.fingerprint != nil && addedPaths.isDisjoint(with: after.unscannedScriptPaths))
                else { return nil }
                pinFindings = after.findings.filter { $0.file.map(addedPaths.contains) == true }
                // The script contents were previously remote. Show their findings in the preview,
                // and continue to reject new problems in files that were already in the package.
                let afterGroups = Dictionary(grouping: after.findings.filter { $0.file.map(addedPaths.contains) != true }, by: signature)
                for (key, findings) in afterGroups
                where findings.contains(where: { $0.severity >= .warning }) && findings.count > beforeCounts[key, default: 0] {
                    return nil
                }
                resolved = []
                for (key, group) in Dictionary(grouping: targeted, by: signature) {
                    let cleared = beforeCounts[key, default: 0] - (afterGroups[key]?.count ?? 0)
                    resolved.formUnion(group.prefix(max(0, cleared)).map(\.id))
                }
            }
            resolved.formIntersection(targeted.map(\.id))
            guard !resolved.isEmpty else { return nil }
            if resolved.count == targeted.count {
                return HealthFix(target: .package, skillName: skillName, folder: folder, fingerprint: fingerprint,
                                 changes: plan.changes, operations: plan.operations, pinnedScriptFindings: pinFindings,
                                 resolvedFindingIDs: resolved)
            }
            tried = (plan, resolved, pinFindings)
            targeted = targeted.filter { resolved.contains($0.id) }
        }
        return nil
    }

    /// Runs `operations` on a copy of `folder` and analyses the result. The copy keeps the folder's
    /// name, which the name check compares against.
    private nonisolated static func trial(_ operations: [HealthFixOperation], on folder: URL) -> PackageAnalysis? {
        let scratch = FileManager.default.temporaryDirectory.appending(path: "atlas-fix-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: scratch) }
        let copy = scratch.appending(path: folder.lastPathComponent, directoryHint: .isDirectory)
        do {
            try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: false,
                                                    attributes: [.posixPermissions: 0o700])
            try FileManager.default.copyItem(at: folder, to: copy)
            for operation in operations {
                switch operation {
                case .rewrite(let path, _, let after):
                    try Data(after.utf8).write(to: copy.appending(path: path))
                case .addScript(let path, let text):
                    try createPinnedScript(path, text: text, in: copy)
                case .trash(let path):
                    try FileManager.default.removeItem(at: copy.appending(path: path))
                }
            }
            return try PackageAnalysis.analyze(folder: copy)
        } catch {
            return nil
        }
    }

    /// Applies each fix after checking its folder hasn't changed since it was planned, backing the
    /// folder up first. A fix that fails part way is rolled back from that backup.
    public func applyHealthFixes(_ fixes: [HealthFix]) -> HealthFixOutcome {
        applyHealthFixes(fixes, keepingBackups: Self.keptFixBackups)
    }

    func applyHealthFixes(_ fixes: [HealthFix], keepingBackups kept: Int) -> HealthFixOutcome {
        var applied: [AppliedHealthFix] = []
        var failures: [HealthFixFailure] = []
        var backups: [URL] = []
        for fix in fixes {
            do {
                applied.append(try apply(fix, backups: &backups))
            } catch {
                failures.append(HealthFixFailure(skillName: fix.skillName, folder: fix.folder, message: error.localizedDescription))
            }
        }
        // Pruned once, after the whole batch, so a large batch never deletes a backup that one of
        // its own fixes needs for Undo.
        if !backups.isEmpty { pruneFixBackups(keeping: kept, sparing: Set(backups.map(\.lastPathComponent))) }
        return HealthFixOutcome(applied: applied, failures: failures)
    }

    private func apply(_ fix: HealthFix, backups: inout [URL]) throws -> AppliedHealthFix {
        let manager = FileManager.default
        switch fix.target {
        case .brokenLink:
            guard Self.isBrokenLink(fix.folder.path) else {
                throw AtlasError("The link changed or its target came back. Choose Check Again.")
            }
            try manager.trashItem(at: URL(fileURLWithPath: fix.folder.path, isDirectory: false), resultingItemURL: nil)
            return AppliedHealthFix(fix: fix, backup: nil)
        case .package:
            let folder = fix.folder
            guard (try? PackageScanner.inventory(of: folder))?.fingerprint == fix.fingerprint else {
                throw AtlasError("This skill changed on disk after Atlas planned the fix. Choose Check Again, then fix it again.")
            }
            let backup = try backUp(folder)
            backups.append(backup.deletingLastPathComponent())
            do {
                for operation in fix.operations { try perform(operation, in: folder) }
            } catch {
                try? restore(folder, from: backup)
                throw error
            }
            return AppliedHealthFix(fix: fix, backup: backup)
        }
    }

    private func perform(_ operation: HealthFixOperation, in folder: URL) throws {
        switch operation {
        case .rewrite(let path, let before, let after):
            // Reads without following links, so a file swapped for a link isn't written through.
            guard let data = try? PackageFileReader.read(root: folder, path: path, limit: HealthFixPlanner.maxTextBytes),
                  HealthFixPlanner.decode(data) == before else {
                throw AtlasError("`\(path)` changed on disk. Choose Check Again, then fix it again.")
            }
            try Self.replaceContents(of: folder.appending(path: path), with: Data(after.utf8))
        case .addScript(let path, let text):
            try Self.createPinnedScript(path, text: text, in: folder)
        case .trash(let path):
            guard !path.isEmpty, !path.hasPrefix("/"), !path.split(separator: "/").contains("..") else {
                throw AtlasError("Atlas won’t remove `\(path)`: it isn’t inside the skill.")
            }
            let item = URL(fileURLWithPath: folder.appending(path: path).path, isDirectory: false)
            var info = stat()
            guard lstat(item.path, &info) == 0 else { return }
            try FileManager.default.trashItem(at: item, resultingItemURL: nil)
        }
    }

    /// Publishes the script through a directory descriptor so a link cannot redirect the write.
    /// Linking in the finished file atomically also refuses an existing destination.
    nonisolated static func createPinnedScript(_ path: String, text: String, in folder: URL) throws {
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 2, parts[0] == "scripts", parts[1].wholeMatch(of: /[a-z0-9_-]+\.sh/) != nil else {
            throw AtlasError("The pinned script must go in the skill’s scripts folder.")
        }
        let name = String(parts[1])
        func systemError() -> POSIXError { POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        let root = open(folder.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard root >= 0 else { throw systemError() }
        defer { close(root) }
        if mkdirat(root, "scripts", 0o755) != 0, errno != EEXIST { throw systemError() }
        let directory = openat(root, "scripts", O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard directory >= 0 else { throw systemError() }
        defer { close(directory) }

        let temporary = ".atlas-pin-\(UUID().uuidString)"
        let descriptor = openat(directory, temporary, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o644)
        guard descriptor >= 0 else { throw systemError() }
        defer { unlinkat(directory, temporary, 0) }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        try handle.write(contentsOf: Data(text.utf8))
        try handle.close()
        guard linkat(directory, temporary, directory, name, 0) == 0 else { throw systemError() }
    }

    /// Writes beside the file and renames over it, keeping the file's permissions.
    nonisolated static func replaceContents(of file: URL, with data: Data) throws {
        var info = stat()
        guard lstat(file.path, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else {
            throw AtlasError("`\(file.lastPathComponent)` isn’t a regular file.")
        }
        let temporary = file.deletingLastPathComponent().appending(path: ".atlas-fix-\(UUID().uuidString)")
        let descriptor = open(temporary.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, info.st_mode & 0o7777)
        guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        do {
            try handle.write(contentsOf: data)
            fchmod(descriptor, info.st_mode & 0o7777)
            try handle.synchronize()
            try handle.close()
            guard rename(temporary.path, file.path) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        } catch {
            unlink(temporary.path)
            throw error
        }
    }

    // MARK: Backups

    private var fixBackups: URL { stateDirectory.appending(path: "Backups/Fixes", directoryHint: .isDirectory) }

    /// Copies the folder into Atlas's backups, owner-only. Each backup gets its own folder, named
    /// by the time to the millisecond so names sort oldest first.
    private func backUp(_ folder: URL) throws -> URL {
        let manager = FileManager.default
        try manager.createDirectory(at: fixBackups, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let stamp = Date().formatted(.iso8601.year().month().day().time(includingFractionalSeconds: true).timeSeparator(.omitted))
        let container = fixBackups.appending(path: "\(stamp) \(UUID().uuidString.prefix(8))", directoryHint: .isDirectory)
        try manager.createDirectory(at: container, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        let backup = container.appending(path: folder.lastPathComponent, directoryHint: .isDirectory)
        try manager.copyItem(at: folder, to: backup)
        return backup
    }

    /// Keeps the most recent `kept` backups, and always the ones named in `current`.
    private func pruneFixBackups(keeping kept: Int, sparing current: Set<String>) {
        let manager = FileManager.default
        let older = ((try? manager.contentsOfDirectory(at: fixBackups, includingPropertiesForKeys: nil)) ?? [])
            .filter { !current.contains($0.lastPathComponent) }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        for old in older.dropLast(max(0, kept - current.count)) { try? manager.removeItem(at: old) }
    }

    /// Puts the folder back the way it was before the fix. The fixed version goes to the Trash.
    public func undoHealthFix(_ applied: AppliedHealthFix) throws {
        guard let backup = applied.backup, FileManager.default.fileExists(atPath: backup.path) else {
            throw AtlasError(applied.fix.target == .brokenLink
                ? "The link is in the Trash. Open the Trash and choose Put Back to restore it."
                : "The backup for this fix is gone, so it can’t be undone.")
        }
        try restore(applied.fix.folder, from: backup)
    }

    private func restore(_ folder: URL, from backup: URL) throws {
        let manager = FileManager.default
        let staged = folder.deletingLastPathComponent().appending(path: ".atlas-restore-\(UUID().uuidString)", directoryHint: .isDirectory)
        let replaced = FileIdentity(folder)
        try manager.copyItem(at: backup, to: staged)
        do {
            if manager.fileExists(atPath: folder.path) {
                try manager.trashItem(at: URL(fileURLWithPath: folder.path, isDirectory: false), resultingItemURL: nil)
            }
            try manager.moveItem(at: staged, to: folder)
        } catch {
            try? manager.removeItem(at: staged)
            throw error
        }
        followRestoredFolder(folder, replacing: replaced)
    }

    /// The restored folder is a new folder with the old contents, so its own receipt and those of
    /// links to it (a linked install) move over to it.
    private func followRestoredFolder(_ folder: URL, replacing old: FileIdentity?) {
        guard let old, let identity = FileIdentity(folder), var history = try? loadHistory() else { return }
        let key = folder.appending(path: "SKILL.md").path
        var changed = false
        if let seen = history.locations[key], seen.identity == old {
            history.locations[key] = Seen(identity: identity, firstSeen: seen.firstSeen, installation: seen.installation)
            changed = true
        }
        if syncLinkedReceipts(to: folder, replacing: old, identity: identity, installation: nil, history: &history) { changed = true }
        if changed { try? saveHistory(history) }
    }

    // MARK: Links

    /// A symbolic link whose target no longer exists.
    nonisolated static func isBrokenLink(_ path: String) -> Bool {
        var info = stat()
        guard lstat(path, &info) == 0, (info.st_mode & S_IFMT) == S_IFLNK else { return false }
        return stat(path, &info) != 0
    }
}
