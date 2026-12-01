import CryptoKit
import Darwin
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

    public var isHidden: Bool { Self.isHidden(path: path) }

    /// Whether any component of a package-relative path starts with a dot.
    public static func isHidden(path: String) -> Bool { path.split(separator: "/").contains { $0.hasPrefix(".") } }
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
    public var executableFiles: [PackageEntry] { files.filter(\.isExecutable) }
}

public enum PackageLimits {
    public static let maxEntries = 10_000
    public static let maxBytes: Int64 = 128 * 1024 * 1024
    /// Sources that download a skill file by file (GitHub, git, older websites) stop at these,
    /// well below the package limits, so one skill can't trigger thousands of requests.
    public static let maxDownloadFiles = 1_000
    public static let maxDownloadBytes: Int64 = 32 * 1024 * 1024
}

enum PackageScanner {
    /// Names Atlas leaves out of every package. `.git` holds repository history, not skill content,
    /// and Finder recreates `.DS_Store` whenever a folder is opened.
    static let excludedNames: Set<String> = [".git", ".DS_Store", "__MACOSX"]

    /// Walks `folder` without following links inside it. The folder itself may be a link.
    static func inventory(of folder: URL, hashing: Bool = true, cache: FingerprintCache? = nil) throws -> PackageInventory {
        let root = folder.resolvingSymlinksInPath().standardizedFileURL
        let manager = FileManager.default
        guard isFolder(root) else {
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
                names = try directoryNames(atPath: directory.path)
            } catch {
                throw AtlasError("Atlas can’t read \(abbreviate(directory.path)). Check its permissions in Finder.")
            }
            for name in names.sorted() {
                let path = relative.isEmpty ? name : relative + "/" + name
                let url = root.appending(path: path, directoryHint: .notDirectory)
                var info = stat()
                guard lstat(url.path, &info) == 0 else { continue }
                let size = info.st_size
                let mode = info.st_mode
                let kind: PackageEntry.Kind = switch mode & S_IFMT {
                case S_IFDIR: .directory
                case S_IFREG: .file
                case S_IFLNK: .symlink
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
                if cache != nil && hashing {
                    signature.append("\(path)|\(kind.rawValue)|\(size)|\(mode)|\(info.st_mtimespec.tv_sec).\(info.st_mtimespec.tv_nsec)|\(info.st_ctimespec.tv_sec).\(info.st_ctimespec.tv_nsec)|\(info.st_ino)|\(entry.linkTarget ?? "")")
                }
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
        let fd = open(url.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG else {
            throw AtlasError("Atlas couldn’t read the file at \(abbreviate(url.path)).")
        }
        var hasher = SHA256()
        try withUnsafeTemporaryAllocation(byteCount: max(4096, Int(min(info.st_size, 65536))), alignment: 1) { buffer in
            while true {
                let count = Darwin.read(fd, buffer.baseAddress, buffer.count)
                if count == 0 { break }
                if count < 0 {
                    if errno == EINTR { continue }
                    throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
                }
                hasher.update(bufferPointer: UnsafeRawBufferPointer(rebasing: buffer[..<count]))
            }
        }
        return hasher.finalize().hex
    }

    /// Gives a staged copy plain permissions before it's published: folders 0755, files 0644, or
    /// 0755 when the file has any execute bit. A source folder can carry setuid, setgid or sticky
    /// bits, or be writable by other users, and an installed skill is something an agent follows.
    /// The fingerprint only records whether a file is executable, so it doesn't change.
    static func normalizePermissions(in folder: URL) throws {
        var stack = [folder.path]
        while let directory = stack.popLast() {
            try setMode(0o755, directory)
            for name in try FileManager.default.contentsOfDirectory(atPath: directory) {
                let path = directory + "/" + name
                var info = stat()
                guard lstat(path, &info) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
                switch info.st_mode & S_IFMT {
                case S_IFDIR: stack.append(path)
                case S_IFREG: try setMode(info.st_mode & 0o111 != 0 ? 0o755 : 0o644, path)
                default: break // Links and special files are refused before install.
                }
            }
        }
    }

    private static func setMode(_ mode: mode_t, _ path: String) throws {
        // lchmod never follows a link that replaced the entry since it was checked.
        guard lchmod(path, mode) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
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

private let hexDigits = Array("0123456789abcdef".utf8)

/// `sha256:<64 lowercase hex>`, the digest form skills.sh, ZIP receipts and discovery indexes use.
func sha256Digest(_ data: Data) -> String { "sha256:" + SHA256.hash(data: data).hex }

extension Digest {
    var hex: String {
        var bytes: [UInt8] = []
        bytes.reserveCapacity(Self.byteCount * 2)
        for byte in self {
            bytes.append(hexDigits[Int(byte >> 4)])
            bytes.append(hexDigits[Int(byte & 15)])
        }
        return String(decoding: bytes, as: UTF8.self)
    }
}

func abbreviate(_ path: String) -> String {
    (path as NSString).abbreviatingWithTildeInPath
}
