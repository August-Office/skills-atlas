import Compression
import Foundation
import zlib

/// One entry of an archive whose paths Atlas has already checked.
protocol ArchiveEntry {
    var path: String { get }
    var isDirectory: Bool { get }
    var isExecutable: Bool { get }
}

/// A ZIP or tar archive, read fully and checked before anything reaches disk.
protocol PackageArchive {
    associatedtype Entry: ArchiveEntry
    var entries: [Entry] { get }
    func contents(of entry: Entry) throws -> Data
}

/// How much an archive may hold. Every limit is checked before anything is written, and
/// decompression stops the moment output passes what was declared or allowed.
struct ArchiveLimits: Sendable {
    var archiveBytes: Int
    var entries: Int
    var expandedBytes: Int64

    /// One skill package: a ZIP source or a website's archive.
    static let package = ArchiveLimits(archiveBytes: 64 * 1024 * 1024, entries: PackageLimits.maxEntries,
                                       expandedBytes: PackageLimits.maxBytes)

    func checkArchiveSize(_ count: Int) throws {
        guard count <= archiveBytes else {
            throw AtlasError("This archive is larger than \(ByteCountFormatter.string(fromByteCount: Int64(archiveBytes), countStyle: .file)).")
        }
    }
}

extension PackageArchive {
    /// Writes the folder `path` (`""` for the root) into `folder`, which must not exist yet.
    func extract(path: String, into folder: URL) throws {
        let prefix = path.isEmpty ? "" : path + "/"
        let selected = entries.filter { $0.path.hasPrefix(prefix) && $0.path.count > prefix.count }
        guard selected.contains(where: { $0.path == prefix + "SKILL.md" && !$0.isDirectory }) else {
            throw AtlasError("The archive has no SKILL.md in “\(path.isEmpty ? "/" : path)”.")
        }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        for entry in selected {
            let relative = String(entry.path.dropFirst(prefix.count))
            if entry.isDirectory {
                try FileManager.default.createDirectory(at: folder.appending(path: relative), withIntermediateDirectories: true)
            } else {
                try writeContained(contents(of: entry), path: relative, under: folder, executable: entry.isExecutable)
            }
        }
    }
}

/// Opens an archive by its first bytes rather than its name or `Content-Type`, which can't be trusted.
func openArchive(_ data: Data) throws -> any PackageArchive {
    if data.starts(with: [0x50, 0x4B, 0x03, 0x04]) || data.starts(with: [0x50, 0x4B, 0x05, 0x06]) {
        return try ZipArchive(data)
    }
    if data.starts(with: [0x1F, 0x8B]) { return try TarArchive(gzip: data) }
    throw AtlasError("Atlas opens .zip and .tar.gz archives only.")
}

/// Inflates raw DEFLATE (what both a ZIP entry and a gzip member hold) and throws `overflow` the
/// moment the output would pass `limit`, so a bomb never fills memory.
func inflate(_ compressed: Data, limit: Int, reserve: Int = 0, overflow: AtlasError) throws -> [UInt8] {
    var output: [UInt8] = []
    output.reserveCapacity(min(reserve, limit))
    let filter = try OutputFilter(.decompress, using: .zlib) { chunk in
        guard let chunk else { return }
        guard output.count + chunk.count <= limit else { throw overflow }
        output.append(contentsOf: chunk)
    }
    try filter.write(compressed)
    try filter.finalize()
    return output
}

enum CRC32 {
    /// zlib's CRC-32, which is vectorised; a byte-by-byte table loop is far slower on 100 MB inputs.
    static func checksum(_ bytes: some ContiguousBytes) -> UInt32 {
        bytes.withUnsafeBytes { buffer in
            UInt32(crc32(0, buffer.bindMemory(to: Bytef.self).baseAddress, uInt(buffer.count)))
        }
    }
}

/// Path rules shared by the ZIP and tar readers, so both refuse exactly the same things.
enum ArchivePath {
    enum Parsed: Equatable {
        case entry(path: String, isDirectory: Bool)
        /// Finder metadata: `__MACOSX/`, `.DS_Store` and AppleDouble `._` files.
        case skipped
    }

    /// Rejects absolute paths, `..`, `.`, empty components, backslashes, NUL, drive letters and
    /// names over 1,024 bytes. A trailing `/` marks a folder.
    static func parse(_ raw: String) throws -> Parsed {
        guard !raw.contains("\\"), !raw.contains("\0"), !raw.hasPrefix("/"), raw.utf8.count <= 1024 else {
            throw unsafe(raw)
        }
        let isDirectory = raw.hasSuffix("/")
        let trimmed = isDirectory ? String(raw.dropLast()) : raw
        let parts = trimmed.split(separator: "/", omittingEmptySubsequences: false)
        guard !trimmed.isEmpty, parts.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }),
              parts.first?.contains(":") != true
        else { throw unsafe(raw) }
        if parts.first == "__MACOSX" || parts.last == ".DS_Store" || parts.last?.hasPrefix("._") == true { return .skipped }
        return .entry(path: trimmed, isDirectory: isDirectory)
    }

    /// Refuses duplicate paths, names that differ only in case or normalisation, and a path that is
    /// both a file and the parent of other entries.
    static func checkTree(_ entries: [some ArchiveEntry]) throws {
        // Normalising and lowercasing never touch "/", so a key's prefixes are its parents' keys.
        let keyed = entries.map { (entry: $0, key: key($0.path)) }
        var seen = Set<String>()
        for item in keyed where !seen.insert(item.key).inserted {
            throw AtlasError("The archive contains “\(item.entry.path)” more than once, or two names that differ only in case.")
        }
        let files = Set(keyed.filter { !$0.entry.isDirectory }.map(\.key))
        for item in keyed {
            var slash = item.key.firstIndex(of: "/")
            while let index = slash {
                if files.contains(String(item.key[..<index])) {
                    let parent = item.entry.path.split(separator: "/").prefix(item.key[..<index].split(separator: "/").count).joined(separator: "/")
                    throw AtlasError("“\(parent)” is both a file and a folder in this archive.")
                }
                slash = item.key[item.key.index(after: index)...].firstIndex(of: "/")
            }
        }
    }

    static func key(_ path: String) -> String { path.precomposedStringWithCanonicalMapping.lowercased() }

    private static func unsafe(_ raw: String) -> AtlasError { AtlasError("The archive contains an unsafe path: \(raw)") }
}
