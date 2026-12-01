import Darwin
import Foundation
import SystemConfiguration

/* ─────────────────────────────────────────────────────────
 * iCLOUD SYNC
 *
 * One file per skill in `iCloud Drive/Skills Atlas/Skills/<name>.atlasskill`, whichever agents use
 * it. Each Mac keeps a receipt per synced skill: the local folder and the digest both sides had
 * when they last matched. Each pass compares the local folder, the iCloud file and the receipt:
 *
 *   only iCloud changed      back up the local copy, then install the iCloud one
 *   only this Mac changed    upload the local copy
 *   both changed             leave both, report a conflict to resolve
 *   local folder gone        list it under Removed from This Mac; Restore brings it back
 *   new to this Mac          install it where the sending Mac had it, and link the agents
 *                            it used that don't read that folder
 *
 * Removing a skill from every Mac leaves `Skills/<name>.removed`, naming the digest that was
 * removed. Another Mac moves its copy to the Trash only while it still has that digest; a copy
 * changed there is kept and stops syncing. Every Mac stops sharing the name automatically, so the
 * removal isn't undone by a Mac that still has it. Markers go after 30 days.
 *
 * The first format kept one file per agent (`<agent>--<name>.atlasskill`) in the folder's root,
 * so one skill could sync as several diverging copies. Each pass moves those files to the current
 * format first; see `migrateFirstFormat`.
 * ───────────────────────────────────────────────────────── */

public struct ICloudSyncReport: Equatable, Sendable {
    /// Skills in iCloud.
    public let count: Int
    public let downloading: Int
    public let issues: [String]
    public let libraryChanged: Bool
    public let removedCopies: [ICloudSkillCopy]
    /// Skills that changed on this Mac and in iCloud since they last matched. Atlas leaves both
    /// alone until the person chooses one.
    public var conflicts: [ICloudConflict] = []
    /// Skills this pass moved from the first iCloud format.
    public var migrated = 0
    /// Where each skill in iCloud stands on this Mac, by name.
    public var states: [String: ICloudSkillState] = [:]
    /// Names nobody wants shared automatically: stopped or removed on some Mac, or left unchecked here.
    public var stopped: Set<String> = []
    /// Skills this pass moved to the Trash because another Mac removed them everywhere.
    public var removedElsewhere: [String] = []
    /// Skills two Macs wrote to iCloud at the same moment. Atlas kept the newest and saved the
    /// others to Earlier Versions on this Mac.
    public var settledFileConflicts: [String] = []
    /// Where those went in the Trash.
    var trashedItems: [URL] = []
}

/// Where a synced skill stands on this Mac.
public enum ICloudSkillState: Sendable, Equatable {
    case synced
    /// This Mac's latest copy hasn't reached iCloud yet.
    case uploading
    /// The iCloud copy hasn't reached this Mac yet.
    case downloading
    /// Changed here and on another Mac; see `ICloudConflict`.
    case conflict
    /// Removed from this Mac; still in iCloud for the others.
    case removedHere
    /// Sync failed for this skill; the report's issues say why.
    case needsAttention
}

/// One skill in the list of skills to sync: the folder that would sync, and whether it does.
public struct ICloudSyncChoice: Identifiable, Sendable {
    public var id: String { name }
    public let name: String
    /// The folder that syncs, or would.
    public let location: SkillLocation
    /// Synced from this Mac or to it.
    public let isSynced: Bool
    /// Kept out of automatic sharing.
    public let isStopped: Bool
    /// Inside another folder in a skills folder, such as a plugin's bundled skills. Automatic
    /// sharing leaves these out, because other Macs usually have no such folder.
    public let isNested: Bool
}

/// A skill whose copy on this Mac and copy in iCloud both changed since the last sync.
public struct ICloudConflict: Identifiable, Equatable, Sendable {
    /// The receipt key, which identifies the synced skill.
    public let id: String
    public let name: String
    /// The folder on this Mac.
    public let path: String
    /// The Mac that last changed the iCloud copy, and when, when the file says.
    public let changedBy: String?
    public let changedAt: Date?
    /// What each side held when the conflict was found. Resolving checks neither has changed since.
    let localDigest: String
    let remoteDigest: String
}

/// Which side of an iCloud conflict to keep.
public enum ICloudConflictChoice: Sendable {
    /// Upload this Mac's copy, replacing the one in iCloud.
    case thisMac
    /// Install the iCloud copy here. This Mac's copy is backed up first.
    case iCloud
}

/// What sharing every personal skill did: how many new skills went to iCloud, and which couldn't, with why.
public struct ICloudShareSummary: Sendable {
    public let added: Int
    public let skipped: [String]
}

/// Written in place of a skill removed from every Mac.
struct CloudRemoval: Codable {
    /// The files that were removed. A Mac whose copy still has them moves it to the Trash.
    let digest: String
    let removedBy: String?
    let removedAt: Date

    static let suffix = ".removed"
    static let lifetime: TimeInterval = 30 * 24 * 3600

    /// The skill a marker file stands for, or nil when it isn't one.
    static func name(of filename: String) -> String? {
        guard filename.hasSuffix(suffix) else { return nil }
        let name = String(filename.dropLast(suffix.count))
        return isInstallableSkillName(name) ? name : nil
    }
}

/// A synced skill removed from this Mac. It stays in iCloud for the other Macs, and Restore brings it back here.
public struct ICloudSkillCopy: Identifiable, Equatable, Sendable {
    /// The receipt key.
    public let id: String
    public let name: String
    /// Where it was on this Mac, and where Restore puts it.
    public let path: String
}

extension Library.History {
    /// The receipt of `folder` while it syncs: not removed from this Mac.
    func activeICloudReceipt(at folder: URL) -> (key: String, receipt: Library.CloudReceipt)? {
        let path = folder.standardizedFileURL.path
        return iCloud?.first { $0.value.path == path && $0.value.removedLocally != true }.map { ($0.key, $0.value) }
    }

    mutating func recordICloud(_ key: String, path: String, digest: String) {
        iCloud = (iCloud ?? [:]).merging([key: Library.CloudReceipt(path: path, digest: digest)]) { $1 }
    }

    /// Receipts used to share one dictionary, current ones under `Skills/<name>.atlasskill` and
    /// first-format ones under `<agent>--<name>.atlasskill`. Splits them as the history loads.
    mutating func separateICloudFormats() {
        let prefix = CloudSkillFile.folderName + "/"
        func name(_ key: String) -> String? {
            key.hasPrefix(prefix) ? CloudSkillFile.name(of: String(key.dropFirst(prefix.count))) : nil
        }
        if let receipts = iCloud, receipts.keys.contains(where: { name($0) != nil || CloudSkillKey(filename: $0) != nil }) {
            var current: [String: Library.CloudReceipt] = [:]
            var firstFormat = iCloudFirstFormat ?? [:]
            for (key, receipt) in receipts {
                if let skill = name(key) { current[skill] = receipt }
                else if CloudSkillKey(filename: key) != nil { firstFormat[key] = receipt }
                else { current[key] = receipt }
            }
            iCloud = current
            iCloudFirstFormat = firstFormat.isEmpty ? nil : firstFormat
        }
        if let stopped = iCloudStopped, stopped.contains(where: { name($0) != nil }) {
            iCloudStopped = Set(stopped.map { name($0) ?? $0 })
        }
    }

