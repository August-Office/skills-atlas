import Darwin
import Foundation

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

/// A synced skill removed from this Mac. It stays in iCloud for the other Macs, and Restore brings it back here.
/// Written in place of a skill removed from every Mac.
struct CloudRemoval: Codable {
    /// The files that were removed. A Mac whose copy still has them moves it to the Trash.
    let digest: String
    let removedBy: String?
    let removedAt: Date

    static let suffix = ".removed"
    static let lifetime: TimeInterval = 30 * 24 * 3600
}

public struct ICloudSkillCopy: Identifiable, Equatable, Sendable {
    /// The receipt key.
    public let id: String
    public let name: String
    /// Where it was on this Mac, and where Restore puts it.
    public let path: String
}

extension Library {
    // MARK: Folder

    static func skillsFolder(in folder: URL) -> URL {
        folder.appending(path: CloudSkillFile.folderName, directoryHint: .isDirectory)
    }

    public func prepareICloudFolder(_ folder: URL) throws {
        let drive = folder.deletingLastPathComponent()
        guard isFolder(drive) else {
            throw AtlasError("Turn on iCloud Drive in System Settings, then try again.")
        }
        try ensureFolder(folder)
        _ = try CloudSkillStore(folder: folder).filenames()
        try ensureFolder(Self.skillsFolder(in: folder))
        _ = try CloudSkillStore(folder: Self.skillsFolder(in: folder)).filenames()
    }

    private func ensureFolder(_ folder: URL) throws {
        if !exists(folder) {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        }
    }

    // MARK: Sharing

    /// Starts syncing a personal skill folder. When iCloud already has this skill with different
    /// files, nothing is replaced: the next sync reports a conflict to resolve.
    public func addToICloud(_ location: SkillLocation, folder: URL) throws {
        let name = location.manifest.name
        guard location.scope == .personal, !location.linked, isInstallableSkillName(name) else {
            throw AtlasError("Choose a personal skill folder with a valid name to sync.")
        }
        try prepareICloudFolder(folder)
        let store = CloudSkillStore(folder: Self.skillsFolder(in: folder))
        let key = CloudSkillFile.receiptKey(for: name)
        let filename = CloudSkillFile.filename(for: name)
        let path = location.folder.standardizedFileURL.path
        var history = try loadHistory()
        if let existing = history.iCloud?[key], existing.removedLocally != true, existing.path != path {
            throw AtlasError("Another copy of \(name) already syncs, at \(abbreviate(existing.path)). Stop syncing it first, or make the copies match.")
        }
        if history.iCloud?.contains(where: { $0.key != key && $0.value.path == path && $0.value.removedLocally != true }) == true {
            throw AtlasError("This folder already syncs. Sync iCloud to finish moving it to the current format.")
        }
        let local = try CloudSkill(folder: location.folder)
        _ = try local.manifest(named: name)
        let digest: String
        if try store.filenames().contains(filename) {
            guard let remote = try store.read(filename: filename) else {
                throw AtlasError("The existing iCloud copy is still downloading. Try again shortly.")
            }
            // No shared starting point: matching files simply sync; different ones become a conflict.
            digest = remote.digest == local.digest ? local.digest : ""
        } else {
            try store.write(local.with(cloudInfo(for: location.folder, name: name)), filename: filename, replacing: nil)
            digest = local.digest
        }
        history.iCloud = (history.iCloud ?? [:]).merging([key: CloudReceipt(path: path, digest: digest)]) { $1 }
        history.iCloudStopped?.remove(key)
        // Sharing it again overrides an earlier removal from every Mac.
        try store.remove(filename: name + CloudRemoval.suffix)
        lastICloudSync = nil
        try saveHistory(history)
    }

