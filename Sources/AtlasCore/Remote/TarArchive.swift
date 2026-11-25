import Foundation

/// A small, strict reader for gzip-compressed tar archives (`.tar.gz`), the archive format the Agent
/// Skills discovery spec prefers.
///
/// Like `ZipArchive`, it reads the whole archive into memory and checks every entry before anything
/// is written. `/usr/bin/tar` would recreate links and only reveal sizes as it writes. Decompression
/// stops at the package size limit, so a gzip bomb never fills memory.
///
/// Understood: ustar and GNU headers, pax `path` and `size` records, and GNU long names. Rejected:
/// hard and symbolic links, devices, FIFOs and other special entries, numeric fields in base-256,
/// bad header checksums, a gzip CRC or length mismatch, and every path `ArchivePath` refuses.
/// A leading `./` is dropped, since `tar -C dir .` writes one on every entry.
struct TarArchive: PackageArchive {
    struct Entry: ArchiveEntry, Hashable {
        let path: String
        let isDirectory: Bool
        let isExecutable: Bool
        let range: Range<Int>
    }

    let entries: [Entry]
    /// The whole decompressed tar. Entries are ranges into it.
    private let bytes: [UInt8]

    init(gzip data: Data, limits: ArchiveLimits = .package) throws {
        try limits.checkArchiveSize(data.count)
        // Each entry adds a 512-byte header and up to 511 bytes of padding to the file data.
        let cap = Int(limits.expandedBytes) + (limits.entries + 4) * 1024
        try self.init(bytes: Self.gunzip(data, limit: cap), limits: limits)
    }

    init(tar data: Data, limits: ArchiveLimits = .package) throws {
        try self.init(bytes: [UInt8](data), limits: limits)
    }

    private init(bytes: [UInt8], limits: ArchiveLimits) throws {
        var entries: [Entry] = []
        var total: Int64 = 0
        var offset = 0
        // Set by a pax or GNU long-name record; applies to the next real entry only.
        var pendingPath: String?
        var pendingSize: Int?

        while offset + 512 <= bytes.count {
            let header = Array(bytes[offset..<offset + 512])
            if header.allSatisfy({ $0 == 0 }) { break }
            guard Self.checksumMatches(header) else { throw Self.corrupt }
            let type = header[156]
            // A pax size describes the next real entry, never another metadata record.
            let isMetadata = [UInt8(ascii: "x"), UInt8(ascii: "g"), UInt8(ascii: "L")].contains(type)
            let size = try (isMetadata ? nil : pendingSize) ?? Self.number(header[124..<136])
            let start = offset + 512
            // Compared without adding, so a huge pax size can't overflow.
            guard size >= 0, size <= bytes.count - start else { throw Self.corrupt }
            let body = start..<start + size
            offset = start + (size + 511) / 512 * 512

            switch type {
            case UInt8(ascii: "x"):
                (pendingPath, pendingSize) = try Self.pax(bytes[body], path: pendingPath, size: pendingSize)
                continue
            case UInt8(ascii: "g"):
                continue
            case UInt8(ascii: "L"):
                pendingPath = try Self.string(bytes[body])
                pendingSize = nil
                continue
            default:
                break
            }

            var name = try pendingPath ?? Self.name(header)
            pendingPath = nil
            pendingSize = nil
            while name.hasPrefix("./") { name.removeFirst(2) }
            if name.isEmpty || name == "." { continue }

            let isDirectory: Bool
            switch type {
            case 0, UInt8(ascii: "0"), UInt8(ascii: "7"): isDirectory = name.hasSuffix("/")
            case UInt8(ascii: "5"): isDirectory = true
            case UInt8(ascii: "1"), UInt8(ascii: "2"), UInt8(ascii: "K"):
                throw AtlasError("“\(name)” is a link. Atlas installs regular files and folders only.")
            default:
                throw AtlasError("“\(name)” is a special file. Atlas installs regular files and folders only.")
            }
            guard case .entry(let path, _) = try ArchivePath.parse(name) else { continue }
            guard entries.count < limits.entries else {
                throw AtlasError("This archive has more than \(limits.entries.formatted()) entries.")
            }
            total += Int64(isDirectory ? 0 : size)
            guard total <= limits.expandedBytes else {
                throw AtlasError("This archive expands to more than \(ByteCountFormatter.string(fromByteCount: limits.expandedBytes, countStyle: .file)).")
            }
            let mode = try Self.number(header[100..<108])
            entries.append(Entry(path: path, isDirectory: isDirectory, isExecutable: !isDirectory && mode & 0o100 != 0,
                                 range: isDirectory ? start..<start : body))
        }
        try ArchivePath.checkTree(entries)
        self.entries = entries.sorted { $0.path < $1.path }
        self.bytes = bytes
    }

    func contents(of entry: Entry) throws -> Data { Data(bytes[entry.range]) }

    static let corrupt = AtlasError("This tar archive is damaged or uses a format Atlas doesn’t support.")