    /// Changes the names kept out of automatic sharing. An absent list stays absent while it's
    /// empty, so a pass that changes nothing doesn't rewrite the history file.
    mutating func updateICloudStopped(_ change: (inout Set<String>) -> Void) {
        var stopped = iCloudStopped ?? []
        change(&stopped)
        iCloudStopped = stopped.isEmpty && iCloudStopped == nil ? nil : stopped
    }
}

extension Library {
    // MARK: Folder

    static func skillsFolder(in folder: URL) -> URL {
        folder.appending(path: CloudSkillFile.folderName, directoryHint: .isDirectory)
    }

    /// Makes sure the iCloud folder is there. Tests and other Macs simulated in one process pass
    /// the folder they share; the app uses the one in this home's iCloud Drive.
    public func prepareICloudFolder(_ override: URL? = nil) throws {
        if let override { iCloudFolder = override }
        let folder = iCloudFolder
        let drive = folder.deletingLastPathComponent()
        guard isFolder(drive) else {
            throw AtlasError("Turn on iCloud Drive in System Settings, then try again.")
        }
        for folder in [folder, Self.skillsFolder(in: folder)] {
            try ensureFolder(folder)
            guard isFolder(folder), !isSymbolicLink(folder) else {
                throw AtlasError("The Skills Atlas folder in iCloud Drive must be a regular folder.")
            }
        }
    }

    private func ensureFolder(_ folder: URL) throws {
        if !exists(folder) {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        }
    }

    // MARK: Sharing

    /// Starts syncing a personal skill folder. When iCloud already has this skill with different
    /// files, nothing is replaced: the next sync reports a conflict to resolve.
    public func addToICloud(_ location: SkillLocation) throws {
        let name = location.manifest.name
        guard location.scope == .personal, !location.linked, isInstallableSkillName(name) else {
            throw AtlasError("Choose a personal skill folder with a valid name to sync.")
        }
        try share(location.folder, name: name)
    }

    /// Shares every personal skill on this Mac that isn't in iCloud yet, so other Macs install it on
    /// their next sync. A skill with several folders here syncs one: the shared `~/.agents/skills`
    /// copy when there is one, otherwise the copy the most agents read. Skills someone stopped
    /// syncing, and skills still in the first format, are left for later; the summary says why
    /// others couldn't be shared.
    public func addAllToICloud(_ skills: [Skill]) throws -> ICloudShareSummary {
        var context = try shareContext()
        var history = try loadHistory()
        let syncedPaths = Set((history.iCloud ?? [:]).values.map(\.path))
        let firstFormat = Set(try CloudSkillStore(folder: iCloudFolder).keys().map(\.name))
        var added = 0
        var skipped: [String] = []
        for choice in try iCloudChoices(skills) where !choice.isSynced && !choice.isStopped && !choice.isNested {
            guard history.iCloud?[CloudSkillFile.receiptKey(for: choice.name)] == nil, !firstFormat.contains(choice.name),
                  !syncedPaths.contains(choice.location.folder.standardizedFileURL.path) else { continue }
            do {
                try share(choice.location.folder, name: choice.name, history: &history, context: &context)
                added += 1
            } catch {
                skipped.append("\(choice.name): \(error.localizedDescription)")
            }
        }
        if added > 0 { try saveHistory(history) }
        return ICloudShareSummary(added: added, skipped: skipped)
    }

    /// Takes the skill out of iCloud on every Mac. Each Mac keeps the folder it has.
    public func stopSyncing(_ location: SkillLocation) throws {
        var history = try loadHistory()
        guard location.isICloudManaged, let key = history.activeICloudReceipt(at: location.folder)?.key
        else { throw AtlasError("This location is no longer syncing.") }
        try stop(key, history: &history)
        try saveHistory(history)
    }

    /// What sharing reads once, however many skills it shares: the iCloud folder's file names and
    /// the personal skills folders.
    private struct ShareContext {
        let store: CloudSkillStore
        var filenames: Set<String>
        let roots: [SkillRoot]
    }

    private func shareContext() throws -> ShareContext {
        try prepareICloudFolder()
        let store = CloudSkillStore(folder: Self.skillsFolder(in: iCloudFolder))
        return ShareContext(store: store, filenames: Set(try store.filenames()), roots: personalRoots())
    }

    /// Starts syncing the skill folder at `folder` under `name`, on its own.
    func share(_ folder: URL, name: String) throws {
        var context = try shareContext()
        var history = try loadHistory()
        try share(folder, name: name, history: &history, context: &context)
        try saveHistory(history)
    }

    /// Starts syncing `folder` under `name`, recording the receipt in `history`. Uploads it when
    /// iCloud doesn't have the skill. When it does with the same files, they simply sync; with
    /// different ones, there's no shared starting point, so the next pass reports a conflict.
    private func share(_ folder: URL, name: String, history: inout History, context: inout ShareContext) throws {
        let key = CloudSkillFile.receiptKey(for: name)
        let filename = CloudSkillFile.filename(for: name)
        let path = folder.standardizedFileURL.path
        if let existing = history.iCloud?[key], existing.removedLocally != true, existing.path != path {
            throw AtlasError("Another copy of \(name) already syncs, at \(abbreviate(existing.path)). Stop syncing it first, or make the copies match.")
        }
        if (history.iCloudFirstFormat ?? [:]).values.contains(where: { $0.path == path && $0.removedLocally != true }) {
            throw AtlasError("This folder uses the older iCloud format. Atlas will update it on the next sync.")
        }
        if let other = history.activeICloudReceipt(at: folder), other.key != key {
            throw AtlasError("This folder already syncs as \(other.key).")
        }
        let local = try CloudSkill(folder: folder)
        _ = try local.manifest(named: name)
        let digest: String
        if context.filenames.contains(filename) {
            guard let remote = try context.store.read(filename: filename) else {
                throw AtlasError("The existing iCloud copy is still downloading. Try again shortly.")
            }
            digest = remote.digest == local.digest ? local.digest : ""
        } else {
            try context.store.write(local.with(cloudInfo(for: folder, name: name, roots: context.roots)), filename: filename, replacing: nil)
            context.filenames.insert(filename)
            digest = local.digest
        }
        history.recordICloud(key, path: path, digest: digest)
        history.updateICloudStopped { $0.remove(key) }
        // Sharing it again overrides an earlier removal from every Mac.
        if context.filenames.remove(name + CloudRemoval.suffix) != nil { try context.store.removeRemoval(for: name) }
    }