    /// Shares every personal skill on this Mac that isn't in iCloud yet, so other Macs install it on
    /// their next sync. A skill with several folders here syncs one: the shared `~/.agents/skills`
    /// copy when there is one, otherwise the copy the most agents read. Skills someone stopped
    /// syncing, and skills still in the first format, are left for later; the summary says why
    /// others couldn't be shared.
    public func addAllToICloud(_ skills: [Skill], folder: URL) throws -> ICloudShareSummary {
        try prepareICloudFolder(folder)
        let history = try loadHistory()
        let receipts = history.iCloud ?? [:]
        let stopped = history.iCloudStopped ?? []
        let syncedPaths = Set(receipts.values.map { URL(fileURLWithPath: $0.path).standardizedFileURL.path })
        let firstFormat = Set(try CloudSkillStore(folder: folder).keys().map(\.name))
        var added = 0
        var skipped: [String] = []
        for skill in skills {
            let copies = skill.locations.filter {
                $0.scope == .personal && !$0.linked && isInstallableSkillName($0.manifest.name) && !isNested($0.folder)
            }
            for (name, group) in Dictionary(grouping: copies, by: \.manifest.name) {
                let key = CloudSkillFile.receiptKey(for: name)
                guard receipts[key] == nil, !stopped.contains(key), !firstFormat.contains(name),
                      !group.contains(where: { syncedPaths.contains($0.folder.standardizedFileURL.path) }),
                      let chosen = Self.preferredCopy(group.map(\.folder), agents: { url in
                          group.first { $0.folder.standardizedFileURL.path == url.path }?.agents.count ?? 0
                      }),
                      let location = group.first(where: { $0.folder.standardizedFileURL.path == chosen.path })
                else { continue }
                do {
                    try addToICloud(location, folder: folder)
                    added += 1
                } catch {
                    skipped.append("\(name): \(error.localizedDescription)")
                }
            }
        }
        return ICloudShareSummary(added: added, skipped: skipped.sorted())
    }

    /// Takes the skill out of iCloud on every Mac. Each Mac keeps the folder it has.
    public func stopSyncing(_ location: SkillLocation, folder: URL) throws {
        let history = try loadHistory()
        guard location.isICloudManaged,
              let key = history.iCloud?.first(where: { $0.value.path == location.folder.path && $0.value.removedLocally != true })?.key
        else { throw AtlasError("This location is no longer syncing.") }
        try stopSyncing(key: key, folder: folder)
    }

    /// The list of skills to sync: one entry per personal skill name, with the folder that syncs
    /// (or would) and whether it does now.
    public func iCloudChoices(_ skills: [Skill]) throws -> [ICloudSyncChoice] {
        let history = try loadHistory()
        let receipts = history.iCloud ?? [:]
        let stopped = history.iCloudStopped ?? []
        var choices: [ICloudSyncChoice] = []
        for skill in skills {
            let copies = skill.locations.filter { $0.scope == .personal && !$0.linked && isInstallableSkillName($0.manifest.name) }
            for (name, group) in Dictionary(grouping: copies, by: \.manifest.name) {
                let key = CloudSkillFile.receiptKey(for: name)
                let synced = receipts[key].flatMap { receipt in
                    receipt.removedLocally == true ? nil : group.first { $0.folder.standardizedFileURL.path == receipt.path }
                }
                let topLevel = group.filter { !isNested($0.folder) }
                guard let location = synced ?? Self.preferredCopy((topLevel.isEmpty ? group : topLevel).map(\.folder), agents: { url in
                    group.first { $0.folder.standardizedFileURL.path == url.path }?.agents.count ?? 0
                }).flatMap({ chosen in group.first { $0.folder.standardizedFileURL.path == chosen.path } })
                else { continue }
                choices.append(ICloudSyncChoice(name: name, location: location, isSynced: synced != nil,
                                                isStopped: stopped.contains(key), isNested: topLevel.isEmpty))
            }
        }
        return choices.sorted { $0.name < $1.name }
    }

    /// Applies the list of skills to sync: shares `add`, takes `stop` out of iCloud (each Mac keeps
    /// its folder), and keeps `exclude` out of automatic sharing without changing iCloud.
    public func applyICloudChoices(add: [SkillLocation], stop: [String], exclude: [String], folder: URL) -> [String] {
        var failures: [String] = []
        for location in add {
            do { try addToICloud(location, folder: folder) }
            catch { failures.append("\(location.manifest.name): \(error.localizedDescription)") }
        }
        for name in stop {
            do { try stopSyncing(key: CloudSkillFile.receiptKey(for: name), folder: folder) }
            catch { failures.append("\(name): \(error.localizedDescription)") }
        }
        if !exclude.isEmpty, var history = try? loadHistory() {
            history.iCloudStopped = (history.iCloudStopped ?? []).union(exclude.map(CloudSkillFile.receiptKey(for:)))
            lastICloudSync = nil
            do { try saveHistory(history) } catch { failures.append(error.localizedDescription) }
        }
        return failures
    }

