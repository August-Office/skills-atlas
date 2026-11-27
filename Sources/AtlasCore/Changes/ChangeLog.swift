import Foundation

/// A persistent log of changes Atlas makes, newest first, capped at `ChangeLog.maxEntries`.
public struct ChangeLog: Codable, Sendable, Equatable {
    public static let maxEntries = 100
    public var entries: [ChangeRecord] = []

    public init(entries: [ChangeRecord] = []) {
        self.entries = entries
    }

    mutating func append(_ record: ChangeRecord) {
        entries.insert(record, at: 0)
        if entries.count > Self.maxEntries { entries.removeLast(entries.count - Self.maxEntries) }
    }
}

/// One reversible change Atlas recorded.
public struct ChangeRecord: Identifiable, Codable, Sendable, Equatable {
    public let id: UUID
    public let recordedAt: Date
    public let kind: Kind
    public let skillID: String
    public let skillName: String
    public var undoneAt: Date?
    public let payload: Payload

    public enum Kind: String, Codable, Sendable {
        case healthFix, keepOneCopy, removal, install
    }

    public enum Payload: Codable, Sendable, Equatable {
        case healthFix(HealthFixRecord)
        case keepOneCopy(KeepOneCopyRecord)
        case removal(RemovalRecord)
        case install(InstallRecord)
    }

    public var isUndone: Bool { undoneAt != nil }

    public init(id: UUID = UUID(), recordedAt: Date = AtlasClock.now, kind: Kind, skillID: String, skillName: String,
                undoneAt: Date? = nil, payload: Payload) {
        self.id = id
        self.recordedAt = recordedAt
        self.kind = kind
        self.skillID = skillID
        self.skillName = skillName
        self.undoneAt = undoneAt
        self.payload = payload
    }
}

/// Enough to undo a Health fix after relaunch.
public struct HealthFixRecord: Codable, Sendable, Equatable {
    public let skillName: String
    public let folderPath: String
    public let target: HealthFix.Target
    public let fingerprint: String?
    public let backupPath: String?

    public init(applied: AppliedHealthFix) {
        skillName = applied.fix.skillName
        folderPath = applied.fix.folder.path
        target = applied.fix.target
        // The folder as the fix left it: undo refuses only if something changed it after that.
        fingerprint = applied.fix.target == .package
            ? (try? PackageScanner.inventory(of: applied.fix.folder))?.fingerprint : nil
        backupPath = applied.backup?.path
    }
}

/// A removal to Trash that can be put back while the folder is still in the Trash.
public struct RemovalRecord: Codable, Sendable, Equatable {
    public let locationID: String
    public let folderPath: String
    public let skillName: String
    public let trashedPath: String
    public let removalKind: SkillRemovalKind
    public let history: Library.Seen?
    public let fingerprint: String?
    /// The skill's name in iCloud when it was removed from every Mac too. Undo shares it again.
    public var removedFromEveryMac: String?

    public init(location: SkillLocation, trashed: URL, history: Library.Seen?) {
        locationID = location.id
        folderPath = location.folder.path
        skillName = location.manifest.name
        trashedPath = trashed.path
        removalKind = location.removalKind ?? .folder
        self.history = history
        fingerprint = location.fingerprint
    }
}

/// An install Atlas made, undone by moving the folder to Trash.
public struct InstallRecord: Codable, Sendable, Equatable {
    public let folderPath: String
    public let skillName: String
    public let fingerprint: String
    public let skillFilePath: String
    /// The install's other folders: links to `folderPath` in a one-copy install, or separate copies.
    public var otherPaths: [String]?

    public init(folder: URL, skillName: String, fingerprint: String, otherFolders: [URL] = []) {
        folderPath = folder.path
        self.skillName = skillName
        self.fingerprint = fingerprint
        skillFilePath = folder.appending(path: "SKILL.md").path
        otherPaths = otherFolders.isEmpty ? nil : otherFolders.map(\.path)
    }
}