    /// The list of skills to sync: one entry per personal skill name, with the folder that syncs
    /// (or would) and whether it does now.
    public func iCloudChoices(_ skills: [Skill]) throws -> [ICloudSyncChoice] {
        let history = try loadHistory()
        let receipts = history.iCloud ?? [:]
        let stopped = history.iCloudStopped ?? []
        let roots = personalRoots()
        var choices: [ICloudSyncChoice] = []
        for skill in skills {
            let copies = skill.locations.filter { $0.scope == .personal && !$0.linked && isInstallableSkillName($0.manifest.name) }
            for (name, group) in Dictionary(grouping: copies, by: \.manifest.name) {
                let key = CloudSkillFile.receiptKey(for: name)
                let synced = receipts[key].flatMap { receipt in
                    receipt.removedLocally == true ? nil : group.first { $0.folder.standardizedFileURL.path == receipt.path }
                }
                let topLevel = group.filter { !isNested($0.folder, in: roots) }
                guard let location = synced ?? Self.preferredLocation(topLevel.isEmpty ? group : topLevel) else { continue }
                choices.append(ICloudSyncChoice(name: name, location: location, isSynced: synced != nil,
                                                isStopped: stopped.contains(key), isNested: topLevel.isEmpty))
            }
        }
        return choices.sorted { $0.name < $1.name }
    }

    /// Applies the list of skills to sync: shares `add`, takes `stop` out of iCloud (each Mac keeps
    /// its folder), and keeps `exclude` out of automatic sharing without changing iCloud.
    public func applyICloudChoices(add: [SkillLocation], stop: [String], exclude: [String]) -> [String] {
        var failures: [String] = []
        do {
            var history = try loadHistory()
            if !add.isEmpty {
                var context = try shareContext()
                for location in add {
                    do { try share(location.folder, name: location.manifest.name, history: &history, context: &context) }
                    catch { failures.append("\(location.manifest.name): \(error.localizedDescription)") }
                }
            }
            for name in stop {
                do { try self.stop(CloudSkillFile.receiptKey(for: name), history: &history) }
                catch { failures.append("\(name): \(error.localizedDescription)") }
            }
            history.updateICloudStopped { $0.formUnion(exclude.map(CloudSkillFile.receiptKey(for:))) }
            try saveHistory(history)
        } catch {
            failures.append(error.localizedDescription)
        }
        return failures
    }

    /// Removes the skill from iCloud and leaves a marker so the other Macs move their copies to the
    /// Trash too. This Mac's copy is left for the caller to remove. Returns the skill's name in iCloud.
    @discardableResult
    public func removeFromICloudEverywhere(_ location: SkillLocation) throws -> String {
        let folder = iCloudFolder
        var history = try loadHistory()
        guard let entry = history.activeICloudReceipt(at: location.folder),
              let name = CloudSkillFile.name(ofReceiptKey: entry.key)
        else { throw AtlasError("This copy doesn’t sync, so there’s nothing to remove from your other Macs.") }
        try prepareICloudFolder()
        let store = CloudSkillStore(folder: Self.skillsFolder(in: folder))
        let filename = CloudSkillFile.filename(for: name)
        // The digest the other Macs compare with: what iCloud holds, which is what they last synced.
        let digest = (try? store.read(filename: filename))?.digest ?? entry.receipt.digest
        try store.writeRemoval(CloudRemoval(digest: digest, removedBy: Self.macName, removedAt: AtlasClock.now), for: name)
        try store.remove(filename: filename)
        history.iCloud?.removeValue(forKey: entry.key)
        history.updateICloudStopped { $0.insert(entry.key) }
        try saveHistory(history)
        return name
    }

    /// Undoes `removeFromICloudEverywhere` once the folder is back: shares it again, which also
    /// deletes the removal marker, so Macs that haven't acted on it yet keep their copies.
    func undoRemovalFromICloud(_ folder: URL, name: String) throws {
        try share(folder, name: name)
    }

    /// Takes `key` out of iCloud, recording it in `history`. Each Mac keeps its folder.
    private func stop(_ key: String, history: inout History) throws {
        if let name = CloudSkillFile.name(ofReceiptKey: key) {
            try CloudSkillStore(folder: Self.skillsFolder(in: iCloudFolder)).remove(filename: CloudSkillFile.filename(for: name))
        }
        history.iCloud?.removeValue(forKey: key)
        history.updateICloudStopped { $0.insert(key) }
    }

    // MARK: Sync pass

