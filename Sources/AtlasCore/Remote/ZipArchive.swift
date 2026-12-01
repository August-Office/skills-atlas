import Foundation

/// A small, strict ZIP reader for untrusted skill archives.
///
/// Why not `/usr/bin/ditto -x -k`? ditto would faithfully recreate symlinks, honour `..` in some
/// archive variants, apply AppleDouble metadata from `__MACOSX`, and only reveal how big an entry
/// really is after writing it. Reading the central directory ourselves lets Atlas reject an archive
/// before a single byte reaches disk, and inflating with the Compression framework lets it stop the
/// moment an entry produces more bytes than it declared. No child process is involved.
///
/// Rejected: encrypted entries, methods other than stored/deflate, ZIP64, absolute paths, `..`, `.`,
/// backslashes, NUL, symlinks and special files (from Unix mode bits), duplicate or case-colliding
/// paths, paths that are both a file and a folder, more than 10,000 entries, more than 128 MB
/// uncompressed, entries whose local header disagrees with the central directory, and CRC mismatches.
/// `__MACOSX/`, `.DS_Store` and AppleDouble `._` entries are skipped. Path rules live in `ArchivePath`.
struct ZipArchive: PackageArchive {
    struct Entry: ArchiveEntry, Hashable {
        let path: String
        let isDirectory: Bool
        let isExecutable: Bool
        let method: UInt16
        let crc: UInt32
        let compressedSize: Int
        let size: Int
        let localHeaderOffset: Int
    }

    let data: Data
    let entries: [Entry]
    /// Entries skipped as Finder metadata.
    let skipped: [String]

    /// Limits are checked against the central directory before anything is written, and inflation
    /// stops at each entry's declared size.
    init(_ data: Data, limits: ArchiveLimits = .package) throws {
        try limits.checkArchiveSize(data.count)
        self.data = data
        // Read through the Data (which may be memory-mapped) rather than copying it into an array.
        let base = data.startIndex
        let length = data.count
        func u16(_ at: Int) throws -> Int {
            guard at >= 0, at + 2 <= length else { throw Self.corrupt }
            return Int(data[base + at]) | Int(data[base + at + 1]) << 8
        }
        func u32(_ at: Int) throws -> Int {
            guard at >= 0, at + 4 <= length else { throw Self.corrupt }
            return try u16(at) | u16(at + 2) << 16
        }

        // End of central directory: the last 22 bytes plus an optional comment of up to 64 KB.
        var eocd: Int?
        var cursor = length - 22
        while cursor >= max(0, length - 22 - 65_535) {
            if try u32(cursor) == 0x0605_4b50 { eocd = cursor; break }
            cursor -= 1
        }
        guard let eocd else { throw AtlasError("This file isn’t a ZIP archive.") }
        let count = try u16(eocd + 10)
        let directorySize = try u32(eocd + 12)
        let directoryOffset = try u32(eocd + 16)
        guard try u16(eocd + 4) == 0, try u16(eocd + 6) == 0 else { throw AtlasError("Atlas doesn’t open multi-part archives.") }
        guard count != 0xFFFF, directorySize != 0xFFFF_FFFF, directoryOffset != 0xFFFF_FFFF else {
            throw AtlasError("Atlas doesn’t open ZIP64 archives. Skill packages are far smaller than ZIP64 needs.")
        }
        guard count <= limits.entries else {
            throw AtlasError("This archive has more than \(limits.entries.formatted()) entries.")
        }
        guard directoryOffset + directorySize <= eocd else { throw Self.corrupt }

        var entries: [Entry] = []
        var skipped: [String] = []
        var total: Int64 = 0
        var offset = directoryOffset
        for _ in 0..<count {
            guard try u32(offset) == 0x0201_4b50 else { throw Self.corrupt }
            let madeBy = try u16(offset + 4) >> 8
            let flags = try u16(offset + 8)
            let method = try u16(offset + 10)
            let crc = try u32(offset + 16)
            let compressed = try u32(offset + 20)
            let size = try u32(offset + 24)
            let nameLength = try u16(offset + 28)
            let extraLength = try u16(offset + 30)
            let commentLength = try u16(offset + 32)
            let external = try u32(offset + 38)
            let local = try u32(offset + 42)
            let nameStart = offset + 46
            guard nameStart + nameLength <= length else { throw Self.corrupt }
            guard let raw = String(data: data[base + nameStart..<base + nameStart + nameLength], encoding: .utf8) else {
                throw AtlasError("An archive entry name isn’t valid UTF-8.")
            }
            offset = nameStart + nameLength + extraLength + commentLength

            guard flags & 0x1 == 0 else { throw AtlasError("“\(raw)” is encrypted. Atlas only opens unencrypted archives.") }
            guard method == 0 || method == 8 else { throw AtlasError("“\(raw)” uses a compression method Atlas doesn’t support.") }
            guard case .entry(let trimmed, let isDirectory) = try ArchivePath.parse(raw) else {
                skipped.append(raw)
                continue
            }
            // Unix mode bits live in the high 16 bits when the archive was made on Unix or macOS.
            let mode = [3, 19].contains(madeBy) ? external >> 16 : 0
            let type = mode & 0o170000
            if type == 0o120000 { throw AtlasError("“\(trimmed)” is a link. Atlas installs regular files and folders only.") }
            guard type == 0 || type == 0o100000 || type == 0o040000 else {
                throw AtlasError("“\(trimmed)” is a special file. Atlas installs regular files and folders only.")
            }
            if method == 0, compressed != size { throw Self.corrupt }
            total += Int64(size)
            guard total <= limits.expandedBytes else {
                throw AtlasError("This archive expands to more than \(ByteCountFormatter.string(fromByteCount: limits.expandedBytes, countStyle: .file)).")
            }
            entries.append(Entry(path: trimmed, isDirectory: isDirectory || type == 0o040000,
                                 isExecutable: !isDirectory && mode & 0o100 != 0, method: UInt16(method),
                                 crc: UInt32(crc), compressedSize: compressed, size: size, localHeaderOffset: local))
        }
        try ArchivePath.checkTree(entries)
        self.entries = entries.sorted { $0.path < $1.path }
        self.skipped = skipped
    }