    /// Removes the skill from iCloud and leaves a marker so the other Macs move their copies to the
    /// Trash too. This Mac's copy is left for the caller to remove.
    public func removeFromICloudEverywhere(_ location: SkillLocation, folder: URL) throws {
        var history = try loadHistory()
        guard let entry = history.iCloud?.first(where: { $0.value.path == location.folder.path && $0.value.removedLocally != true }),
              let name = CloudSkillFile.name(ofReceiptKey: entry.key)
        else { throw AtlasError("This copy doesn’t sync, so there’s nothing to remove from your other Macs.") }
        try prepareICloudFolder(folder)
        let skills = Self.skillsFolder(in: folder)
        let store = CloudSkillStore(folder: skills)
        // The digest the other Macs compare with: what iCloud holds, which is what they last synced.
        let digest = (try? store.read(filename: CloudSkillFile.filename(for: name)))??.digest ?? entry.value.digest
        let marker = CloudRemoval(digest: digest, removedBy: Self.macName, removedAt: AtlasClock.now)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(marker).write(to: skills.appending(path: name + CloudRemoval.suffix), options: .atomic)
        try store.remove(filename: CloudSkillFile.filename(for: name))
        history.iCloud?.removeValue(forKey: entry.key)
        history.iCloudStopped = (history.iCloudStopped ?? []).union([entry.key])
        lastICloudSync = nil
        try saveHistory(history)
    }

    private func stopSyncing(key: String, folder: URL) throws {
        var history = try loadHistory()
        if let name = CloudSkillFile.name(ofReceiptKey: key) {
            try CloudSkillStore(folder: Self.skillsFolder(in: folder)).remove(filename: CloudSkillFile.filename(for: name))
        } else if let firstFormat = CloudSkillKey(filename: key) {
            try CloudSkillStore(folder: folder).remove(firstFormat)
        }
        history.iCloud?.removeValue(forKey: key)
        history.iCloudStopped = (history.iCloudStopped ?? []).union([key])
        lastICloudSync = nil
        try saveHistory(history)
    }

    // MARK: Sync pass