    public func syncICloud() throws -> ICloudSyncReport {
        let folder = iCloudFolder
        try prepareICloudFolder()
        let root = CloudSkillStore(folder: folder)
        let store = CloudSkillStore(folder: Self.skillsFolder(in: folder))
        var history = try loadHistory()
        // The app syncs whenever the iCloud folder or a synced folder changes, and on a timer; a full
        // pass reads and hashes every synced skill on both sides. When nothing in iCloud, in the
        // synced folders or in the receipts has changed since a clean pass, the answer is the same.
        if let last = lastICloudSync, last.signature == iCloudSignature(folder: folder, history: history) {
            return last.report
        }
        lastICloudSync = nil
        let previous = history.iCloud ?? [:]
        let previousLocations = history.locations
        let previousStopped = history.iCloudStopped
        var issues: [String] = []
        var downloading = 0
        var removedCopies: [ICloudSkillCopy] = []
        var conflicts: [ICloudConflict] = []
        var states: [String: ICloudSkillState] = [:]
        var uploading = 0
        var settled: [String] = []
        let roots = personalRoots()
        var copiesByName: [String: [URL]]?

        // Each folder is listed once; migration keeps `storeFiles` up to date as it writes.
        var storeFiles = Set(try store.filenames())
        let migration = migrateFirstFormat(root: root, rootFiles: try root.filenames(), store: store,
                                           storeFiles: &storeFiles, history: &history)
        issues += migration.issues
        downloading += migration.downloading

        let names = storeFiles.compactMap(CloudSkillFile.name(of:)).sorted()
        for name in names {
            let key = CloudSkillFile.receiptKey(for: name)
            if let receipt = history.iCloud?[key], receipt.removedLocally == true {
                removedCopies.append(ICloudSkillCopy(id: key, name: name, path: receipt.path))
                states[name] = .removedHere
                continue
            }
            do {
                if store.hasUnresolvedConflicts(filename: CloudSkillFile.filename(for: name)) {
                    try settleFileConflict(name, store: store)
                    settled.append(name)
                }
                // Unchanged since it last synced cleanly: nothing to read or hash.
                let before = skillSignature(name, store: store, receipt: history.iCloud?[key])
                if let before, iCloudSkillSignatures[name] == before {
                    states[name] = .synced
                    continue
                }
                iCloudSkillSignatures[name] = nil
                guard let remote = try store.read(filename: CloudSkillFile.filename(for: name)) else {
                    downloading += 1
                    states[name] = .downloading
                    continue
                }
                _ = try remote.manifest(named: name)
                switch try sync(remote, name: name, store: store, roots: roots, copiesByName: &copiesByName, history: &history) {
                case .synced:
                    if store.isUploading(filename: CloudSkillFile.filename(for: name)) {
                        uploading += 1
                        states[name] = .uploading
                    } else {
                        states[name] = .synced
                        iCloudSkillSignatures[name] = skillSignature(name, store: store, receipt: history.iCloud?[key])
                    }
                case .removedLocally(let path):
                    removedCopies.append(ICloudSkillCopy(id: key, name: name, path: path))
                    states[name] = .removedHere
                case .conflict(let conflict):
                    conflicts.append(conflict)
                    states[name] = .conflict
                }
            } catch {
                issues.append("\(name): \(error.localizedDescription)")
                states[name] = .needsAttention
            }
        }

        iCloudSkillSignatures = iCloudSkillSignatures.filter { names.contains($0.key) }
        let removals = applyRemovalMarkers(store: store, files: storeFiles, active: Set(names), history: &history)
        issues += removals.issues
        downloading += removals.downloading

        // A skill gone from iCloud was stopped on another Mac: stop it here too, keeping the folder.
        let active = Set(names.map(CloudSkillFile.receiptKey(for:)))
        let departed = (history.iCloud ?? [:]).filter {
            CloudSkillFile.name(ofReceiptKey: $0.key) != nil && !active.contains($0.key)
                && !removals.pending.contains($0.key) && $0.value.removedLocally != true
        }.keys
        for key in departed { history.iCloud?.removeValue(forKey: key) }
        history.updateICloudStopped { stopped in
            stopped.formUnion(departed)
            stopped.subtract(active)
        }

        let changed = (history.iCloud ?? [:]) != previous || history.locations != previousLocations
            || history.iCloudStopped != previousStopped
        if changed { try saveHistory(history) }
        let report = ICloudSyncReport(
            count: names.count, downloading: downloading, issues: issues, libraryChanged: changed || !removals.trashed.isEmpty,
            removedCopies: removedCopies.sorted { $0.name < $1.name }, conflicts: conflicts, migrated: migration.migrated,
            states: states, stopped: Set((history.iCloudStopped ?? []).compactMap(CloudSkillFile.name(ofReceiptKey:))),
            removedElsewhere: removals.trashed, settledFileConflicts: settled, trashedItems: removals.items
        )
        // Only a clean pass is remembered: downloads, uploads and problems may finish without any
        // file here changing. A repeat of it reports nothing new: no change, nothing moved.
        // On first sync a conflicting local folder has no receipt, so the signature cannot
        // detect edits to it. Retry that comparison while continuing to skip other clean skills.
        let conflictsHaveReceipts = conflicts.allSatisfy { history.iCloud?[$0.id] != nil }
        if conflictsHaveReceipts, issues.isEmpty, downloading == 0, uploading == 0,
           let signature = iCloudSignature(folder: folder, history: history) {
            lastICloudSync = (signature, ICloudSyncReport(
                count: report.count, downloading: 0, issues: [], libraryChanged: false,
                removedCopies: report.removedCopies, conflicts: report.conflicts, states: report.states, stopped: report.stopped
            ))
        }
        return report
    }

    private enum SyncOutcome {
        case synced
        /// The synced folder is gone from this Mac, so it's now listed under Removed from This Mac.
        case removedLocally(path: String)
        case conflict(ICloudConflict)
    }

    private func sync(_ remote: CloudSkill, name: String, store: CloudSkillStore, roots: [SkillRoot],
                      copiesByName: inout [String: [URL]]?, history: inout History) throws -> SyncOutcome {
        let key = CloudSkillFile.receiptKey(for: name)
        let filename = CloudSkillFile.filename(for: name)
        let receipt = history.iCloud?[key]
        let syncedElsewhere = Set((history.iCloud ?? [:]).filter { $0.key != key && $0.value.removedLocally != true }.map(\.value.path))
        let target: URL
        if let receipt {
            target = URL(fileURLWithPath: receipt.path, isDirectory: true)
        } else {
            // New to this Mac's receipts: a folder of the same name already here syncs with it;
            // otherwise the skill is installed where the sending Mac had it.
            if copiesByName == nil { copiesByName = personalCopiesByName(roots) }
            let candidates = (copiesByName?[name] ?? []).filter { !syncedElsewhere.contains($0.path) }
            target = Self.preferredCopy(candidates, hint: remote.info?.folder.map { discovery.home.appending(path: $0).standardizedFileURL })
                ?? placement(for: name, info: remote.info, roots: roots)
        }
        guard target.standardizedFileURL.path == target.resolvingSymlinksInPath().path else {
            throw AtlasError("The skill path contains a symbolic link (\(target.path)).")
        }
        guard !syncedElsewhere.contains(target.path) else {
            throw AtlasError("\(abbreviate(target.path)) already syncs as another skill.")
        }

        if !exists(target) {
            // A folder that synced before and is now gone was removed on this Mac, in Finder or by
            // another tool. Downloading it again would undo that, so it waits under Removed from
            // This Mac until the person restores it. Only a skill new to this Mac is installed.
            if let receipt {
                history.iCloud?[key]?.removedLocally = true
                return .removedLocally(path: receipt.path)
            }
            try install(remote, name: name, at: target, roots: roots, history: &history)
            return .synced
        }

        let local = try CloudSkill(folder: target)
        let digest: String
        if local.digest == remote.digest {
            digest = remote.digest
        } else if local.digest == receipt?.digest {
            // Only iCloud changed. Keep this Mac's version in Earlier Versions before replacing it.
            try backUpBeforeICloud(target, name: name)
            try apply(remote, to: target, replacing: local.digest, history: &history)
            digest = remote.digest
        } else if remote.digest == receipt?.digest {
            _ = try local.manifest(named: name)
            try store.write(local.with(cloudInfo(for: target, name: name, roots: roots)), filename: filename, replacing: remote.digest)
            digest = local.digest
        } else {
            return .conflict(ICloudConflict(
                id: key, name: name, path: target.path, changedBy: remote.info?.changedBy, changedAt: remote.info?.changedAt,
                localDigest: local.digest, remoteDigest: remote.digest
            ))
        }
        history.recordICloud(key, path: target.path, digest: digest)
        return .synced
    }

