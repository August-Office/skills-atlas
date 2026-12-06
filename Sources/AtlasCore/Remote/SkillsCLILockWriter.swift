import Darwin
import Foundation

/// The lock fields Atlas changes for one skill, saved with a backup so a rollback can put them back.
public struct SkillsCLILockSnapshot: Codable, Hashable, Sendable {
    /// `global` or `project`.
    public let scope: String
    public let name: String
    /// Global lock: git tree SHA of the skill folder.
    public let skillFolderHash: String?
    /// Project lock: SHA-256 over the installed files.
    public let computedHash: String?
    public let commit: String?
    /// Global lock only. The project lock has no timestamps.
    public let updatedAt: String?
    /// A website skill's digest, in both locks. Nil for every other entry.
    public var wellKnownDigest: String? = nil
}

/// What Atlas did to the `skills` CLI lock after an update or a restore.
public enum SkillsCLILockSync: Sendable, Hashable {
    /// The copy isn't listed in a `skills` lock, so there was nothing to change.
    case notTracked
    /// The entry now matches the files on disk. `lock` is the lock file's path.
    case updated(lock: String)
    /// The lock was left as it was, for the reason given.
    case skipped(String)

    /// A sentence for the update or restore result, or nil when the copy isn't in a lock.
    public var note: String? {
        switch self {
        case .notTracked: nil
        case .updated(let lock): "Updated the Skills CLI lock at \(lock), so `skills check` agrees with this copy."
        case .skipped(let reason): reason + " `skills check` may still report an update."
        }
    }
}

/// Where a copy's entry lives in a `skills` CLI lock.
struct SkillsCLILockTarget {
    let url: URL
    let scope: SkillsCLILockEntry.Scope
    let name: String
}

/// Rewrites one entry of a `skills` CLI lock (vercel-labs/skills, `src/lock/`) in the file format the
/// CLI writes. Checked against skills 1.10.1, whose `writeLockFile` is `JSON.stringify` with a
/// two-space indent, keys sorted at every level and a final newline, for both locks.
///
/// - Global lock, version 3: an update sets `skillFolderHash` and `commit` (dropped when unknown) and
///   moves `updatedAt` to now, leaving `installedAt` and every other field as they were.
/// - Project lock, version 2: an update sets `computedHash` and `commit`; there are no timestamps.
///
/// Only the members Atlas changes get new values. Unknown fields and the values of every other member
/// stay as they were, but the file is written in the CLI's order (sorted keys), as the CLI would on its
/// next write. A lock that is damaged, or that has another version, is never written: the CLI migrates
/// version 1 and 2 global locks and version 1 project locks itself, and Atlas leaves that to it. The
/// write is atomic: a temporary file next to the lock, then a rename. Atlas holds the CLI's own
/// `<lock>.lock` guard file while it works, as the CLI does for both locks.
enum SkillsCLILockWriter {
    static let supportedGlobalVersion = 3
    static let supportedProjectVersion = 2

    /// The lock entry for the skill folder `folder`, when the folder is where the CLI installs skills.
    static func locate(folder: URL, home: URL, globalLock: URL) -> SkillsCLILockTarget? {
        let folder = folder.standardizedFileURL
        let parent = folder.deletingLastPathComponent().resolvingSymlinksInPath()
        let name = folder.lastPathComponent
        if parent.path == home.appending(path: ".agents/skills").resolvingSymlinksInPath().path {
            return SkillsCLILockTarget(url: globalLock, scope: .global, name: name)
        }
        let grand = parent.deletingLastPathComponent()
        guard parent.lastPathComponent == "skills", grand.lastPathComponent == ".agents" else { return nil }
        let lock = grand.deletingLastPathComponent().appending(path: "skills-lock.json")
        return exists(lock) ? SkillsCLILockTarget(url: lock, scope: .project, name: name) : nil
    }

    private enum Loaded {
        case missing
        case problem(String)
        case entry(OrderedJSON, stamp: Stamp)
        case noEntry
    }

    private struct Stamp: Equatable {
        let modified: Date?
        let size: Int?
    }

    private static func fileStamp(of url: URL) -> Stamp {
        let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
        return Stamp(modified: values?.contentModificationDate, size: values?.fileSize)
    }

    private static func load(_ target: SkillsCLILockTarget) -> Loaded {
        let url = target.url.resolvingSymlinksInPath()
        let shown = abbreviate(target.url.path)
        guard exists(url) else { return .missing }
        let stamp = fileStamp(of: url)
        guard let data = readSmallFile(url, limit: 2 * 1024 * 1024) else {
            return .problem("Atlas couldn’t read the Skills CLI lock at \(shown), so it was left alone.")
        }
        guard let json = try? OrderedJSON.parse(data), json.members != nil, case .object? = json["skills"] else {
            return .problem("The Skills CLI lock at \(shown) is damaged, so Atlas left it alone.")
        }
        guard let version = json.integer("version") else {
            return .problem("The Skills CLI lock at \(shown) has no version, so Atlas left it alone.")
        }
        let known = target.scope == .global ? supportedGlobalVersion : supportedProjectVersion
        guard version == known else {
            let advice = version < known ? " The CLI upgrades it the next time it writes the lock." : ""
            return .problem("The Skills CLI lock at \(shown) is version \(version), and Atlas writes only version \(known), so it was left alone." + advice)
        }
        guard case .object? = json["skills"]?[target.name] else { return .noEntry }
        return .entry(json, stamp: stamp)
    }

