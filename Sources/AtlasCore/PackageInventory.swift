import CryptoKit
import Foundation

/// One entry in a skill package. Preview, hashing and installation all read the same inventory,
/// so a person always sees exactly what Atlas would copy.
public struct PackageEntry: Identifiable, Hashable, Sendable {
    public enum Kind: String, Sendable {
        case file, directory, symlink, special
    }

    public var id: String { path }
    public let path: String
    public let kind: Kind
    public let size: Int64
    public let isExecutable: Bool
    /// Where a symbolic link points, as written in the link.
    public let linkTarget: String?

    public var isHidden: Bool { path.split(separator: "/").contains { $0.hasPrefix(".") } }
    public var name: String { String(path.split(separator: "/").last ?? "") }
}

public struct PackageInventory: Sendable {
    /// Entries Atlas includes in the fingerprint and copies on install, sorted by path.
    public let entries: [PackageEntry]
    /// Entries Atlas never copies: version-control folders and Finder metadata.
    public let excluded: [PackageEntry]
    /// `sha256:` digest of every included entry, or nil when the package is over the hashing limits.
    public let fingerprint: String?
    public let totalBytes: Int64
    public let limitMessage: String?

    public var files: [PackageEntry] { entries.filter { $0.kind != .directory } }

    /// Problems that block installation. Atlas copies regular files and folders only.
    public var blockingEntries: [PackageEntry] { entries.filter { $0.kind == .symlink || $0.kind == .special } }
    public var hiddenFiles: [PackageEntry] { files.filter(\.isHidden) }
    public var executableFiles: [PackageEntry] { files.filter(\.isExecutable) }
}

public enum PackageLimits {
    public static let maxEntries = 10_000
    public static let maxBytes: Int64 = 128 * 1024 * 1024
}

enum PackageScanner {
    /// Names Atlas leaves out of every package. `.git` holds repository history, not skill content,
    /// and Finder recreates `.DS_Store` whenever a folder is opened.
    static let excludedNames: Set<String> = [".git", ".DS_Store", "__MACOSX"]