    /// Installs a skill new to this Mac at `target`, then links the agents the sending Mac used it
    /// with that don't read `target`, the way an install for several agents does.
    private func install(_ remote: CloudSkill, name: String, at target: URL, roots: [SkillRoot], history: inout History) throws {
        let reading = agentsReading(target, in: roots)
        for agent in reading { try checkNameNotReserved(name, for: agent) }
        try apply(remote, to: target, replacing: nil, history: &history)
        history.recordICloud(CloudSkillFile.receiptKey(for: name), path: target.path, digest: remote.digest)
        let wanted = remote.info?.knownAgents ?? []
        guard !wanted.isEmpty,
              let realAgent = discovery.registry.all.map(\.agent).first(where: {
                  destination(for: name, agent: $0, project: nil).standardizedFileURL.path == target.standardizedFileURL.path
              })
        else { return }
        // Linking reads and writes the receipts itself, so they're saved first and read back after.
        try saveHistory(history)
        let present = Set(agentStatuses().filter { $0.state == .configured || $0.state == .installed }.map(\.definition.agent))
        for agent in wanted where !reading.contains(agent) && present.contains(agent) {
            // Something already at the agent's place stays; the agent keeps what it has.
            _ = try? linkInstall(name: name, from: realAgent, to: agent)
        }
        history = try loadHistory()
    }

    // MARK: Two Macs writing at once

    /// When two Macs write the same file before either sees the other's, iCloud keeps both
    /// versions and flags the file. Finder can't help with a packed skill, so Atlas settles it: the
    /// newest version stays, and every other version is saved to Earlier Versions on this Mac first.
    /// The normal comparison then runs against the version kept.
    private func settleFileConflict(_ name: String, store: CloudSkillStore) throws {
        let filename = CloudSkillFile.filename(for: name)
        try store.resolveVersions(filename: filename) { versions in
            guard let kept = Self.newestVersion(versions.map { ($0.skill.digest, $0.modified) }),
                  let chosen = versions.first(where: { $0.skill.digest == kept }) else {
                throw AtlasError("The conflicting iCloud versions are unavailable. Try syncing again.")
            }
            var saved: Set<String> = [kept]
            for version in versions {
                _ = try version.skill.manifest(named: name)
                if saved.insert(version.skill.digest).inserted {
                    try backUpICloudVersion(version.skill, name: name)
                }
            }
            return chosen
        }
    }

    /// The digest of the newest version, by modification date, then by digest so every Mac picks
    /// the same one.
    static func newestVersion(_ versions: [(digest: String, modified: Date?)]) -> String? {
        versions.max { first, second in
            let a = first.modified ?? .distantPast, b = second.modified ?? .distantPast
            return a == b ? first.digest < second.digest : a < b
        }?.digest
    }

    #if DEBUG
    /// Snapshot runs only: makes the iCloud copy of a synced skill look changed on another Mac, by
    /// writing a different `notes.md` into it. Pair it with a local edit to show a conflict.
    public func debugChangeICloudCopy(of name: String, notes: String, hoursAgo: Double) throws {
        let folder = iCloudFolder
        let store = CloudSkillStore(folder: Self.skillsFolder(in: folder))
        let filename = CloudSkillFile.filename(for: name)
        guard let current = try store.read(filename: filename) else { return }
        var info = current.info ?? CloudSkillInfo(agents: [])
        info.changedBy = "MacBook Air"
        info.changedAt = AtlasClock.now.addingTimeInterval(-hoursAgo * 3600)
        let changed = try current.withStagedCopy { staging in
            try notes.write(to: staging.appending(path: "notes.md"), atomically: true, encoding: .utf8)
            return try CloudSkill(folder: staging)
        }
        try store.write(changed.with(info), filename: filename, replacing: current.digest)
    }
    #endif

    // MARK: Removed from every Mac

    /// Acts on the removal markers in iCloud: a skill removed on another Mac goes to the Trash here
    /// too while this Mac's copy still has the files that were removed; a copy changed here is kept
    /// and stops syncing. Either way the name stays out of automatic sharing. Old markers are deleted.
    private func applyRemovalMarkers(store: CloudSkillStore, files: Set<String>, active: Set<String>, history: inout History)
        -> (trashed: [String], items: [URL], issues: [String], pending: Set<String>, downloading: Int) {
        var pending = Set<String>()
        var downloading = 0
        var trashed: [String] = []
        var items: [URL] = []
        func trash(_ path: String) throws {
            var result: NSURL?
            try FileManager.default.trashItem(at: URL(fileURLWithPath: path, isDirectory: false), resultingItemURL: &result)
            if let result = result as URL? { items.append(result) }
        }
        var issues: [String] = []
        for name in files.compactMap(CloudRemoval.name(of:)) {
            let key = CloudSkillFile.receiptKey(for: name)
            do {
                guard let marker = try store.readRemoval(for: name) else {
                    pending.insert(key)
                    downloading += 1
                    continue
                }
                if AtlasClock.now.timeIntervalSince(marker.removedAt) > CloudRemoval.lifetime {
                    try store.removeRemoval(for: name)
                    continue
                }
                guard !active.contains(name) else { continue }
                history.updateICloudStopped { $0.insert(key) }
                guard let receipt = history.iCloud?[key] else { continue }
                let folder = URL(fileURLWithPath: receipt.path, isDirectory: true)
                if receipt.removedLocally != true, isFolder(folder), !isSymbolicLink(folder) {
                    if try CloudSkill(folder: folder).digest == marker.digest {
                        for link in agentLinks(to: folder, name: name) { try trash(link.place.path) }
                        try trash(folder.path)
                        history.locations.removeValue(forKey: folder.appending(path: "SKILL.md").path)
                        trashed.append(name)
                    } else {
                        let by = marker.removedBy.map { " on \($0)" } ?? ""
                        issues.append("\(name): removed from iCloud\(by). This Mac’s copy has changes, so Atlas kept it and stopped syncing it.")
                    }
                }
                history.iCloud?.removeValue(forKey: key)
            } catch {
                pending.insert(key)
                issues.append("\(name): Atlas couldn’t finish the iCloud removal. \(error.localizedDescription)")
            }
        }
        return (trashed.sorted(), items, issues, pending, downloading)
    }

    // MARK: Moving from the first format

    private struct MigrationResult {
        var issues: [String] = []
        var downloading = 0
        var migrated = 0
    }