    static let corrupt = AtlasError("This ZIP archive is damaged or uses a format Atlas doesn’t support.")

    /// Contents of one file entry, inflated with a hard cap at its declared size and CRC-checked.
    func contents(of entry: Entry) throws -> Data {
        let bytes = data
        let header = entry.localHeaderOffset
        func u16(_ at: Int) throws -> Int {
            guard at >= 0, at + 2 <= bytes.count else { throw Self.corrupt }
            return Int(bytes[bytes.startIndex + at]) | Int(bytes[bytes.startIndex + at + 1]) << 8
        }
        guard try u16(header) | u16(header + 2) << 16 == 0x0403_4b50 else { throw Self.corrupt }
        let nameLength = try u16(header + 26)
        let extraLength = try u16(header + 28)
        let nameStart = header + 30
        guard nameStart + nameLength <= bytes.count,
              let localName = String(data: bytes[bytes.startIndex + nameStart..<bytes.startIndex + nameStart + nameLength], encoding: .utf8),
              localName == entry.path || localName == entry.path + "/"
        else { throw AtlasError("“\(entry.path)” has inconsistent headers in this archive.") }
        let start = nameStart + nameLength + extraLength
        guard start + entry.compressedSize <= bytes.count else { throw Self.corrupt }
        let compressed = bytes[bytes.startIndex + start..<bytes.startIndex + start + entry.compressedSize]

        let output: Data
        if entry.method == 0 {
            output = Data(compressed)
        } else {
            let bomb = AtlasError("“\(entry.path)” expands to more than it declares, so Atlas stopped reading the archive.")
            output = Data(try inflate(compressed, limit: entry.size, reserve: entry.size, overflow: bomb))
        }
        guard output.count == entry.size, CRC32.checksum(output) == entry.crc else {
            throw AtlasError("“\(entry.path)” failed its integrity check. The archive is damaged.")
        }
        return output
    }
}

/// Skills in a ZIP archive on disk.
public struct ZipSource: SkillSource {
    public let file: URL

    public init(file: URL) { self.file = file }

    public var displayName: String { file.lastPathComponent }

    func archive() throws -> ZipArchive {
        let values = try file.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard values.isRegularFile == true else { throw AtlasError("Choose a ZIP file.") }
        try ArchiveLimits.package.checkArchiveSize(values.fileSize ?? 0)
        return try ZipArchive(Data(contentsOf: file))
    }

    public func list() async throws -> RemoteListing {
        let archive = try archive()
        let hash = sha256Digest(archive.data)
        var skills: [RemoteSkill] = []
        for entry in archive.entries where !entry.isDirectory && (entry.path == "SKILL.md" || entry.path.hasSuffix("/SKILL.md")) {
            let folder = entry.path == "SKILL.md" ? "" : String(entry.path.dropLast("/SKILL.md".count))
            var skill = remoteSkill(folder: folder, hash: hash)
            if entry.size <= PackageFileReader.manifestLimit, let data = try? archive.contents(of: entry),
               let manifest = try? SkillManifest.read(data, fallback: skill.name) {
                skill.apply(manifest)
            }
            skills.append(skill)
        }
        let warnings = archive.skipped.isEmpty ? [] : ["Skipped \(archive.skipped.count) Finder metadata entries (__MACOSX, .DS_Store and ._ files)."]
        return RemoteListing(skills: skills, warnings: warnings, revision: hash)
    }

    func remoteSkill(folder: String, hash: String) -> RemoteSkill {
        let name = folder.split(separator: "/").last.map(String.init) ?? file.deletingPathExtension().lastPathComponent
        return RemoteSkill(id: "\(file.path)#\(folder)", name: name, origin: .zip(file: file, path: folder),
                           provenance: ProvenanceRecord(kind: .zip, repository: file.path, path: folder, contentHash: hash))
    }

    public func stage(_ skill: RemoteSkill) async throws -> StagedPackage {
        guard case .zip(_, let path) = skill.origin else { throw AtlasError("This skill doesn’t come from a ZIP archive.") }
        return try await stage(path: path, remote: skill)
    }

    public func stage(path: String, remote: RemoteSkill? = nil) async throws -> StagedPackage {
        guard let path = GitHubReference.normalizedPath(path) else { throw AtlasError("“\(path)” isn’t a valid folder path.") }
        let archive = try archive()
        let hash = sha256Digest(archive.data)
        let provenance = ProvenanceRecord(kind: .zip, repository: file.path, path: path, contentHash: hash)
        return try await StagedPackage.make(provenance: provenance, origin: file.path,
                                            remote: remote ?? remoteSkill(folder: path, hash: hash)) { folder in
            try archive.extract(path: path, into: folder)
        }
    }
}
