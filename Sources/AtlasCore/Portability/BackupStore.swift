import Foundation

/// Keeps a copy of a skill folder before Atlas replaces it. Backups live in
/// `<state>/backups/<timestamp> <name> <id>/` with the folder and a `backup.json` describing it.
///
/// Deliberately narrow: richer version history can build on the same folder layout later.
public struct BackupStore: Sendable {
    public let root: URL

    public init(stateDirectory: URL) {
        root = stateDirectory.appending(path: "backups", directoryHint: .isDirectory)
    }

    struct Record: Codable {
        var version = 1
        let originalPath: String
        let reason: String
        let createdAt: Date
        let fingerprint: String?
    }

    /// Copies `folder` (not following a link at `folder` itself) into the backup folder and returns
    /// the backed-up copy's URL. Throws without side effects if the copy fails.
    @discardableResult
    public func backup(folder: URL, reason: String) throws -> URL {
        let manager = FileManager.default
        let source = folder.standardizedFileURL
        guard !isSymbolicLink(source),
              (try? source.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
        else { throw AtlasError("Atlas can only back up a skill folder, not a link.") }
        let name = safeFileName(source.lastPathComponent, fallback: "skill")
        let container = root.appending(
            path: "\(timestampForFileName()) \(name) \(UUID().uuidString.prefix(8))", directoryHint: .isDirectory)
        let staging = root.appending(path: ".staging-\(UUID().uuidString)", directoryHint: .isDirectory)
        try manager.createDirectory(at: staging, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: staging) }
        let copy = staging.appending(path: source.lastPathComponent, directoryHint: .isDirectory)
        try manager.copyItem(at: source, to: copy)
        let record = Record(originalPath: source.path, reason: reason, createdAt: Date(),
                            fingerprint: try? PackageScanner.inventory(of: copy).fingerprint)
        try PortableJSON.write(record, to: staging.appending(path: "backup.json"))
        try publishExclusively(staging, to: container)
        return container.appending(path: source.lastPathComponent, directoryHint: .isDirectory)
    }
}

extension Library {
    public var backupStore: BackupStore { BackupStore(stateDirectory: stateDirectory) }
}