    /// Moves first-format files (one per agent) to one current-format file per skill, then moves
    /// this Mac's receipts across. Nothing is lost: every version that isn't the one kept is saved
    /// to Earlier Versions on the Mac that moves the files, and every Mac keeps its own folders.
    ///
    /// The first Mac to see a skill in the first format picks its version: the one this Mac synced
    /// for its preferred folder (the shared `~/.agents/skills` copy first), or else the newest.
    /// Each Mac then carries its own receipt across with the digest it last synced, so the normal
    /// comparison decides what happens to its folder: unchanged folders take the kept version,
    /// changed ones upload or become a conflict to resolve.
    private func migrateFirstFormat(root: CloudSkillStore, rootFiles: [String], store: CloudSkillStore,
                                    storeFiles: inout Set<String>, history: inout History) -> MigrationResult {
        var result = MigrationResult()
        let firstFormat = rootFiles.compactMap(CloudSkillKey.init(filename:))
        var pending = Set(firstFormat.map(\.filename))
        for (name, keys) in Dictionary(grouping: firstFormat, by: \.name).sorted(by: { $0.key < $1.key }) {
            do {
                var versions: [(key: CloudSkillKey, skill: CloudSkill)] = []
                for key in keys.sorted(by: { $0.filename < $1.filename }) {
                    if let skill = try root.read(key) { versions.append((key, skill)) }
                }
                guard versions.count == keys.count else {
                    result.downloading += 1
                    continue
                }
                let filename = CloudSkillFile.filename(for: name)
                let kept: CloudSkill
                if storeFiles.contains(filename) {
                    guard let existing = try store.read(filename: filename) else {
                        result.downloading += 1
                        continue
                    }
                    _ = try existing.manifest(named: name)
                    kept = existing
                } else {
                    let chosen = firstFormatChoice(versions, root: root, history: history)
                    _ = try chosen.skill.manifest(named: name)
                    let path = history.iCloudFirstFormat?[chosen.key.filename]?.path
                        ?? destination(for: name, agent: chosen.key.agent, project: nil).path
                    let info = CloudSkillInfo(
                        folder: homeRelative(URL(fileURLWithPath: path)),
                        agents: Set(keys.map(\.agent.rawValue)).sorted(),
                        changedBy: Self.macName,
                        changedAt: root.modificationDate(filename: chosen.key.filename)
                    )
                    try store.write(chosen.skill.with(info), filename: filename, replacing: nil)
                    storeFiles.insert(filename)
                    kept = chosen.skill
                }
                var saved: Set<String> = [kept.digest]
                for version in versions where saved.insert(version.skill.digest).inserted {
                    try backUpICloudVersion(version.skill, name: name)
                }
                for version in versions {
                    try root.remove(version.key, ifMatching: version.skill.digest)
                    pending.remove(version.key.filename)
                }
                result.migrated += 1
            } catch {
                result.issues.append("\(name): \(error.localizedDescription)")
            }
        }
        moveFirstFormatReceipts(pending: pending, names: Set(storeFiles.compactMap(CloudSkillFile.name(of:))), history: &history)
        return result
    }

    /// The first-format version to keep: the one synced here for this Mac's preferred folder, else the newest file.
    private func firstFormatChoice(_ versions: [(key: CloudSkillKey, skill: CloudSkill)], root: CloudSkillStore,
                                   history: History) -> (key: CloudSkillKey, skill: CloudSkill) {
        let local = versions.compactMap { version -> URL? in
            guard let receipt = history.iCloudFirstFormat?[version.key.filename], receipt.removedLocally != true else { return nil }
            let url = URL(fileURLWithPath: receipt.path, isDirectory: true)
            return isFolder(url) && !isSymbolicLink(url) ? url : nil
        }
        if let folder = Self.preferredCopy(local),
           let version = versions.first(where: { history.iCloudFirstFormat?[$0.key.filename]?.path == folder.path }) {
            return version
        }
        return versions.max { (root.modificationDate(filename: $0.key.filename) ?? .distantPast)
            < (root.modificationDate(filename: $1.key.filename) ?? .distantPast) } ?? versions[0]
    }

    /// Replaces this Mac's first-format receipts for each skill no longer in the first format with
    /// one current-format receipt for the preferred folder. The other folders stay as ordinary copies.
    private func moveFirstFormatReceipts(pending: Set<String>, names: Set<String>, history: inout History) {
        var receipts = history.iCloud ?? [:]
        var legacy = history.iCloudFirstFormat ?? [:]
        var stopped = history.iCloudStopped ?? []
        let wasAbsent = history.iCloudStopped == nil
        let firstFormat = legacy.compactMap { key, receipt in CloudSkillKey(filename: key).map { ($0, receipt) } }
        for (name, group) in Dictionary(grouping: firstFormat, by: { $0.0.name }) {
            // Wait while any of its first-format files is still there, such as one still downloading.
            guard group.allSatisfy({ !pending.contains($0.0.filename) }) else { continue }
            for (key, _) in group {
                legacy.removeValue(forKey: key.filename)
                stopped.remove(key.filename)
            }
            let key = CloudSkillFile.receiptKey(for: name)
            guard names.contains(name) else {
                // Gone in both formats: stopped on another Mac.
                if group.contains(where: { $0.1.removedLocally != true }) { stopped.insert(key) }
                continue
            }
            guard receipts[key] == nil else { continue }
            let live = group.filter { pair in
                let url = URL(fileURLWithPath: pair.1.path, isDirectory: true)
                return pair.1.removedLocally != true && isFolder(url) && !isSymbolicLink(url)
            }
            if let folder = Self.preferredCopy(live.map { URL(fileURLWithPath: $0.1.path, isDirectory: true) }),
               let receipt = live.first(where: { $0.1.path == folder.path })?.1 {
                receipts[key] = CloudReceipt(path: receipt.path, digest: receipt.digest)
            } else if let receipt = (group.first { $0.1.removedLocally == true } ?? group.first)?.1 {
                receipts[key] = CloudReceipt(path: receipt.path, digest: receipt.digest, removedLocally: true)
            }
        }
        // First-format names left in the stopped list, such as by an older Atlas that saw another
        // Mac move the files: carry each over under its current name once nothing of it is left in
        // the first format. A pass drops those that are in iCloud now, so only real stops remain.
        for key in stopped {
            guard let firstFormat = CloudSkillKey(filename: key),
                  !pending.contains(where: { CloudSkillKey(filename: $0)?.name == firstFormat.name }) else { continue }
            stopped.remove(key)
            stopped.insert(CloudSkillFile.receiptKey(for: firstFormat.name))
        }
        history.iCloud = receipts
        history.iCloudFirstFormat = legacy.isEmpty ? nil : legacy
        history.iCloudStopped = stopped.isEmpty && wasAbsent ? nil : stopped
    }

    // MARK: Conflicts and restoring

    /// The differences between this Mac's copy and the iCloud copy, with this Mac's as the baseline.
    public func compareICloudConflict(_ conflict: ICloudConflict) throws -> PackageDifference {
        try readCurrent(conflict.name).withStagedCopy { staging in
            try compare(URL(fileURLWithPath: conflict.path, isDirectory: true), staging)
        }
    }

    /// Settles a conflict by keeping one side. Fails without changing anything if either side
    /// changed after the conflict was found, so the person never keeps something they didn't see.
    public func resolveICloudConflict(_ conflict: ICloudConflict, keep choice: ICloudConflictChoice) throws {
        let folder = iCloudFolder
        let store = CloudSkillStore(folder: Self.skillsFolder(in: folder))
        let target = URL(fileURLWithPath: conflict.path, isDirectory: true)
        let remote = try readCurrent(conflict.name)
        let local = try CloudSkill(folder: target)
        guard local.digest == conflict.localDigest, remote.digest == conflict.remoteDigest else {
            throw AtlasError("One of the copies changed since Atlas compared them. Review the skill again.")
        }
        var history = try loadHistory()
        switch choice {
        case .thisMac:
            _ = try local.manifest(named: conflict.name)
            // Keep the iCloud version in Earlier Versions too, so either choice can be undone here.
            try backUpICloudVersion(remote, name: conflict.name)
            try store.write(local.with(cloudInfo(for: target, name: conflict.name, roots: personalRoots())),
                            filename: CloudSkillFile.filename(for: conflict.name), replacing: remote.digest)
            history.recordICloud(conflict.id, path: target.path, digest: local.digest)
        case .iCloud:
            _ = try remote.manifest(named: conflict.name)
            try backUpBeforeICloud(target, name: conflict.name)
            try apply(remote, to: target, replacing: local.digest, history: &history)
            history.recordICloud(conflict.id, path: target.path, digest: remote.digest)
        }
        try saveHistory(history)
    }

