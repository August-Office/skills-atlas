import CryptoKit
import Foundation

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

// A single file lets iCloud deliver the manifest and all supporting files together.
struct CloudSkill {
    private static let maxEntries = 10_000
    private static let maxContentBytes = 32 * 1024 * 1024
    static let maxEncodedBytes = 48 * 1024 * 1024

    let data: Data
    let digest: String
    private let entries: [Entry]

    private struct Entry: Codable {
        let path: String
        let contents: Data?
        let executeBits: Int?
    }

    private struct Archive: Codable {
        let version: Int
        let entries: [Entry]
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
        try self.init(entries: entries)
    }

    init(data: Data) throws {
        guard data.count <= Self.maxEncodedBytes else { throw Self.tooLarge }
        let archive = try JSONDecoder().decode(Archive.self, from: data)
        guard archive.version == 1 else { throw AtlasError("This skill needs a newer version of Skills Atlas.") }
        try self.init(entries: archive.entries)
    }

    private init(entries: [Entry]) throws {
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
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        data = try encoder.encode(Archive(version: 1, entries: sorted))
        guard data.count <= Self.maxEncodedBytes else { throw Self.tooLarge }
        digest = SHA256.hash(data: data).description
        self.entries = sorted
    }

    func manifest(for key: CloudSkillKey) throws -> SkillManifest {
        guard let data = entries.first(where: { $0.path == "SKILL.md" })?.contents, data.count <= 2_000_000 else {
            throw AtlasError("An iCloud skill needs a regular SKILL.md under 2 MB.")
        }
        let manifest = try SkillManifest.read(data, fallback: key.name)
        guard manifest.name == key.name, manifest.warning == nil else {
            throw AtlasError("The iCloud skill filename must match a valid name and description in SKILL.md.")
        }
        if key.agent == .claude && ["synced", "anthropic-skills"].contains(key.name) {
            throw AtlasError("Claude Code reserves the name “\(key.name)”.")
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

    func keys() throws -> [CloudSkillKey] {
        let manager = FileManager.default
        guard try manager.attributesOfItem(atPath: folder.path)[.type] as? FileAttributeType == .typeDirectory else {
            throw AtlasError("The Skills Atlas folder in iCloud Drive must be a regular folder.")
        }
        let names = try manager.contentsOfDirectory(atPath: folder.path)
        return Set(names.compactMap { name in
            let visibleName = name.hasPrefix(".") && name.hasSuffix(".icloud")
                ? String(name.dropFirst().dropLast(".icloud".count)) : name
            return CloudSkillKey(filename: visibleName)
        }).sorted { $0.filename < $1.filename }
    }

    func read(_ key: CloudSkillKey) throws -> CloudSkill? {
        let url = folder.appending(path: key.filename)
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

    func write(_ package: CloudSkill, for key: CloudSkillKey, replacing expectedDigest: String?) throws {
        let url = folder.appending(path: key.filename)
        var error: NSError?
        var result: Result<Void, Error>?
        NSFileCoordinator().coordinate(writingItemAt: url, options: .forReplacing, error: &error) { coordinated in
            result = Result {
                if let expectedDigest {
                    guard try readSnapshot(at: coordinated).digest == expectedDigest else {
                        throw AtlasError("The iCloud copy changed. Try syncing again.")
                    }
                } else if exists(coordinated) || exists(placeholder(for: coordinated)) {
                    throw AtlasError("An iCloud copy already exists for this agent.")
                }
                try package.data.write(to: coordinated, options: .atomic)
            }
        }
        if let error { throw error }
        guard let result else { throw AtlasError("Couldn’t write the iCloud copy.") }
        try result.get()
    }

    func remove(_ key: CloudSkillKey) throws {
        guard try keys().contains(key) else { return }
        let url = folder.appending(path: key.filename)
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
