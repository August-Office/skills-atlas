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

    /// How sync receipts name a current-format skill. First-format receipts use the bare file name,
    /// which never contains a slash.
    static func receiptKey(for name: String) -> String { folderName + "/" + filename(for: name) }

    static func name(ofReceiptKey key: String) -> String? {
        guard key.hasPrefix(folderName + "/") else { return nil }
        return name(of: String(key.dropFirst(folderName.count + 1)))
    }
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
                let size = (attributes[.size] as? NSNumber)?.intValue ?? 0
                guard size <= Self.maxContentBytes - bytes else { throw Self.tooLarge }
                let content = try Data(contentsOf: file)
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
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let archive = try decoder.decode(Archive.self, from: data)
        guard [1, 2].contains(archive.version) else { throw AtlasError("This skill needs a newer version of Skills Atlas.") }
        try self.init(entries: archive.entries, info: archive.version == 2 ? archive.info : nil)
    }

    /// The same files with different metadata.
    func with(_ info: CloudSkillInfo?) -> CloudSkill {
        CloudSkill(digest: digest, info: info, entries: entries)
    }

    private init(digest: String, info: CloudSkillInfo?, entries: [Entry]) {
        self.digest = digest
        self.info = info
        self.entries = entries
    }

    private static func encoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }

    /// The file to write: the current format when there's metadata, the first format otherwise.
    func encoded() throws -> Data {
        let data = try Self.encoder().encode(Archive(version: info == nil ? 1 : 2, entries: entries, info: info))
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
    }

    func manifest(for key: CloudSkillKey) throws -> SkillManifest {
        let manifest = try manifest(named: key.name)
        try checkNameNotReserved(key.name, for: key.agent)
        return manifest
    }

    /// The skill's manifest, checked against the name the file is stored under.
    func manifest(named name: String) throws -> SkillManifest {
        guard let data = entries.first(where: { $0.path == "SKILL.md" })?.contents, data.count <= 2_000_000 else {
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
        let values = try? url.resourceValues(forKeys: [.ubiquitousItemDownloadingStatusKey])
        if values?.ubiquitousItemDownloadingStatus == .notDownloaded
            || values?.ubiquitousItemDownloadingStatus == .downloaded
            || exists(placeholder(for: url)) {
            try FileManager.default.startDownloadingUbiquitousItem(at: url)
            return nil
        }
        var error: NSError?
        var result: Result<CloudSkill, Error>?
        NSFileCoordinator().coordinate(readingItemAt: url, options: .withoutChanges, error: &error) { coordinated in
            result = Result { try readSnapshot(at: coordinated) }
        }
        if let error { throw error }
        guard let result else { throw AtlasError("Couldn’t read the iCloud copy.") }
        return try result.get()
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
        let url = folder.appending(path: filename)
        let data = try package.encoded()
        var error: NSError?
        var result: Result<Void, Error>?
        NSFileCoordinator().coordinate(writingItemAt: url, options: .forReplacing, error: &error) { coordinated in
            result = Result {
                if let expectedDigest {
                    guard try readSnapshot(at: coordinated).digest == expectedDigest else {
                        throw AtlasError("The iCloud copy changed. Try syncing again.")
                    }
                } else if exists(coordinated) || exists(placeholder(for: coordinated)) {
                    throw AtlasError("An iCloud copy of this skill already exists.")
                }
                try data.write(to: coordinated, options: .atomic)
            }
        }
        if let error { throw error }
        guard let result else { throw AtlasError("Couldn’t write the iCloud copy.") }
        try result.get()
    }

    func remove(_ key: CloudSkillKey) throws { try remove(filename: key.filename) }

    func remove(filename: String) throws {
        guard try filenames().contains(filename) else { return }
        let url = folder.appending(path: filename)
        var error: NSError?
        var result: Result<Void, Error>?
        NSFileCoordinator().coordinate(writingItemAt: url, options: .forDeleting, error: &error) { coordinated in
            result = Result { try FileManager.default.removeItem(at: coordinated) }
        }
        if let error { throw error }
        guard let result else { throw AtlasError("Couldn’t remove the iCloud copy.") }
        try result.get()
    }

    private func readSnapshot(at url: URL) throws -> CloudSkill {
        let values = try url.resourceValues(forKeys: [
            .isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey, .ubiquitousItemHasUnresolvedConflictsKey
        ])
        guard values.ubiquitousItemHasUnresolvedConflicts != true else {
            throw AtlasError("Resolve the conflicting iCloud versions in Finder before syncing.")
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