    /// Puts a skill removed from this Mac back where it synced from, from the iCloud copy.
    public func restoreICloudCopy(_ copy: ICloudSkillCopy) throws {
        let folder = iCloudFolder
        var history = try loadHistory()
        guard let receipt = history.iCloud?[copy.id], receipt.removedLocally == true,
              let name = CloudSkillFile.name(ofReceiptKey: copy.id),
              try CloudSkillStore(folder: Self.skillsFolder(in: folder)).filenames().contains(CloudSkillFile.filename(for: name))
        else { throw AtlasError("This skill is no longer available in iCloud Drive.") }
        let remote = try readCurrent(name)
        let target = URL(fileURLWithPath: receipt.path, isDirectory: true)
        if exists(target) {
            // Something is already back at the old path. Sync it normally rather than replace it.
            guard try CloudSkill(folder: target).digest == remote.digest else {
                throw AtlasError("A different folder now occupies \(abbreviate(target.path)). Move that folder, then try Restore again.")
            }
            history.recordICloud(copy.id, path: target.path, digest: remote.digest)
        } else {
            try install(remote, name: name, at: target, roots: personalRoots(), history: &history)
        }
        try saveHistory(history)
    }

    private func readCurrent(_ name: String) throws -> CloudSkill {
        let folder = iCloudFolder
        guard isInstallableSkillName(name) else { throw AtlasError("This iCloud skill is no longer valid.") }
        guard let remote = try CloudSkillStore(folder: Self.skillsFolder(in: folder)).read(filename: CloudSkillFile.filename(for: name)) else {
            throw AtlasError("The iCloud copy is still downloading. Try again shortly.")
        }
        _ = try remote.manifest(named: name)
        return remote
    }

    // MARK: Backups

    /// Saves `folder` to Earlier Versions before one side of a sync replaces it. Throws when it
    /// can't, so nothing is replaced without a way back.
    private func backUpBeforeICloud(_ folder: URL, name: String) throws {
        guard (try? PackageScanner.inventory(of: folder))?.hasUnrestorableContents == false else {
            throw AtlasError("Atlas couldn’t verify that this copy can be restored from a backup. Sync stopped before replacing it.")
        }
        try backUp(folder: folder, name: name, reason: .iCloud)
    }

    /// Saves an iCloud version to Earlier Versions on this Mac.
    private func backUpICloudVersion(_ skill: CloudSkill, name: String) throws {
        try skill.withStagedCopy { try backUpBeforeICloud($0, name: name) }
    }

    // MARK: Placement

    /// Which of several folders syncs: `hint` when it's one of them, then the shared
    /// `~/.agents/skills` copy, then the one the most agents read, then the first by path.
    static func preferredCopy(_ folders: [URL], hint: URL? = nil, agents: (URL) -> Int = { _ in 0 }) -> URL? {
        let folders = folders.map(\.standardizedFileURL)
        if let hint = hint?.standardizedFileURL, folders.contains(hint) { return hint }
        return folders.sorted { first, second in
            let firstShared = Skill.isSharedFolder(first), secondShared = Skill.isSharedFolder(second)
            if firstShared != secondShared { return firstShared }
            if agents(first) != agents(second) { return agents(first) > agents(second) }
            return first.path < second.path
        }.first
    }

    /// The copy that syncs among several folders of one skill, by `preferredCopy`'s order.
    static func preferredLocation(_ locations: [SkillLocation]) -> SkillLocation? {
        let chosen = preferredCopy(locations.map(\.folder)) { url in
            locations.first { $0.folder.standardizedFileURL.path == url.path }?.agents.count ?? 0
        }
        return chosen.flatMap { chosen in locations.first { $0.folder.standardizedFileURL.path == chosen.path } }
    }

    /// The personal skills folders. Reading them means reading plugin and agent settings, so each
    /// operation reads them once and passes them on.
    private func personalRoots() -> [SkillRoot] {
        discovery.roots(project: nil, includePluginCache: false).filter { $0.scope == .personal }
    }

    /// Where a skill new to this Mac goes: the folder the sending Mac had it in when that is a
    /// personal skills folder here too, otherwise the install folder of the first agent it used
    /// (the shared `~/.agents/skills` folder when it names none).
    private func placement(for name: String, info: CloudSkillInfo?, roots: [SkillRoot]) -> URL {
        if let relative = info?.folder {
            let url = discovery.home.appending(path: relative).standardizedFileURL
            if url.lastPathComponent == name, url.path.hasPrefix(discovery.home.standardizedFileURL.path + "/"),
               !isNested(url, in: roots) {
                return url
            }
        }
        let agent = info?.knownAgents.first ?? .codex
        return destination(for: name, agent: agent, project: nil).standardizedFileURL
    }

    /// True when `folder` sits deeper than directly inside a personal skills folder.
    private func isNested(_ folder: URL, in roots: [SkillRoot]) -> Bool {
        let parent = folder.standardizedFileURL.deletingLastPathComponent().path
        return !roots.contains { $0.url.standardizedFileURL.path == parent }
    }

    /// Real personal skill folders by lowercased folder name and manifest name, read once per pass
    /// for the skills new to this Mac.
    private func personalCopiesByName(_ roots: [SkillRoot]) -> [String: [URL]] {
        var matches: [String: [String: URL]] = [:]
        for root in roots {
            for folder in skillFolders(in: root) where !isSymbolicLink(folder) {
                let url = folder.standardizedFileURL
                guard url.path == folder.resolvingSymlinksInPath().path else { continue }
                let names = Set([folder.lastPathComponent.lowercased(), (try? inspect(folder: folder))?.name.lowercased()].compactMap { $0 })
                for name in names { matches[name, default: [:]][url.path] = url }
            }
        }
        return matches.mapValues { $0.values.sorted { $0.path < $1.path } }
    }

    /// Agents that read `folder` where it is, from the personal skills folders that contain it.
    private func agentsReading(_ folder: URL, in roots: [SkillRoot]) -> Set<Agent> {
        let path = folder.standardizedFileURL.path
        var agents = Set<Agent>()
        for root in roots where path.hasPrefix(root.url.standardizedFileURL.path + "/") {
            agents.formUnion(discovery.agents(for: root, folder: folder))
        }
        return agents
    }

