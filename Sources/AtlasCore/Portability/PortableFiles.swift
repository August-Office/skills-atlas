import Darwin
import Foundation

/// JSON conventions shared by every file Atlas writes for people to keep: pretty, sorted keys and
/// ISO 8601 dates, so files diff cleanly and read the same on any Mac.
enum PortableJSON {
    static func encoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }

    static func decoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }

    /// Writes through a temporary file and an atomic rename, so readers see the old or new file only.
    static func write<T: Encodable>(_ value: T, to url: URL) throws {
        var data = try encoder().encode(value)
        data.append(0x0A)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
    }

    /// Reads a small regular file (not a link) and decodes it. Returns nil when the file is absent.
    static func read<T: Decodable>(_ type: T.Type, from url: URL, limit: Int = 4 * 1024 * 1024) throws -> T? {
        guard exists(url) else { return nil }
        guard let data = readSmallFile(url, limit: limit) else {
            throw AtlasError("\(abbreviate(url.path)) isn’t a regular file under \(ByteCountFormatter.string(fromByteCount: Int64(limit), countStyle: .file)).")
        }
        do {
            return try decoder().decode(T.self, from: data)
        } catch {
            throw AtlasError("Atlas can’t read \(abbreviate(url.path)). The file is damaged or from a newer version of Atlas.")
        }
    }
}

/// Moves `staging` to `target` atomically, refusing to replace anything already there.
func publishExclusively(_ staging: URL, to target: URL) throws {
    guard renamex_np(staging.path, target.path, UInt32(RENAME_EXCL)) == 0 else {
        if errno == EEXIST { throw AtlasError("Something already exists at \(abbreviate(target.path)). Choose another folder.") }
        throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
    }
}

/// True when the item at `url` is itself a symbolic link (the final component is not followed).
func isSymbolicLink(_ url: URL) -> Bool {
    (try? FileManager.default.attributesOfItem(atPath: url.path))?[.type] as? FileAttributeType == .typeSymbolicLink
}

/// A file-name-safe version of a display name.
func safeFileName(_ name: String, fallback: String = "Untitled") -> String {
    let cleaned = name.map { "/:\\\0".contains($0) || $0.isNewline ? "-" : $0 }
    let trimmed = String(cleaned).trimmingCharacters(in: .whitespaces.union(CharacterSet(charactersIn: ".")))
    return trimmed.isEmpty ? fallback : String(trimmed.prefix(100))
}

extension Date {
    /// Whole seconds, so a date survives an ISO 8601 round trip unchanged.
    var wholeSeconds: Date { Date(timeIntervalSince1970: timeIntervalSince1970.rounded(.down)) }
}

func timestampForFileName(_ date: Date = Date()) -> String {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.timeZone = .current
    formatter.dateFormat = "yyyy-MM-dd HHmmss"
    return formatter.string(from: date)
}

/// Zip archives Atlas writes for people to keep: created with the system's `ditto`, and read back
/// with Atlas's own strict reader (`ZipArchive`), never `ditto -x`.
///
/// `ditto -x` recreates links, and it inflates entries without checking them against their declared
/// sizes, so a crafted archive that declares a few bytes can fill the disk. `zipinfo` listings also
/// omit Unix permissions and sizes for some entries. The strict reader checks the whole central
/// directory before writing anything and stops inflating at each entry's declared size.
enum DittoArchive {
    static let maxArchiveBytes: Int64 = 512 * 1024 * 1024
    static let maxExtractedBytes: Int64 = 1024 * 1024 * 1024
    static let maxEntries = 50_000

    /// Archives `folder` (keeping its name as the top-level entry) without resource forks, extended
    /// attributes, quarantine flags or ACLs, so the archive holds file contents only.
    static func create(from folder: URL, at archive: URL) throws {
        try run("/usr/bin/ditto", ["-c", "-k", "--keepParent", "--norsrc", "--noextattr", "--noqtn", "--noacl",
                                    folder.path, archive.path])
    }