    /// Decompresses a single-member gzip file, stopping at `limit` bytes and checking its CRC and length.
    /// Reads the header and trailer in place: the compressed data is never copied.
    static func gunzip(_ data: Data, limit: Int) throws -> [UInt8] {
        let base = data.startIndex
        func byte(_ at: Int) throws -> UInt8 {
            guard at >= 0, at < data.count else { throw corrupt }
            return data[base + at]
        }
        func u32(_ at: Int) throws -> UInt32 { try (0..<4).reduce(0) { try $0 | UInt32(byte(at + $1)) << (8 * $1) } }
        guard data.count >= 18, try byte(0) == 0x1F, try byte(1) == 0x8B, try byte(2) == 8, try byte(3) & 0xE0 == 0 else {
            throw AtlasError("This file isn’t a gzip archive.")
        }
        let flags = try byte(3)
        var offset = 10
        if flags & 0x04 != 0 { offset += 2 + (Int(try byte(offset)) | Int(try byte(offset + 1)) << 8) }
        for flag: UInt8 in [0x08, 0x10] where flags & flag != 0 {
            while try byte(offset) != 0 { offset += 1 }
            offset += 1
        }
        if flags & 0x02 != 0 { offset += 2 }
        let trailer = data.count - 8
        guard offset <= trailer else { throw corrupt }
        let crc = try u32(trailer), size = try u32(trailer + 4)

        let bomb = AtlasError("This archive expands to more than \(ByteCountFormatter.string(fromByteCount: Int64(limit), countStyle: .file)), so Atlas stopped reading it.")
        // The trailer's size is only a hint (it's modulo 4 GB and unverified until the end), but it
        // usually saves every reallocation.
        let output = try inflate(data[base + offset..<base + trailer], limit: limit, reserve: Int(size), overflow: bomb)
        guard CRC32.checksum(output) == crc, UInt32(truncatingIfNeeded: output.count) == size else {
            throw AtlasError("The archive failed its integrity check. It’s damaged or incomplete.")
        }
        return output
    }

    /// The header checksum: the sum of all bytes with the checksum field itself read as spaces.
    private static func checksumMatches(_ header: [UInt8]) -> Bool {
        guard let stored = try? number(header[148..<156]) else { return false }
        let sum = header.enumerated().reduce(0) { $0 + ((148..<156).contains($1.offset) ? 32 : Int($1.element)) }
        return sum == stored
    }

    /// An octal field. Base-256 fields only appear for values far beyond the package limits.
    private static func number(_ field: ArraySlice<UInt8>) throws -> Int {
        guard field.first.map({ $0 & 0x80 == 0 }) ?? true else { throw corrupt }
        let digits = field.prefix { $0 != 0 }.filter { $0 != 32 }
        guard !digits.isEmpty else { return 0 }
        guard digits.count <= 12, let value = Int(String(decoding: digits, as: UTF8.self), radix: 8) else { throw corrupt }
        return value
    }

    /// `prefix/name` from a ustar header, or `name` alone from an older one.
    private static func name(_ header: [UInt8]) throws -> String {
        let name = try string(header[0..<100])
        guard header[257..<262].elementsEqual("ustar".utf8) else { return name }
        let prefix = try string(header[345..<500])
        return prefix.isEmpty ? name : prefix + "/" + name
    }

    private static func string(_ bytes: ArraySlice<UInt8>) throws -> String {
        guard let text = String(bytes: bytes.prefix { $0 != 0 }, encoding: .utf8) else {
            throw AtlasError("An archive entry name isn’t valid UTF-8.")
        }
        return text
    }

    /// Reads `path` and `size` from pax records (`"<length> <key>=<value>\n"`). Other keys, such as
    /// extended attributes, are ignored.
    private static func pax(_ body: ArraySlice<UInt8>, path: String?, size: Int?) throws -> (String?, Int?) {
        var path = path, size = size
        var cursor = body.startIndex
        while cursor < body.endIndex {
            guard let space = body[cursor...].firstIndex(of: 32),
                  let length = Int(String(decoding: body[cursor..<space], as: UTF8.self)),
                  length > space - cursor + 1, length <= body.endIndex - cursor, body[cursor + length - 1] == 10
            else { throw corrupt }
            let record = body[(space + 1)..<(cursor + length - 1)]
            if let equals = record.firstIndex(of: UInt8(ascii: "=")) {
                let key = String(decoding: record[..<equals], as: UTF8.self)
                let value = record[(equals + 1)...]
                switch key {
                case "path":
                    guard let text = String(bytes: value, encoding: .utf8) else { throw AtlasError("An archive entry name isn’t valid UTF-8.") }
                    path = text
                case "size":
                    guard let number = Int(String(decoding: value, as: UTF8.self)), number >= 0 else { throw corrupt }
                    size = number
                default:
                    break
                }
            }
            cursor += length
        }
        return (path, size)
    }
}