    public func syncICloud(folder: URL) throws -> ICloudSyncReport {
        try prepareICloudFolder(folder)
        let root = CloudSkillStore(folder: folder)
        let store = CloudSkillStore(folder: Self.skillsFolder(in: folder))
        var history = try loadHistory()
        // The app syncs whenever the iCloud folder or a synced folder changes, and on a timer; a full
        // pass reads and hashes every synced skill on both sides. When nothing in iCloud or in the synced local folders has changed since a clean pass,
        // the answer is the same, so return it without the reads.
        if let last = lastICloudSync, last.signature == iCloudSignature(folder: folder, history: history) {
            let report = last.report
            return ICloudSyncReport(
                count: report.count, downloading: 0, issues: [], libraryChanged: false,
                removedCopies: report.removedCopies, conflicts: report.conflicts,
                states: report.states, stopped: report.stopped
            )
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

        let migration = migrateFirstFormat(root: root, store: store, history: &history)
        issues += migration.issues
        downloading += migration.downloading

        let names = try store.filenames().compactMap(CloudSkillFile.name(of:))
        for name in names {
            let key = CloudSkillFile.receiptKey(for: name)
            if let receipt = history.iCloud?[key], receipt.removedLocally == true {
                removedCopies.append(ICloudSkillCopy(id: key, name: name, path: receipt.path))
                states[name] = .removedHere
                continue
            }
            do {
                guard let remote = try store.read(filename: CloudSkillFile.filename(for: name)) else {
                    downloading += 1
                    states[name] = .downloading
                    continue
                }
                _ = try remote.manifest(named: name)
                switch try sync(remote, name: name, store: store, history: &history) {
                case .synced:
                    if store.isUploading(filename: CloudSkillFile.filename(for: name)) {
                        uploading += 1
                        states[name] = .uploading
                    } else {
                        states[name] = .synced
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

        let removals = applyRemovalMarkers(store: store, active: Set(names), history: &history)
        issues += removals.issues

        // A skill gone from iCloud was stopped on another Mac: stop it here too, keeping the folder.
        let active = Set(names.map(CloudSkillFile.receiptKey(for:)))
        var stopped = history.iCloudStopped ?? []
        for (key, receipt) in history.iCloud ?? [:] where CloudSkillFile.name(ofReceiptKey: key) != nil && !active.contains(key) {
            if receipt.removedLocally != true {
                history.iCloud?.removeValue(forKey: key)
                stopped.insert(key)
            }
        }
        stopped.subtract(active)
        history.iCloudStopped = stopped.isEmpty && previousStopped == nil ? nil : stopped

        let changed = (history.iCloud ?? [:]) != previous || history.locations != previousLocations
            || history.iCloudStopped != previousStopped
        if changed { try saveHistory(history) }
        let report = ICloudSyncReport(
            count: names.count, downloading: downloading, issues: issues, libraryChanged: changed || !removals.trashed.isEmpty,
            removedCopies: removedCopies.sorted { $0.name < $1.name }, conflicts: conflicts, migrated: migration.migrated,
            states: states, stopped: Set(stopped.compactMap(CloudSkillFile.name(ofReceiptKey:))),
            removedElsewhere: removals.trashed, trashedItems: removals.items
        )
        // Only a clean pass is remembered: downloads, uploads and problems may finish without any
        // file here changing.
        if issues.isEmpty, downloading == 0, uploading == 0, let signature = iCloudSignature(folder: folder, history: history) {
            lastICloudSync = (signature, report)
        }
        return report
    }

    private enum SyncOutcome {
        case synced
        /// The synced folder is gone from this Mac, so it's now listed under Removed from This Mac.
        case removedLocally(path: String)
        case conflict(ICloudConflict)
    }

    private func sync(_ remote: CloudSkill, name: String, store: CloudSkillStore, history: inout History) throws -> SyncOutcome {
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
            let candidates = personalCopies(named: name).filter { !syncedElsewhere.contains($0.path) }
            target = Self.preferredCopy(candidates, hint: remote.info?.folder.map { discovery.home.appending(path: $0).standardizedFileURL })
                ?? placement(for: name, info: remote.info)
        }
        guard target.standardizedFileURL.path == target.resolvingSymlinksInPath().path else {
            throw AtlasError("The local skill path points to a link. \(target.path)")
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
            try install(remote, name: name, at: target, history: &history)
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
            try store.write(local.with(cloudInfo(for: target, name: name)), filename: filename, replacing: remote.digest)
            digest = local.digest
        } else {
            return .conflict(ICloudConflict(
                id: key, name: name, path: target.path, changedBy: remote.info?.changedBy, changedAt: remote.info?.changedAt,
                localDigest: local.digest, remoteDigest: remote.digest
            ))
        }
        recordICloud(key, path: target.path, digest: digest, in: &history)
        return .synced
    }

    /// Installs a skill new to this Mac at `target`, then links the agents the sending Mac used it
    /// with that don't read `target`, the way an install for several agents does.
    private func install(_ remote: CloudSkill, name: String, at target: URL, history: inout History) throws {
        for agent in agentsReading(target) { try checkNameNotReserved(name, for: agent) }
        try apply(remote, to: target, replacing: nil, history: &history)
        recordICloud(CloudSkillFile.receiptKey(for: name), path: target.path, digest: remote.digest, in: &history)
        let wanted = remote.info?.knownAgents ?? []
        guard !wanted.isEmpty,
              let realAgent = discovery.registry.all.map(\.agent).first(where: {
                  destination(for: name, agent: $0, project: nil).standardizedFileURL.path == target.standardizedFileURL.path
              })
        else { return }
        // Linking reads and writes the receipts itself, so they're saved first and read back after.
        try saveHistory(history)
        let reading = agentsReading(target)
        let present = Set(agentStatuses().filter { $0.state == .configured || $0.state == .installed }.map(\.definition.agent))
        for agent in wanted where !reading.contains(agent) && present.contains(agent) {
            // Something already at the agent's place stays; the agent keeps what it has.
            _ = try? linkInstall(name: name, from: realAgent, to: agent)
        }
        history = try loadHistory()
    }

    // MARK: Removed from every Mac

    /// Acts on the removal markers in iCloud: a skill removed on another Mac goes to the Trash here
    /// too while this Mac's copy still has the files that were removed; a copy changed here is kept
    /// and stops syncing. Either way the name stays out of automatic sharing. Old markers are deleted.
    private func applyRemovalMarkers(store: CloudSkillStore, active: Set<String>, history: inout History)
        -> (trashed: [String], items: [URL], issues: [String]) {
        var trashed: [String] = []
        var items: [URL] = []
        func trash(_ path: String) throws {
            var result: NSURL?
            try FileManager.default.trashItem(at: URL(fileURLWithPath: path, isDirectory: false), resultingItemURL: &result)
            if let result = result as URL? { items.append(result) }
        }
        var issues: [String] = []
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        for filename in (try? store.filenames()) ?? [] where filename.hasSuffix(CloudRemoval.suffix) {
            let name = String(filename.dropLast(CloudRemoval.suffix.count))
            guard isInstallableSkillName(name) else { continue }
            let url = store.folder.appending(path: filename)
            guard let data = try? Data(contentsOf: url), let marker = try? decoder.decode(CloudRemoval.self, from: data) else {
                // Still downloading, or unreadable: look again next pass.
                try? FileManager.default.startDownloadingUbiquitousItem(at: url)
                continue
            }
            if AtlasClock.now.timeIntervalSince(marker.removedAt) > CloudRemoval.lifetime {
                try? store.remove(filename: filename)
            }
            // Shared again since: the marker no longer applies.
            guard !active.contains(name) else { continue }
            let key = CloudSkillFile.receiptKey(for: name)
            history.iCloudStopped = (history.iCloudStopped ?? []).union([key])
            guard let receipt = history.iCloud?.removeValue(forKey: key), receipt.removedLocally != true else { continue }
            let folder = URL(fileURLWithPath: receipt.path, isDirectory: true)
            guard isFolder(folder), !isSymbolicLink(folder) else { continue }
            let by = marker.removedBy.map { " on \($0)" } ?? ""
            guard (try? CloudSkill(folder: folder).digest) == marker.digest else {
                issues.append("\(name): removed from iCloud\(by). This Mac’s copy has changes, so Atlas kept it and stopped syncing it.")
                continue
            }
            do {
                // Agents linked to the folder would be left with broken links, so those go too.
                let real = folder.resolvingSymlinksInPath().standardizedFileURL.path
                for agent in discovery.registry.all.map(\.agent) {
                    let place = destination(for: name, agent: agent, project: nil)
                    if isSymbolicLink(place), place.resolvingSymlinksInPath().standardizedFileURL.path == real {
                        try trash(place.path)
                    }
                }
                try trash(folder.path)
                history.locations.removeValue(forKey: folder.appending(path: "SKILL.md").path)
                trashed.append(name)
            } catch {
                issues.append("\(name): removed from iCloud\(by), but Atlas couldn’t move this Mac’s copy to the Trash. \(error.localizedDescription)")
            }
        }
        return (trashed.sorted(), items, issues)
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
    private func migrateFirstFormat(root: CloudSkillStore, store: CloudSkillStore, history: inout History) -> MigrationResult {
        var result = MigrationResult()
        let firstFormat = (try? root.keys()) ?? []
        let inStore = Set((try? store.filenames()) ?? [])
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
                if inStore.contains(filename) {
                    guard let existing = try store.read(filename: filename) else {
                        result.downloading += 1
                        continue
                    }
                    kept = existing
                } else {
                    let chosen = firstFormatChoice(versions, root: root, history: history)
                    _ = try chosen.skill.manifest(named: name)
                    let path = history.iCloud?[chosen.key.filename]?.path
                        ?? destination(for: name, agent: chosen.key.agent, project: nil).path
                    let info = CloudSkillInfo(
                        folder: homeRelative(URL(fileURLWithPath: path)),
                        agents: Set(keys.map(\.agent.rawValue)).sorted(),
                        changedBy: Self.macName,
                        changedAt: root.modificationDate(filename: chosen.key.filename)
                    )
                    try store.write(chosen.skill.with(info), filename: filename, replacing: nil)
                    kept = chosen.skill
                }
                var saved: Set<String> = [kept.digest]
                for version in versions where saved.insert(version.skill.digest).inserted {
                    try backUpICloudVersion(version.skill, name: name)
                }
                for key in keys { try root.remove(key) }
                result.migrated += 1
            } catch {
                result.issues.append("\(name): \(error.localizedDescription)")
            }
        }
        moveFirstFormatReceipts(root: root, store: store, history: &history)
        return result
    }

    /// The first-format version to keep: the one synced here for this Mac's preferred folder, else the newest file.
    private func firstFormatChoice(_ versions: [(key: CloudSkillKey, skill: CloudSkill)], root: CloudSkillStore,
                                   history: History) -> (key: CloudSkillKey, skill: CloudSkill) {
        let local = versions.compactMap { version -> URL? in
            guard let receipt = history.iCloud?[version.key.filename], receipt.removedLocally != true else { return nil }
            let url = URL(fileURLWithPath: receipt.path, isDirectory: true)
            return isFolder(url) && !isSymbolicLink(url) ? url : nil
        }
        if let folder = Self.preferredCopy(local),
           let version = versions.first(where: { history.iCloud?[$0.key.filename]?.path == folder.path }) {
            return version
        }
        return versions.max { (root.modificationDate(filename: $0.key.filename) ?? .distantPast)
            < (root.modificationDate(filename: $1.key.filename) ?? .distantPast) } ?? versions[0]
    }

    /// Replaces this Mac's first-format receipts for each skill no longer in the first format with
    /// one current-format receipt for the preferred folder. The other folders stay as ordinary copies.
    private func moveFirstFormatReceipts(root: CloudSkillStore, store: CloudSkillStore, history: inout History) {
        guard let pending = try? Set(root.keys().map(\.filename)),
              let names = try? Set(store.filenames().compactMap(CloudSkillFile.name(of:))) else { return }
        var receipts = history.iCloud ?? [:]
        var stopped = history.iCloudStopped ?? []
        let firstFormat = receipts.compactMap { key, receipt in CloudSkillKey(filename: key).map { ($0, receipt) } }
        for (name, group) in Dictionary(grouping: firstFormat, by: { $0.0.name }) {
            // Wait while any of its first-format files is still there, such as one still downloading.
            guard group.allSatisfy({ !pending.contains($0.0.filename) }) else { continue }
            for (key, _) in group {
                receipts.removeValue(forKey: key.filename)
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
        history.iCloud = receipts
        history.iCloudStopped = stopped.isEmpty && history.iCloudStopped == nil ? nil : stopped
    }

    // MARK: Conflicts and restoring

    /// The differences between this Mac's copy and the iCloud copy, with this Mac's as the baseline.
    public func compareICloudConflict(_ conflict: ICloudConflict, folder: URL) throws -> PackageDifference {
        let remote = try readCurrent(conflict.name, folder: folder)
        let staging = FileManager.default.temporaryDirectory
            .appending(path: "atlas-icloud-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: staging) }
        try remote.write(to: staging)
        return try compare(URL(fileURLWithPath: conflict.path, isDirectory: true), staging)
    }

    /// Settles a conflict by keeping one side. Fails without changing anything if either side
    /// changed after the conflict was found, so the person never keeps something they didn't see.
    public func resolveICloudConflict(_ conflict: ICloudConflict, keep choice: ICloudConflictChoice, folder: URL) throws {
        let store = CloudSkillStore(folder: Self.skillsFolder(in: folder))
        let target = URL(fileURLWithPath: conflict.path, isDirectory: true)
        let remote = try readCurrent(conflict.name, folder: folder)
        let local = try CloudSkill(folder: target)
        guard local.digest == conflict.localDigest, remote.digest == conflict.remoteDigest else {
            throw AtlasError("One of the copies changed since Atlas compared them. Sync iCloud and review the skill again.")
        }
        var history = try loadHistory()
        switch choice {
        case .thisMac:
            _ = try local.manifest(named: conflict.name)
            // Keep the iCloud version in Earlier Versions too, so either choice can be undone here.
            try backUpICloudVersion(remote, name: conflict.name)
            try store.write(local.with(cloudInfo(for: target, name: conflict.name)),
                            filename: CloudSkillFile.filename(for: conflict.name), replacing: remote.digest)
            recordICloud(conflict.id, path: target.path, digest: local.digest, in: &history)
        case .iCloud:
            _ = try remote.manifest(named: conflict.name)
            try backUpBeforeICloud(target, name: conflict.name)
            try apply(remote, to: target, replacing: local.digest, history: &history)
            recordICloud(conflict.id, path: target.path, digest: remote.digest, in: &history)
        }
        lastICloudSync = nil
        try saveHistory(history)
    }

    /// Puts a skill removed from this Mac back where it synced from, from the iCloud copy.
    public func restoreICloudCopy(_ copy: ICloudSkillCopy, folder: URL) throws {
        var history = try loadHistory()
        guard let receipt = history.iCloud?[copy.id], receipt.removedLocally == true,
              let name = CloudSkillFile.name(ofReceiptKey: copy.id),
              try CloudSkillStore(folder: Self.skillsFolder(in: folder)).filenames().contains(CloudSkillFile.filename(for: name))
        else { throw AtlasError("This skill is no longer available in iCloud Drive.") }
        let remote = try readCurrent(name, folder: folder)
        let target = URL(fileURLWithPath: receipt.path, isDirectory: true)
        if exists(target) {
            // Something is already back at the old path. Sync it normally rather than replace it.
            guard try CloudSkill(folder: target).digest == remote.digest else {
                throw AtlasError("A different folder is now at \(abbreviate(target.path)). Move it away, then restore again.")
            }
            recordICloud(copy.id, path: target.path, digest: remote.digest, in: &history)
        } else {
            try install(remote, name: name, at: target, history: &history)
        }
        lastICloudSync = nil
        try saveHistory(history)
    }

    private func readCurrent(_ name: String, folder: URL) throws -> CloudSkill {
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
        let inventory = try PackageScanner.inventory(of: folder)
        guard let fingerprint = inventory.fingerprint, !inventory.hasUnrestorableContents else {
            throw AtlasError("Atlas couldn’t back up this Mac’s copy, so it left it as it is. Its files can’t be restored from a backup.")
        }
        let manifest = try? inspect(folder: folder)
        let backup = try backups.save(folder, name: name, fingerprint: fingerprint, reason: .iCloud, pinned: false,
                                      receipt: nil, version: manifest?.version, lock: cliLockSnapshot(for: folder))
        backups.prune(.standard, keeping: [backup.id])
    }

    /// Saves an iCloud version to Earlier Versions on this Mac.
    private func backUpICloudVersion(_ skill: CloudSkill, name: String) throws {
        let staging = FileManager.default.temporaryDirectory
            .appending(path: "atlas-icloud-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: staging) }
        try skill.write(to: staging)
        try backUpBeforeICloud(staging, name: name)
    }

    // MARK: Placement

    /// Which of several folders syncs: `hint` when it's one of them, then the shared
    /// `~/.agents/skills` copy, then the one the most agents read, then the first by path.
    static func preferredCopy(_ folders: [URL], hint: URL? = nil, agents: (URL) -> Int = { _ in 0 }) -> URL? {
        let folders = folders.map(\.standardizedFileURL)
        if let hint = hint?.standardizedFileURL, folders.contains(hint) { return hint }
        return folders.sorted { first, second in
            let firstShared = LinkedInstallPlan.isSharedRoot(first.deletingLastPathComponent())
            let secondShared = LinkedInstallPlan.isSharedRoot(second.deletingLastPathComponent())
            if firstShared != secondShared { return firstShared }
            if agents(first) != agents(second) { return agents(first) > agents(second) }
            return first.path < second.path
        }.first
    }

    /// Where a skill new to this Mac goes: the folder the sending Mac had it in when that is a
    /// personal skills folder here too, otherwise the install folder of the first agent it used
    /// (the shared `~/.agents/skills` folder when it names none).
    private func placement(for name: String, info: CloudSkillInfo?) -> URL {
        if let relative = info?.folder {
            let url = discovery.home.appending(path: relative).standardizedFileURL
            let parent = url.deletingLastPathComponent().path
            if url.lastPathComponent == name,
               url.path.hasPrefix(discovery.home.standardizedFileURL.path + "/"),
               discovery.roots(project: nil, includePluginCache: false).contains(where: {
                   $0.scope == .personal && $0.url.standardizedFileURL.path == parent
               }) {
                return url
            }
        }
        let agent = info?.knownAgents.first ?? .codex
        return destination(for: name, agent: agent, project: nil).standardizedFileURL
    }

    /// True when `folder` sits deeper than directly inside a personal skills folder.
    private func isNested(_ folder: URL) -> Bool {
        let parent = folder.standardizedFileURL.deletingLastPathComponent().path
        return !discovery.roots(project: nil, includePluginCache: false).contains {
            $0.scope == .personal && $0.url.standardizedFileURL.path == parent
        }
    }

    /// Real personal folders of a skill, by folder or manifest name.
    private func personalCopies(named name: String) -> [URL] {
        var matches: [String: URL] = [:]
        for root in discovery.roots(project: nil, includePluginCache: false) where root.scope == .personal {
            for folder in skillFolders(in: root) where !isSymbolicLink(folder) {
                let manifest = try? inspect(folder: folder)
                if manifest?.name.lowercased() == name || folder.lastPathComponent.lowercased() == name {
                    let url = folder.standardizedFileURL
                    if url.path == folder.resolvingSymlinksInPath().path { matches[url.path] = url }
                }
            }
        }
        return matches.values.sorted { $0.path < $1.path }
    }

    /// Agents that read `folder` where it is, from the personal skills folders that contain it.
    private func agentsReading(_ folder: URL) -> Set<Agent> {
        let path = folder.standardizedFileURL.path
        var agents = Set<Agent>()
        for root in discovery.roots(project: nil, includePluginCache: false) where root.scope == .personal {
            let rootPath = root.url.standardizedFileURL.path
            if path.hasPrefix(rootPath + "/") { agents.formUnion(discovery.agents(for: root, folder: folder)) }
        }
        return agents
    }

    /// Agents that use `folder`: those that read it where it is, and those whose own folder for
    /// `name` is a link to it.
    private func agentsUsing(_ folder: URL, name: String) -> Set<Agent> {
        let real = folder.resolvingSymlinksInPath().standardizedFileURL.path
        var agents = agentsReading(folder)
        for agent in discovery.registry.all.map(\.agent) {
            let place = destination(for: name, agent: agent, project: nil)
            if isSymbolicLink(place), place.resolvingSymlinksInPath().standardizedFileURL.path == real { agents.insert(agent) }
        }
        return agents
    }

    /// What a file written from this Mac says about the skill.
    private func cloudInfo(for folder: URL, name: String) -> CloudSkillInfo {
        CloudSkillInfo(folder: homeRelative(folder), agents: agentsUsing(folder, name: name).map(\.rawValue).sorted(),
                       changedBy: Self.macName, changedAt: AtlasClock.now)
    }

    private func homeRelative(_ url: URL) -> String? {
        let home = discovery.home.standardizedFileURL.path + "/"
        let path = url.standardizedFileURL.path
        return path.hasPrefix(home) ? String(path.dropFirst(home.count)) : nil
    }

    /// This Mac's name from Sharing settings, shown on the other Macs when a change conflicts.
    nonisolated static let macName: String? = Host.current().localizedName

    // MARK: Receipts and files

    private func recordICloud(_ key: String, path: String, digest: String, in history: inout History) {
        var receipts = history.iCloud ?? [:]
        receipts[key] = CloudReceipt(path: path, digest: digest)
        history.iCloud = receipts
    }

    /// What the iCloud folder and every synced local folder look like right now: names, sizes,
    /// modification and change times, and the sync receipts. Nil when it can't be worked out cheaply.
    func iCloudSignature(folder: URL, history: History) -> String? {
        var lines: [String] = []
        func describe(_ path: String) -> String {
            var info = stat()
            guard lstat(path, &info) == 0 else { return "missing" }
            return "\(info.st_mode)|\(info.st_size)|\(info.st_ino)|\(info.st_mtimespec.tv_sec).\(info.st_mtimespec.tv_nsec)|\(info.st_ctimespec.tv_sec).\(info.st_ctimespec.tv_nsec)"
        }
        func walk(_ root: String) -> Bool {
            lines.append("\(root)|\(describe(root))")
            var stack = [root]
            while let directory = stack.popLast() {
                guard let names = try? directoryNames(atPath: directory) else { continue }
                for name in names.sorted() where name != ".DS_Store" {
                    let path = directory + "/" + name
                    lines.append("\(path)|\(describe(path))")
                    if lines.count > 20_000 { return false }
                    var info = stat()
                    if lstat(path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR { stack.append(path) }
                }
            }
            return true
        }
        guard walk(folder.standardizedFileURL.path) else { return nil }
        for (key, receipt) in (history.iCloud ?? [:]).sorted(by: { $0.key < $1.key }) {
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