    /// Extracts into `directory`, which must be new or empty. Rejects absolute paths, `..`
    /// components, links, special files, encrypted or ZIP64 archives, and archives whose size, entry
    /// count or declared expanded size exceeds the limits, all before writing a single file. An
    /// entry that inflates past its declared size stops the extraction, and the folder is removed.
    static func extract(_ archive: URL, into directory: URL) throws {
        let size = (try? FileManager.default.attributesOfItem(atPath: archive.path))?[.size] as? NSNumber
        guard let size, !isSymbolicLink(archive) else { throw AtlasError("Atlas can’t open \(archive.lastPathComponent).") }
        guard size.int64Value <= maxArchiveBytes else {
            throw AtlasError("\(archive.lastPathComponent) is larger than \(ByteCountFormatter.string(fromByteCount: maxArchiveBytes, countStyle: .file)).")
        }
        let zip: ZipArchive
        do {
            let limits = ZipArchive.Limits(archiveBytes: Int(maxArchiveBytes), entries: maxEntries, expandedBytes: maxExtractedBytes)
            zip = try ZipArchive(Data(contentsOf: archive, options: .alwaysMapped), limits: limits)
        } catch let error as AtlasError {
            throw AtlasError("\(archive.lastPathComponent) can’t be opened safely. \(error.localizedDescription)")
        }
        guard !zip.entries.isEmpty else { throw AtlasError("\(archive.lastPathComponent) is empty or has too many files.") }
        let manager = FileManager.default
        try manager.createDirectory(at: directory, withIntermediateDirectories: true)
        guard (try? manager.contentsOfDirectory(atPath: directory.path))?.isEmpty == true else {
            throw AtlasError("Extraction folder isn’t empty.")
        }
        do {
            for entry in zip.entries {
                if entry.isDirectory {
                    try manager.createDirectory(at: directory.appending(path: entry.path, directoryHint: .isDirectory),
                                                withIntermediateDirectories: true)
                } else {
                    try writeContained(zip.contents(of: entry), path: entry.path, under: directory, executable: entry.isExecutable)
                }
            }
        } catch {
            try? manager.removeItem(at: directory)
            throw error
        }
    }

    @discardableResult
    static func run(_ tool: String, _ arguments: [String], capture: Bool = false) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        let output = Pipe()
        let errors = Pipe()
        process.standardOutput = capture ? output : FileHandle.nullDevice
        process.standardError = errors
        try process.run()
        let data = capture ? output.fileHandleForReading.readDataToEndOfFile() : Data()
        let message = errors.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            let detail = String(decoding: message, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            throw AtlasError("\(URL(fileURLWithPath: tool).lastPathComponent) failed\(detail.isEmpty ? "" : ": " + detail)")
        }
        return String(decoding: data, as: UTF8.self)
    }
}

/// Copies a package into `staging` with excluded entries (`.git`, `.DS_Store`, `__MACOSX`) removed,
/// rejects links and special files, and checks the result against the reviewed fingerprint.
@discardableResult
func stagePackage(from source: URL, to staging: URL, expectedFingerprint: String?) throws -> PackageInventory {
    let resolved = source.resolvingSymlinksInPath().standardizedFileURL
    try FileManager.default.createDirectory(at: staging.deletingLastPathComponent(), withIntermediateDirectories: true)
    try FileManager.default.copyItem(at: resolved, to: staging)
    try PackageScanner.removeExcludedEntries(in: staging)
    let inventory = try PackageScanner.inventory(of: staging)
    if let limit = inventory.limitMessage { throw AtlasError(limit) }
    if let entry = inventory.blockingEntries.first {
        throw AtlasError("Replace \(entry.path) with a regular file or folder first. Atlas copies regular files and folders only.")
    }
    if let expectedFingerprint, inventory.fingerprint != expectedFingerprint {
        throw AtlasError("\(resolved.lastPathComponent) changed after you reviewed it. Review it again.")
    }
    return inventory
}
