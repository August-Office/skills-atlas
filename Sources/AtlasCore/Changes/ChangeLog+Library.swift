import Darwin
import Foundation

extension Library {
    var changesFile: URL { stateDirectory.appending(path: "changes.json") }

    public func loadChangeLog() throws -> ChangeLog {
        guard FileManager.default.fileExists(atPath: changesFile.path) else { return ChangeLog() }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(ChangeLog.self, from: Data(contentsOf: changesFile))
    }

    func saveChangeLog(_ log: ChangeLog) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(log)
        guard (try? Data(contentsOf: changesFile)) != data else { return }
        try FileManager.default.createDirectory(at: changesFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: changesFile, options: .atomic)
    }

    public func recordChange(_ record: ChangeRecord) throws {
        var log = try loadChangeLog()
        log.append(record)
        try saveChangeLog(log)
    }

    public func markChangeUndone(_ id: UUID) throws {
        var log = try loadChangeLog()
        guard let index = log.entries.firstIndex(where: { $0.id == id }) else {
            throw AtlasError("Atlas couldn’t find that change.")
        }
        log.entries[index].undoneAt = AtlasClock.now
        try saveChangeLog(log)
    }

    /// Captures install receipt data after a successful install.
    public func installRecord(folder: URL, skillName: String, fingerprint: String) -> InstallRecord {
        InstallRecord(folder: folder, skillName: skillName, fingerprint: fingerprint)
    }

    /// Reads history before a removal so undo can restore the install record.
    public func removalHistory(for location: SkillLocation) -> Library.Seen? {
        (try? loadHistory())?.locations[location.id]
    }

    /// Moves a copy to the Trash and returns the record Undo needs. With `everyMac`, a synced copy
    /// first leaves iCloud with a marker that has the other Macs remove theirs; if the Trash then
    /// refuses the folder, it's shared again, so a copy that stays here keeps syncing.
    public func recordedMoveToTrash(_ location: SkillLocation, everyMac: Bool = false) throws -> (URL?, RemovalRecord) {
        let seen = removalHistory(for: location)
        let synced = everyMac && location.isICloudManaged ? try removeFromICloudEverywhere(location) : nil
        let trash: URL?
        do {
            trash = try moveToTrash(location)
        } catch {
            if let synced { try? undoRemovalFromICloud(location.folder, name: synced) }
            throw error
        }
        var record = RemovalRecord(
            location: location,
            trashed: trash ?? URL(fileURLWithPath: location.folder.path),
            history: seen
        )
        record.removedFromEveryMac = synced
        return (trash, record)
    }

    /// Undoes `entry`. A removal from every Mac is shared to iCloud again only while `iCloudEnabled`.
    public func undoChange(_ entry: ChangeRecord, iCloudEnabled: Bool = false) throws {
        guard !entry.isUndone else { throw AtlasError("This change was already undone.") }
        switch entry.payload {
        case .healthFix(let record): try undoHealthFixRecord(record)
        case .keepOneCopy(let record):
            let failures = undoKeepOneCopyRecord(record)
            if let failure = failures.first {
                throw AtlasError(failure.message)
            }
        case .removal(let record): try undoRemoval(record, iCloudEnabled: iCloudEnabled)
        case .install(let record): try undoInstall(record)
        }
        try markChangeUndone(entry.id)
    }

    func undoHealthFixRecord(_ record: HealthFixRecord) throws {
        let folder = URL(fileURLWithPath: record.folderPath, isDirectory: true)
        if record.target == .brokenLink {
            throw AtlasError("The broken link is in the Trash. Open the Trash and choose Put Back to restore it.")
        }
        if let fingerprint = record.fingerprint,
           (try? PackageScanner.inventory(of: folder))?.fingerprint != fingerprint {
            throw AtlasError("This skill changed on disk since Atlas fixed it, so it can’t be undone.")
        }
        let fix = HealthFix(
            target: record.target, skillName: record.skillName, folder: folder,
            fingerprint: record.fingerprint, changes: [], operations: [], resolvedFindingIDs: []
        )
        let backup = record.backupPath.map { URL(fileURLWithPath: $0, isDirectory: true) }
        try undoHealthFix(AppliedHealthFix(fix: fix, backup: backup))
    }

    func undoRemoval(_ record: RemovalRecord, iCloudEnabled: Bool = false) throws {
        let folder = URL(fileURLWithPath: record.folderPath, isDirectory: true)
        let trashed = URL(fileURLWithPath: record.trashedPath)
        let manager = FileManager.default
        guard !manager.fileExists(atPath: folder.path) else {
            throw AtlasError("Something else is at this path now, so Atlas left it alone.")
        }
        let stillThere = manager.fileExists(atPath: trashed.path)
            || (try? manager.destinationOfSymbolicLink(atPath: trashed.path)) != nil
        guard stillThere else { throw AtlasError("The copy is no longer in the Trash.") }
        try manager.moveItem(at: trashed, to: folder)
        var history = try loadHistory()
        if let saved = record.history { history.locations[record.locationID] = saved }
        // Removing an iCloud-synced copy marked it removed here; putting it back resumes syncing it.
        if let key = history.iCloud?.first(where: { $0.value.path == folder.path && $0.value.removedLocally == true })?.key {
            history.iCloud?[key]?.removedLocally = nil
        }
        try saveHistory(history)
        // Removed from every Mac: share it again, which also withdraws the removal marker. The
        // folder is back either way; if iCloud can't take it now, Choose Skills can share it later.
        if let name = record.removedFromEveryMac, iCloudEnabled {
            try? undoRemovalFromICloud(folder, name: name)
        }
    }

    func undoInstall(_ record: InstallRecord) throws {
        let folder = URL(fileURLWithPath: record.folderPath, isDirectory: true)
        let manager = FileManager.default
        guard manager.fileExists(atPath: folder.path) else {
            throw AtlasError("This copy is already gone, so there’s nothing to undo.")
        }
        if let inventory = try? PackageScanner.inventory(of: folder), inventory.fingerprint != record.fingerprint {
            throw AtlasError("This skill changed on disk since Atlas installed it, so it can’t be undone.")
        }
        // Check every other folder first, so undo never trashes the real copy and leaves links to it.
        let target = folder.resolvingSymlinksInPath().standardizedFileURL.path
        var links: [URL] = []
        var copies: [URL] = []
        for path in record.otherPaths ?? [] {
            let other = URL(fileURLWithPath: path, isDirectory: false)
            var info = stat()
            guard lstat(other.path, &info) == 0 else { continue }
            if (info.st_mode & S_IFMT) == S_IFLNK {
                guard other.resolvingSymlinksInPath().standardizedFileURL.path == target else {
                    throw AtlasError("\((path as NSString).abbreviatingWithTildeInPath) now points somewhere else, so Atlas left the install alone.")
                }
                links.append(other)
            } else {
                guard (try? PackageScanner.inventory(of: other))?.fingerprint == record.fingerprint else {
                    throw AtlasError("\((path as NSString).abbreviatingWithTildeInPath) changed since Atlas installed it, so the install can’t be undone.")
                }
                copies.append(other)
            }
        }
        var history = try loadHistory()
        for item in links + copies {
            try manager.trashItem(at: item, resultingItemURL: nil)
            history.locations.removeValue(forKey: item.appending(path: "SKILL.md").path)
        }
        try manager.trashItem(at: URL(fileURLWithPath: folder.path, isDirectory: false), resultingItemURL: nil)
        history.locations.removeValue(forKey: record.skillFilePath)
        try saveHistory(history)
    }

    public func undoKeepOneCopyRecord(_ record: KeepOneCopyRecord) -> [(path: String, message: String)] {
        var failures: [(path: String, message: String)] = []
        let manager = FileManager.default
        for change in record.changes.reversed() {
            let path = change.folderPath
            do {
                if let move = record.move, move.toPath == path {
                    if move.linkedBack {
                        guard (try? manager.destinationOfSymbolicLink(atPath: move.fromPath)) == move.toPath else {
                            throw AtlasError("Something else is at \((move.fromPath as NSString).abbreviatingWithTildeInPath) now, so Atlas left it alone.")
                        }
                        guard unlink(move.fromPath) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
                    }
                    try manager.moveItem(at: URL(fileURLWithPath: move.toPath), to: URL(fileURLWithPath: move.fromPath))
                    var history = try loadHistory()
                    history.locations[move.toFilePath] = nil
                    if let saved = move.history { history.locations[move.fromFilePath] = saved }
                    try saveHistory(history)
                }
                if let linkTarget = change.linkTarget {
                    guard (try? manager.destinationOfSymbolicLink(atPath: path)) == linkTarget else {
                        throw AtlasError("Something else is at this path now, so Atlas left it alone.")
                    }
                    guard unlink(path) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
                }
                guard let trashedPath = change.trashedPath, manager.fileExists(atPath: trashedPath)
                        || (try? manager.destinationOfSymbolicLink(atPath: trashedPath)) != nil else {
                    throw AtlasError("The copy is no longer in the Trash.")
                }
                let destination = URL(fileURLWithPath: path, isDirectory: true)
                try manager.moveItem(at: URL(fileURLWithPath: trashedPath), to: destination)
                if let saved = change.history {
                    var history = try loadHistory()
                    history.locations[change.filePath] = saved
                    try saveHistory(history)
                }
            } catch {
                failures.append((path, error.localizedDescription))
            }
        }
        if !failures.isEmpty { return failures }
        return []
    }
}