    /// The fields Atlas changes, as they are now. Nil when the copy has no usable entry.
    static func snapshot(_ target: SkillsCLILockTarget) -> SkillsCLILockSnapshot? {
        guard case .entry(let json, _) = load(target), let entry = json["skills"]?[target.name] else { return nil }
        return SkillsCLILockSnapshot(
            scope: target.scope.rawValue, name: target.name,
            skillFolderHash: target.scope == .global ? entry.string("skillFolderHash") : nil,
            computedHash: target.scope == .project ? entry.string("computedHash") : nil,
            commit: entry.string("commit"),
            updatedAt: target.scope == .global ? entry.string("updatedAt") : nil,
            wellKnownDigest: entry.string("wellKnownDigest")
        )
    }

    /// The members to set for a snapshot, in the order the CLI would write them.
    static func changes(restoring snapshot: SkillsCLILockSnapshot, scope: SkillsCLILockEntry.Scope) -> [(String, String?)] {
        // Only a website entry has a digest, and only then is it Atlas's to put back.
        let digest = snapshot.wellKnownDigest.map { [("wellKnownDigest", Optional($0))] } ?? []
        return switch scope {
        case .global:
            [("skillFolderHash", snapshot.skillFolderHash), ("commit", snapshot.commit), ("updatedAt", snapshot.updatedAt)] + digest
        case .project:
            [("computedHash", snapshot.computedHash), ("commit", snapshot.commit)] + digest
        }
    }

    /// The text of a `Date` as `JSON.stringify` writes it, for example `2026-11-25T10:00:00.123Z`.
    static func timestamp(_ date: Date) -> String {
        date.formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true))
    }

    /// Sets `changes` on the entry (a nil value removes the member) and writes the file.
    /// `check` can veto the edit by returning a reason, before anything is written.
    static func edit(
        _ target: SkillsCLILockTarget, changes: [(String, String?)], check: (OrderedJSON) -> String? = { _ in nil }
    ) -> SkillsCLILockSync {
        let url = target.url.resolvingSymlinksInPath()
        let shown = abbreviate(target.url.path)
        // The CLI names the guard after the path it was given, not after where a link leads.
        let guardFile = URL(fileURLWithPath: target.url.path + ".lock")
        guard acquire(guardFile) else {
            return .skipped("Another program is using the Skills CLI lock at \(shown).")
        }
        defer { unlink(guardFile.path) }

        for _ in 0..<2 {
            switch load(target) {
            case .missing, .noEntry:
                return .notTracked
            case .problem(let message):
                return .skipped(message)
            case .entry(var json, let stamp):
                guard let entry = json["skills"]?[target.name] else { return .notTracked }
                if let reason = check(entry) { return .skipped(reason) }
                for (key, value) in changes {
                    json.setMember(key, to: value.map(OrderedJSON.stringToken), at: ["skills", target.name])
                }
                let text = json.sortedForLock().serialized() + "\n"
                do {
                    try write(Data(text.utf8), to: url, unlessChangedFrom: stamp)
                    return .updated(lock: shown)
                } catch WriteError.changed {
                    continue
                } catch {
                    return .skipped("Atlas couldn’t write the Skills CLI lock at \(shown) (\(error.localizedDescription)).")
                }
            }
        }
        return .skipped("The Skills CLI lock at \(shown) kept changing while Atlas worked on it.")
    }

    private enum WriteError: Error { case changed }

    /// Temporary file in the lock's folder, the original's permissions, then a rename over it.
    private static func write(_ data: Data, to url: URL, unlessChangedFrom stamp: Stamp) throws {
        let manager = FileManager.default
        let temporary = url.deletingLastPathComponent()
            .appending(path: ".\(url.lastPathComponent).\(getpid()).\(UUID().uuidString.prefix(12).lowercased()).tmp")
        defer { try? manager.removeItem(at: temporary) }
        let mode = (try? manager.attributesOfItem(atPath: url.path))?[.posixPermissions] as? NSNumber
        guard manager.createFile(atPath: temporary.path, contents: nil, attributes: [.posixPermissions: mode ?? 0o644]) else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        let handle = try FileHandle(forWritingTo: temporary)
        do {
            try handle.write(contentsOf: data)
            try handle.synchronize()
            try handle.close()
        } catch {
            try? handle.close()
            throw error
        }
        guard fileStamp(of: url) == stamp else { throw WriteError.changed }
        guard rename(temporary.path, url.path) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    }

    /// Takes the CLI's guard file (`open` with `wx`). A guard older than 5 seconds was left by a
    /// crashed process and is removed, as the CLI does. Gives up after about 2 seconds.
    private static func acquire(_ guardFile: URL) -> Bool {
        let deadline = Date().addingTimeInterval(2)
        while true {
            let descriptor = open(guardFile.path, O_CREAT | O_EXCL | O_WRONLY, 0o644)
            if descriptor >= 0 { close(descriptor); return true }
            guard errno == EEXIST else { return false }
            if let modified = fileStamp(of: guardFile).modified, Date().timeIntervalSince(modified) > 5 {
                unlink(guardFile.path)
                continue
            }
            guard Date() < deadline else { return false }
            usleep(20_000)
        }
    }
}