    /// Agents whose own folder for `name` is a link to `folder`, with where that link is.
    private func agentLinks(to folder: URL, name: String) -> [(agent: Agent, place: URL)] {
        let real = folder.resolvingSymlinksInPath().standardizedFileURL.path
        return discovery.registry.all.map(\.agent).compactMap { agent in
            let place = destination(for: name, agent: agent, project: nil)
            return isSymbolicLink(place) && place.resolvingSymlinksInPath().standardizedFileURL.path == real ? (agent, place) : nil
        }
    }

    /// What a file written from this Mac says about the skill: its folder, and the agents that read
    /// it there or through a link.
    private func cloudInfo(for folder: URL, name: String, roots: [SkillRoot]) -> CloudSkillInfo {
        let agents = agentsReading(folder, in: roots).union(agentLinks(to: folder, name: name).map(\.agent))
        return CloudSkillInfo(folder: homeRelative(folder), agents: agents.map(\.rawValue).sorted(),
                              changedBy: Self.macName, changedAt: AtlasClock.now)
    }

    private func homeRelative(_ url: URL) -> String? {
        let home = discovery.home.standardizedFileURL.path + "/"
        let path = url.standardizedFileURL.path
        return path.hasPrefix(home) ? String(path.dropFirst(home.count)) : nil
    }

    /// This Mac's name from Sharing settings, shown on the other Macs when a change conflicts.
    /// Read from the local configuration store: `Host.current()` can wait on the network. Fixture
    /// runs use a stand-in, so screenshots never carry a real Mac's name.
    nonisolated static let macName: String? = FixtureMode.isActive
        ? "Studio Mac"
        : SCDynamicStoreCopyComputerName(nil, nil) as String?

    // MARK: Receipts and files

    /// Adds a line for `root` and everything under it: type, size, inode, modification and change
    /// times. False when there's more than the cheap-to-compare limit.
    private static func describeTree(_ root: String, into lines: inout [String], limit: Int = 20_000) -> Bool {
        func describe(_ path: String) -> Bool {
            var info = stat()
            guard lstat(path, &info) == 0 else {
                lines.append("\(path)|missing")
                return false
            }
            lines.append("\(path)|\(info.st_mode)|\(info.st_size)|\(info.st_ino)|\(info.st_mtimespec.tv_sec).\(info.st_mtimespec.tv_nsec)|\(info.st_ctimespec.tv_sec).\(info.st_ctimespec.tv_nsec)")
            return info.st_mode & S_IFMT == S_IFDIR
        }
        _ = describe(root)
        var stack = [root]
        while let directory = stack.popLast() {
            guard let names = try? directoryNames(atPath: directory) else { continue }
            for name in names.sorted() where name != ".DS_Store" {
                let path = directory + "/" + name
                if describe(path) { stack.append(path) }
                if lines.count > limit { return false }
            }
        }
        return true
    }

    /// What one synced skill looks like right now: its iCloud file, its receipt and its folder here.
    /// Nil when it doesn't sync here.
    private func skillSignature(_ name: String, store: CloudSkillStore, receipt: CloudReceipt?) -> String? {
        guard let receipt, receipt.removedLocally != true else { return nil }
        var lines = ["receipt|\(receipt.path)|\(receipt.digest)"]
        guard Self.describeTree(store.folder.appending(path: CloudSkillFile.filename(for: name)).path, into: &lines),
              Self.describeTree(receipt.path, into: &lines) else { return nil }
        return lines.joined(separator: "\n")
    }

    /// What the iCloud folder and every synced local folder look like right now: names, sizes,
    /// modification and change times, and the sync receipts. Nil when it can't be worked out cheaply.
    func iCloudSignature(folder: URL, history: History) -> String? {
        var lines: [String] = []
        func walk(_ root: String) -> Bool { Self.describeTree(root, into: &lines) }
        guard walk(folder.standardizedFileURL.path) else { return nil }
        let receipts = (history.iCloud ?? [:]).merging(history.iCloudFirstFormat ?? [:]) { $1 }
        for (key, receipt) in receipts.sorted(by: { $0.key < $1.key }) {
            lines.append("receipt|\(key)|\(receipt.path)|\(receipt.digest)|\(receipt.removedLocally == true)")
            if receipt.removedLocally != true, !walk(receipt.path) { return nil }
        }
        lines.append("stopped|\((history.iCloudStopped ?? []).sorted().joined(separator: ","))")
        return lines.joined(separator: "\n")
    }

    /// Swaps `package` into `target` (`replacing` the local digest Atlas checked, or into an empty
    /// place when nil), swapping back if the folder changed in the meantime.
    private func apply(_ package: CloudSkill, to target: URL, replacing digest: String?, history: inout History) throws {
        let manager = FileManager.default
        let parent = target.deletingLastPathComponent()
        // A removed skill and its parent may both be missing. Resolve an existing ancestor
        // before recreating the path, since Foundation leaves missing paths unresolved.
        var ancestor = parent
        while ancestor.path != "/", !exists(ancestor) {
            ancestor = ancestor.deletingLastPathComponent()
        }
        guard !isSymbolicLink(ancestor), ancestor.resolvingSymlinksInPath().path == ancestor.standardizedFileURL.path else {
            throw AtlasError("The skill path contains a symbolic link (\(target.path)).")
        }
        try manager.createDirectory(at: parent, withIntermediateDirectories: true)
        let staging = parent.appending(path: ".atlas-sync-\(UUID().uuidString)", directoryHint: .isDirectory)
        var cleanUp = true
        defer { if cleanUp { try? manager.removeItem(at: staging) } }
        try package.write(to: staging)
        let flags = digest == nil ? RENAME_EXCL : RENAME_SWAP
        let oldIdentity = FileIdentity(target)
        if let digest, try CloudSkill(folder: target).digest != digest {
            throw AtlasError("The local skill changed during sync. Try again.")
        }
        guard renamex_np(staging.path, target.path, UInt32(flags)) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        if let digest, (try? CloudSkill(folder: staging).digest) != digest {
            if renamex_np(staging.path, target.path, UInt32(RENAME_SWAP)) != 0 {
                cleanUp = false
                throw AtlasError("The local skill changed during sync. The previous folder is at \(staging.path).")
            }
            throw AtlasError("The local skill changed during sync. Try again.")
        }
        let file = target.appending(path: "SKILL.md").path
        let previous = history.locations[file]
        let now = AtlasClock.now
        let installation = digest == nil
            ? Installation(date: now, source: "iCloud Drive", fingerprint: try? PackageScanner.inventory(of: target).fingerprint)
            : (oldIdentity == previous?.identity ? previous?.installation : nil)
        history.locations[file] = Seen(
            identity: FileIdentity(target), firstSeen: previous?.firstSeen ?? now, installation: installation
        )
        syncLinkedReceipts(to: target, replacing: oldIdentity, identity: FileIdentity(target), installation: installation, history: &history)
    }
}
