import CryptoKit
import Foundation

/// A synced skill in the first iCloud format: one file per agent, `<agent>--<name>.atlasskill`, in the
/// root of the Skills Atlas folder. Atlas only reads these now, to move them to the current format.
struct CloudSkillKey: Hashable {
    let agent: Agent
    let name: String

    var filename: String { "\(agent.rawValue)--\(name).atlasskill" }

    init(agent: Agent, name: String) {
        self.agent = agent
        self.name = name
    }

    init?(filename: String) {
        guard filename.hasSuffix(".atlasskill") else { return nil }
        let stem = filename.dropLast(".atlasskill".count)
        guard let separator = stem.range(of: "--"),
              let agent = Agent(rawValue: String(stem[..<separator.lowerBound]))
        else { return nil }
        let name = String(stem[separator.upperBound...])
        guard isInstallableSkillName(name) else { return nil }
        self.init(agent: agent, name: name)
    }
}

/// A synced skill in the current format: one file per skill, `Skills/<name>.atlasskill`, whichever
/// agents use it. The subfolder keeps these apart from first-format files, whose names they could match.
enum CloudSkillFile {
    static let folderName = "Skills"
    private static let suffix = ".atlasskill"

    static func filename(for name: String) -> String { name + suffix }

    /// The skill name a file stands for, or nil when it isn't a skill file.
    static func name(of filename: String) -> String? {
        guard filename.hasSuffix(suffix) else { return nil }
        let name = String(filename.dropLast(suffix.count))
        return isInstallableSkillName(name) ? name : nil
    }

    /// Sync receipts are keyed by skill name. First-format receipts live apart, in
    /// `History.iCloudFirstFormat`, keyed by their file name.
    static func receiptKey(for name: String) -> String { name }

    static func name(ofReceiptKey key: String) -> String? { isInstallableSkillName(key) ? key : nil }
}

/// What a current-format file says about the skill besides its files. Sync reads it to place a new
/// skill the way the sending Mac had it, and to say where a change came from.
struct CloudSkillInfo: Codable, Equatable, Sendable {
    /// The skill folder, relative to the home folder, on the Mac that last changed it.
    var folder: String?
    /// Agents that used the skill there, by identifier. Unknown identifiers are ignored.
    var agents: [String]
    /// The Mac that last changed it, by its name in Sharing settings.
    var changedBy: String?
    var changedAt: Date?

    var knownAgents: [Agent] { agents.compactMap(Agent.init(rawValue:)) }
}

// A single file lets iCloud deliver the manifest and all supporting files together.
struct CloudSkill {
    private static let maxEntries = 10_000
    private static let maxContentBytes = 32 * 1024 * 1024
    static let maxEncodedBytes = 48 * 1024 * 1024

    /// Identifies the files alone, so the same files have the same digest in either format and
    /// whatever the metadata says.
    let digest: String
    /// Present in current-format files.
    let info: CloudSkillInfo?
    private let entries: [Entry]
    /// The files alone in the first format's encoding: what the digest covers, kept so writing a
    /// file doesn't encode every file a second time.
    private let content: Data

    private struct Entry: Codable {
        let path: String
        let contents: Data?
        let executeBits: Int?
    }

    private struct Archive: Codable {
        let version: Int
        let entries: [Entry]
        var info: CloudSkillInfo?
    }

    init(folder: URL) throws {
        let manager = FileManager.default
        let root = folder.standardizedFileURL
        guard root.resolvingSymlinksInPath().path == root.path,
              try manager.attributesOfItem(atPath: root.path)[.type] as? FileAttributeType == .typeDirectory
        else { throw AtlasError("iCloud sync requires a regular skill folder.") }
        var traversalError: Error?
        guard let files = manager.enumerator(at: root, includingPropertiesForKeys: nil, errorHandler: { _, error in
            traversalError = error
            return false
        }) else { throw AtlasError("Couldn’t read the skill folder.") }

        var entries: [Entry] = []
        var bytes = 0
        for case let file as URL in files {
            if file.lastPathComponent == ".DS_Store" {
                files.skipDescendants()
                continue
            }
            let path = file.pathComponents.suffix(files.level).joined(separator: "/")
            let attributes = try manager.attributesOfItem(atPath: file.path)
            switch attributes[.type] as? FileAttributeType {
            case .typeDirectory:
                entries.append(Entry(path: path, contents: nil, executeBits: nil))
            case .typeRegular:
                let content: Data
                do {
                    content = try PackageFileReader.read(root: root, path: path, limit: Self.maxContentBytes - bytes)
                } catch PackageFileReader.Failure.tooLarge {
                    throw Self.tooLarge
                } catch {
                    throw AtlasError("iCloud sync couldn’t read a regular file at \(path).")
                }
                bytes += content.count
                let execute = (attributes[.posixPermissions] as? NSNumber)?.intValue ?? 0
                entries.append(Entry(path: path, contents: content, executeBits: execute & 0o111))
            default:
                throw AtlasError("iCloud sync can’t copy links or special files (\(file.lastPathComponent)).")
            }
            guard entries.count <= Self.maxEntries, bytes <= Self.maxContentBytes else { throw Self.tooLarge }
        }
        if let traversalError { throw traversalError }
        try self.init(entries: entries, info: nil)
    }