    /// Walks `folder` without following links inside it. The folder itself may be a link.
    static func inventory(of folder: URL, hashing: Bool = true, cache: FingerprintCache? = nil) throws -> PackageInventory {
        let root = folder.resolvingSymlinksInPath().standardizedFileURL
        let manager = FileManager.default
        guard (try? root.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else {
            throw AtlasError("Atlas can’t open \(abbreviate(folder.path)). The folder is missing or isn’t a folder.")
        }

        var entries: [PackageEntry] = []
        var excluded: [PackageEntry] = []
        var totalBytes: Int64 = 0
        var limitMessage: String?
        var stack: [String] = [""]
        var signature: [String] = []

        walk: while let relative = stack.popLast() {
            let directory = relative.isEmpty ? root : root.appending(path: relative, directoryHint: .isDirectory)
            let names: [String]
            do {
                names = try manager.contentsOfDirectory(atPath: directory.path)
            } catch {
                throw AtlasError("Atlas can’t read \(abbreviate(directory.path)). Check its permissions in Finder.")
            }
            for name in names.sorted() {
                let path = relative.isEmpty ? name : relative + "/" + name
                let url = root.appending(path: path, directoryHint: .notDirectory)
                guard let attributes = try? manager.attributesOfItem(atPath: url.path) else { continue }
                let type = attributes[.type] as? FileAttributeType
                let size = (attributes[.size] as? NSNumber)?.int64Value ?? 0
                let mode = (attributes[.posixPermissions] as? NSNumber)?.intValue ?? 0
                let kind: PackageEntry.Kind = switch type {
                case .typeDirectory: .directory
                case .typeRegular: .file
                case .typeSymbolicLink: .symlink
                default: .special
                }
                let entry = PackageEntry(
                    path: path, kind: kind, size: kind == .file ? size : 0,
                    isExecutable: kind == .file && mode & 0o111 != 0,
                    linkTarget: kind == .symlink ? try? manager.destinationOfSymbolicLink(atPath: url.path) : nil
                )
                if excludedNames.contains(name) {
                    excluded.append(entry)
                    continue
                }
                entries.append(entry)
                let modified = (attributes[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
                let inode = (attributes[.systemFileNumber] as? NSNumber)?.uint64Value ?? 0
                signature.append("\(path)|\(kind.rawValue)|\(size)|\(mode)|\(modified)|\(inode)|\(entry.linkTarget ?? "")")
                totalBytes += entry.size
                if entries.count > PackageLimits.maxEntries {
                    limitMessage = "This package has more than \(PackageLimits.maxEntries.formatted()) files and folders."
                    break walk
                }
                if totalBytes > PackageLimits.maxBytes {
                    limitMessage = "This package is larger than \(ByteCountFormatter.string(fromByteCount: PackageLimits.maxBytes, countStyle: .file))."
                    break walk
                }
                if kind == .directory { stack.append(path) }
            }
        }
        entries.sort { $0.path < $1.path }
        excluded.sort { $0.path < $1.path }

        var fingerprint: String?
        if hashing, limitMessage == nil {
            if let cache {
                signature.sort()
                fingerprint = try cache.fingerprint(root: root, signature: signature) {
                    try Self.fingerprint(root: root, entries: entries)
                }
            } else {
                fingerprint = try Self.fingerprint(root: root, entries: entries)
            }
        }
        return PackageInventory(
            entries: entries, excluded: excluded, fingerprint: fingerprint,
            totalBytes: totalBytes, limitMessage: limitMessage
        )
    }

    /// Canonical digest of a package: each entry's kind, path, execute bit, and content hash (or link
    /// target), in path order. Timestamps, owners, and excluded entries don't affect it.
    static func fingerprint(root: URL, entries: [PackageEntry]) throws -> String {
        var hasher = SHA256()
        hasher.update(data: Data("atlas-package-v1\n".utf8))
        for entry in entries {
            let path = entry.path.precomposedStringWithCanonicalMapping
            var line: String
            switch entry.kind {
            case .directory:
                line = "d\0\(path)\0"
            case .file:
                let digest = try contentDigest(root.appending(path: entry.path, directoryHint: .notDirectory))
                line = "f\0\(path)\0\(entry.isExecutable ? "x" : "-")\0\(digest)\0"
            case .symlink:
                line = "l\0\(path)\0\(entry.linkTarget ?? "")\0"
            case .special:
                line = "s\0\(path)\0"
            }
            line += "\n"
            hasher.update(data: Data(line.utf8))
        }
        return "sha256:" + hasher.finalize().hex
    }

    static func contentDigest(_ url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty {
            hasher.update(data: chunk)
        }
        return hasher.finalize().hex
    }

    /// Removes excluded entries from a staged copy so the install matches the reviewed inventory.
    static func removeExcludedEntries(in folder: URL) throws {
        let manager = FileManager.default
        guard let enumerator = manager.enumerator(atPath: folder.path) else { return }
        var doomed: [URL] = []
        for case let path as String in enumerator {
            if let name = path.split(separator: "/").last, excludedNames.contains(String(name)) {
                doomed.append(folder.appending(path: path))
                enumerator.skipDescendants()
            }
        }
        for url in doomed { try manager.removeItem(at: url) }
    }
}

/// Reuses content hashes while a package's files keep the same size, mode, modification time
/// and inode. Rescans then cost one `stat` per file instead of reading every byte again.
final class FingerprintCache: @unchecked Sendable {
    private var values: [String: (signature: [String], fingerprint: String)] = [:]
    private let lock = NSLock()

    func fingerprint(root: URL, signature: [String], compute: () throws -> String) throws -> String {
        if let cached = lock.withLock({ values[root.path] }), cached.signature == signature {
            return cached.fingerprint
        }
        let value = try compute()
        lock.withLock { values[root.path] = (signature, value) }
        return value
    }
}

extension Digest {
    var hex: String { map { String(format: "%02x", $0) }.joined() }
}

func abbreviate(_ path: String) -> String {
    (path as NSString).abbreviatingWithTildeInPath
}