    init(data: Data) throws {
        guard data.count <= Self.maxEncodedBytes else { throw Self.tooLarge }
        let archive = try Self.decoder().decode(Archive.self, from: data)
        guard [1, 2].contains(archive.version) else { throw AtlasError("This skill needs a newer version of Skills Atlas.") }
        try self.init(entries: archive.entries, info: archive.version == 2 ? archive.info : nil)
    }

    /// The same files with different metadata.
    func with(_ info: CloudSkillInfo?) -> CloudSkill {
        CloudSkill(digest: digest, info: info, entries: entries, content: content)
    }

    private init(digest: String, info: CloudSkillInfo?, entries: [Entry], content: Data) {
        self.digest = digest
        self.info = info
        self.entries = entries
        self.content = content
    }

    /// The JSON settings every file in the iCloud folder uses.
    static func encoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }

    static func decoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }

    /// Writes the files into a fresh temporary folder for `body`, then removes it.
    func withStagedCopy<T>(_ body: (URL) throws -> T) throws -> T {
        let staging = FileManager.default.temporaryDirectory
            .appending(path: "atlas-icloud-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: staging) }
        try write(to: staging)
        return try body(staging)
    }

    /// The file to write: the current format when there's metadata, the first format otherwise.
    func encoded() throws -> Data {
        guard let info else { return content }
        // With sorted keys, the current format is the first one with `"info":…` before the version.
        // Splicing it in saves encoding every file again; anything unexpected encodes in full.
        let tail = Data(#","version":1}"#.utf8)
        var data: Data
        if content.count > tail.count, content.suffix(tail.count) == tail {
            data = content.prefix(content.count - tail.count)
            data.append(Data(#","info":"#.utf8))
            data.append(try Self.encoder().encode(info))
            data.append(Data(#","version":2}"#.utf8))
        } else {
            data = try Self.encoder().encode(Archive(version: 2, entries: entries, info: info))
        }
        guard data.count <= Self.maxEncodedBytes else { throw Self.tooLarge }
        return data
    }

    private init(entries: [Entry], info: CloudSkillInfo?) throws {
        guard entries.count <= Self.maxEntries else { throw Self.tooLarge }
        let sorted = entries.sorted { $0.path < $1.path }
        var paths = Set<String>()
        var directories = Set<String>()
        var bytes = 0
        for entry in sorted {
            let components = entry.path.split(separator: "/", omittingEmptySubsequences: false)
            let parent = components.dropLast().joined(separator: "/")
            guard !entry.path.isEmpty, !entry.path.utf8.contains(0),
                  components.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." && $0 != ".DS_Store" }),
                  parent.isEmpty || directories.contains(parent),
                  paths.insert(entry.path.precomposedStringWithCanonicalMapping.lowercased()).inserted
            else { throw AtlasError("The iCloud skill contains an invalid or duplicate path.") }
            if let contents = entry.contents {
                guard let execute = entry.executeBits, execute == execute & 0o111 else {
                    throw AtlasError("The iCloud skill contains invalid file permissions.")
                }
                bytes += contents.count
                guard bytes <= Self.maxContentBytes else { throw Self.tooLarge }
            } else {
                guard entry.executeBits == nil else {
                    throw AtlasError("The iCloud skill contains invalid directory permissions.")
                }
                directories.insert(entry.path)
            }
        }
        // The first format's encoding of the files alone: the digest every receipt already holds.
        let content = try Self.encoder().encode(Archive(version: 1, entries: sorted, info: nil))
        guard content.count <= Self.maxEncodedBytes else { throw Self.tooLarge }
        digest = SHA256.hash(data: content).description
        self.entries = sorted
        self.info = info
        self.content = content
    }

    /// The skill's manifest, checked against the name the file is stored under.
    func manifest(named name: String) throws -> SkillManifest {
        guard let data = entries.first(where: { $0.path == "SKILL.md" })?.contents, data.count <= PackageFileReader.manifestLimit else {
            throw AtlasError("An iCloud skill needs a regular SKILL.md under 2 MB.")
        }
        let manifest = try SkillManifest.read(data, fallback: name)
        guard manifest.name == name, manifest.warning == nil else {
            throw AtlasError("The iCloud skill filename must match a valid name and description in SKILL.md.")
        }
        return manifest
    }

    func write(to folder: URL) throws {
        let manager = FileManager.default
        try manager.createDirectory(at: folder, withIntermediateDirectories: false)
        for entry in entries {
            let url = folder.appending(path: entry.path)
            if let data = entry.contents {
                try data.write(to: url, options: .withoutOverwriting)
                let execute = (entry.executeBits ?? 0) & 0o111
                if execute != 0 {
                    let mode = (try manager.attributesOfItem(atPath: url.path)[.posixPermissions] as? NSNumber)?.intValue ?? 0o600
                    try manager.setAttributes([.posixPermissions: mode | execute], ofItemAtPath: url.path)
                }
            } else {
                try manager.createDirectory(at: url, withIntermediateDirectories: false)
            }
        }
    }

    private static var tooLarge: AtlasError {
        AtlasError("iCloud sync supports skill packages up to 32 MB and 10,000 entries.")
    }
}

struct CloudSkillStore {
    let folder: URL

    /// The file names here, with iCloud placeholders (`.<name>.icloud`) under the name they stand for.
    func filenames() throws -> [String] {
        let manager = FileManager.default
        guard try manager.attributesOfItem(atPath: folder.path)[.type] as? FileAttributeType == .typeDirectory else {
            throw AtlasError("The Skills Atlas folder in iCloud Drive must be a regular folder.")
        }
        let names = try manager.contentsOfDirectory(atPath: folder.path)
        return Set(names.map { name in
            name.hasPrefix(".") && name.hasSuffix(".icloud") ? String(name.dropFirst().dropLast(".icloud".count)) : name
        }).sorted()
    }

    /// First-format skills in this folder.
    func keys() throws -> [CloudSkillKey] {
        try filenames().compactMap(CloudSkillKey.init(filename:))
    }

    func read(_ key: CloudSkillKey) throws -> CloudSkill? { try read(filename: key.filename) }

    /// The skill in `filename`, or nil while it's still downloading (the download is started).
    func read(filename: String) throws -> CloudSkill? {
        let url = folder.appending(path: filename)
        guard try isDownloaded(url) else { return nil }
        return try coordinate(reading: url) { try readSnapshot(at: $0) }
    }

    /// True when `url` is here in full. Otherwise starts its download.
    private func isDownloaded(_ url: URL) throws -> Bool {
        let status = (try? url.resourceValues(forKeys: [.ubiquitousItemDownloadingStatusKey]))?.ubiquitousItemDownloadingStatus
        guard status == .notDownloaded || status == .downloaded || exists(placeholder(for: url)) else { return true }
        try FileManager.default.startDownloadingUbiquitousItem(at: url)
        return false
    }

    /// True when iCloud kept several versions because two Macs wrote the file at once.
    func hasUnresolvedConflicts(filename: String) -> Bool {
        let values = try? folder.appending(path: filename).resourceValues(forKeys: [.ubiquitousItemHasUnresolvedConflictsKey])
        return values?.ubiquitousItemHasUnresolvedConflicts == true
    }

    /// One version of a file iCloud flagged: the current one (`version` nil) or a conflicting one.
    struct FileVersion {
        let skill: CloudSkill
        let modified: Date?
        let version: NSFileVersion?
    }

    /// Keep the versions locked from enumeration through backup and selection. A version that
    /// cannot be read or backed up must remain unresolved for a later attempt.
    func resolveVersions(filename: String, choosing: ([FileVersion]) throws -> FileVersion) throws {
        try coordinate(writing: folder.appending(path: filename), options: .forMerging) { url in
            let conflicts = NSFileVersion.unresolvedConflictVersionsOfItem(at: url) ?? []
            guard !conflicts.isEmpty else { return }
            func snapshot(at url: URL, version: NSFileVersion?, modified: Date?) throws -> FileVersion {
                guard let data = readSmallFile(url, limit: CloudSkill.maxEncodedBytes) else {
                    throw AtlasError("Atlas couldn’t read an iCloud version. It kept all versions for another sync.")
                }
                return try FileVersion(skill: CloudSkill(data: data), modified: modified, version: version)
            }
            let current = try snapshot(at: url, version: nil, modified: NSFileVersion.currentVersionOfItem(at: url)?.modificationDate)
            let others = try conflicts.map { try snapshot(at: $0.url, version: $0, modified: $0.modificationDate) }
            let chosen = try choosing([current] + others)
            if let version = chosen.version { try version.replaceItem(at: url, options: []) }
            for conflict in conflicts { conflict.isResolved = true }
        }
    }

    /// True while a file written here hasn't finished reaching iCloud.
    func isUploading(filename: String) -> Bool {
        let values = try? folder.appending(path: filename).resourceValues(forKeys: [.isUbiquitousItemKey, .ubiquitousItemIsUploadedKey])
        return values?.isUbiquitousItem == true && values?.ubiquitousItemIsUploaded == false
    }

    /// When the file last changed, for choosing between versions nobody on this Mac has.
    func modificationDate(filename: String) -> Date? {
        try? folder.appending(path: filename).resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
    }

    /// Writes `package`. With `expectedDigest`, only over a file that still holds those files;
    /// without, only where no file exists yet.
    func write(_ package: CloudSkill, filename: String, replacing expectedDigest: String?) throws {
        let data = try package.encoded()
        try coordinate(writing: folder.appending(path: filename), options: .forReplacing) { url in
            if let expectedDigest {
                guard try readSnapshot(at: url).digest == expectedDigest else {
                    throw AtlasError("The iCloud copy changed. Try syncing again.")
                }
            } else if exists(url) || exists(placeholder(for: url)) {
                throw AtlasError("An iCloud copy of this skill already exists.")
            }
            try data.write(to: url, options: .atomic)
        }
    }

    /// A first-format file may receive another Mac's edit while migration is saving its backup.
    func remove(_ key: CloudSkillKey, ifMatching digest: String) throws {
        try coordinate(writing: folder.appending(path: key.filename), options: .forDeleting) { url in
            guard try readSnapshot(at: url).digest == digest else {
                throw AtlasError("The iCloud copy changed during migration. Try syncing again.")
            }
            try FileManager.default.removeItem(at: url)
        }
    }

    /// Removes `filename`, or its placeholder when it hasn't downloaded. Nothing there is fine.
    func remove(filename: String) throws {
        let url = folder.appending(path: filename)
        let target = exists(url) ? url : placeholder(for: url)
        guard exists(target) else { return }
        try coordinate(writing: target, options: .forDeleting) { try FileManager.default.removeItem(at: $0) }
    }

    // MARK: Removal markers

    private static func removalFilename(_ name: String) -> String { name + CloudRemoval.suffix }

    func writeRemoval(_ marker: CloudRemoval, for name: String) throws {
        let data = try CloudSkill.encoder().encode(marker)
        try coordinate(writing: folder.appending(path: Self.removalFilename(name)), options: .forReplacing) {
            try data.write(to: $0, options: .atomic)
        }
    }

    /// The marker for `name`, or nil while it is downloading.
    func readRemoval(for name: String) throws -> CloudRemoval? {
        let url = folder.appending(path: Self.removalFilename(name))
        guard try isDownloaded(url) else { return nil }
        return try coordinate(reading: url) { url in
            guard let data = readSmallFile(url, limit: 64 * 1024) else {
                throw AtlasError("Atlas couldn’t read the iCloud removal marker.")
            }
            return try CloudSkill.decoder().decode(CloudRemoval.self, from: data)
        }
    }

    func removeRemoval(for name: String) throws { try remove(filename: Self.removalFilename(name)) }

    // MARK: Coordination

    /// Runs `body` with coordinated read access to `url`, so iCloud doesn't change the file underneath.
    private func coordinate<T>(reading url: URL, _ body: (URL) throws -> T) throws -> T {
        var error: NSError?
        var result: Result<T, Error>?
        NSFileCoordinator().coordinate(readingItemAt: url, options: .withoutChanges, error: &error) { url in
            result = Result { try body(url) }
        }
        return try Self.outcome(result, error)
    }

    /// Runs `body` with coordinated write access to `url`.
    private func coordinate<T>(writing url: URL, options: NSFileCoordinator.WritingOptions, _ body: (URL) throws -> T) throws -> T {
        var error: NSError?
        var result: Result<T, Error>?
        NSFileCoordinator().coordinate(writingItemAt: url, options: options, error: &error) { url in
            result = Result { try body(url) }
        }
        return try Self.outcome(result, error)
    }

    private static func outcome<T>(_ result: Result<T, Error>?, _ error: NSError?) throws -> T {
        if let error { throw error }
        guard let result else { throw AtlasError("Couldn’t reach the iCloud copy.") }
        return try result.get()
    }

    private func readSnapshot(at url: URL) throws -> CloudSkill {
        let values = try url.resourceValues(forKeys: [
            .isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey, .ubiquitousItemHasUnresolvedConflictsKey
        ])
        guard values.ubiquitousItemHasUnresolvedConflicts != true else {
            throw AtlasError("Two Macs changed this skill in iCloud at the same moment. Atlas will keep the newer copy on the next sync.")
        }
        guard values.isRegularFile == true, values.isSymbolicLink != true,
              let size = values.fileSize, size <= CloudSkill.maxEncodedBytes
        else { throw AtlasError("The iCloud skill file is invalid or too large.") }
        return try CloudSkill(data: Data(contentsOf: url))
    }

    private func placeholder(for url: URL) -> URL {
        url.deletingLastPathComponent().appending(path: ".\(url.lastPathComponent).icloud")
    }
}
