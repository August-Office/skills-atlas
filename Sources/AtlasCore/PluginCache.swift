import Foundation

/// A whole plugin version; individual skill folders belong to that version.
public struct PluginCacheVersion: Identifiable, Sendable {
    public var id: String { folder.path }
    public let folder: URL
    public let marketplace: String
    public let plugin: String
    public let displayName: String
    public var version: String { folder.lastPathComponent }
    public var canRemove: Bool { fingerprint != nil }
    public fileprivate(set) var reason: String
    /// Space the version takes on disk, in bytes. Links count as zero.
    public fileprivate(set) var size: Int64 = 0
    fileprivate let identity: FileIdentity?
    fileprivate var fingerprint: String?
}

extension Library {
    public func pluginCacheVersions() throws -> [PluginCacheVersion] {
        let cache = discovery.codexHome.appending(path: "plugins/cache").standardizedFileURL
        guard exists(cache) else { return [] }
        guard cache.resolvingSymlinksInPath().path == cache.path else {
            throw AtlasError("The plugin cache is a linked folder. Manage it through Codex.")
        }

        var result: [PluginCacheVersion] = []
        for market in try directDirectories(in: cache) {
            for plugin in try directDirectories(in: market) {
                result += try versions(in: plugin, marketplace: market.lastPathComponent)
            }
        }
        if result.contains(where: \.canRemove) {
            let activePaths = try activeSkillPaths()
            for i in result.indices where result[i].canRemove {
                let path = result[i].folder.path
                if activePaths.contains(where: { $0 == path || $0.hasPrefix(path + "/") }) {
                    result[i].fingerprint = nil
                    result[i].reason = "An agent or project reads a skill from this folder."
                }
            }
        }
        return result.sorted { $0.id.localizedStandardCompare($1.id) == .orderedAscending }
    }

    public func trashPluginCacheVersion(_ entry: PluginCacheVersion) throws {
        try trashPluginCacheVersion(entry) { folder in
            try FileManager.default.trashItem(at: folder, resultingItemURL: nil)
        }
    }

    func trashPluginCacheVersion(_ entry: PluginCacheVersion, move: (URL) throws -> Void) throws {
        guard entry.canRemove,
              let fresh = try pluginCacheVersions().first(where: { $0.id == entry.id }),
              fresh.canRemove, fresh.fingerprint == entry.fingerprint,
              let identity = entry.identity, identity == fresh.identity,
              fresh.folder.path == fresh.folder.resolvingSymlinksInPath().path,
              FileIdentity(fresh.folder) == identity else {
            throw AtlasError("This version changed or is in use. Review the plugin cache again.")
        }
        try move(URL(fileURLWithPath: fresh.folder.path, isDirectory: false))
    }

    private func directDirectories(in parent: URL) throws -> [URL] {
        try FileManager.default.contentsOfDirectory(atPath: parent.path)
            .filter { !$0.hasPrefix(".") }
            .map { parent.appending(path: $0, directoryHint: .notDirectory) }
            .filter { try fileType($0) == .typeDirectory }
    }

    private func fileType(_ url: URL) throws -> FileAttributeType? {
        try FileManager.default.attributesOfItem(atPath: url.path)[.type] as? FileAttributeType
    }

    private func versions(in plugin: URL, marketplace: String) throws -> [PluginCacheVersion] {
        let contents = try FileManager.default.contentsOfDirectory(atPath: plugin.path)
            .map { plugin.appending(path: $0, directoryHint: .notDirectory) }
        let folders = try contents.filter {
            let type = try fileType($0)
            return type == .typeDirectory || type == .typeSymbolicLink
        }
        // Codex gives "local" priority and otherwise compares SemVer when both names parse.
        // Only rank ordinary x.y.z directories; opaque revisions and aliases need Codex's context.
        var ranked: [(folder: URL, number: [UInt64])] = []
        var names: [URL: String] = [:]
        for folder in folders {
            guard try fileType(folder) == .typeDirectory,
                  let manifest = pluginManifest(folder, plugin: plugin.lastPathComponent) else { continue }
            if let display = manifest.interface?.displayName?.trimmingCharacters(in: .whitespacesAndNewlines),
               !display.isEmpty, display.count <= 160, !display.contains(where: { $0.isNewline }) {
                names[folder] = display
            }
            guard manifest.version == folder.lastPathComponent, let number = numericVersion(folder.lastPathComponent) else { continue }
            ranked.append((folder, number))
        }
        let latest = ranked.count == folders.count
            ? ranked.max { $0.number.lexicographicallyPrecedes($1.number) }?.folder
            : nil
        return try folders.filter { !$0.lastPathComponent.hasPrefix(".") }.map { folder in
            var entry = PluginCacheVersion(folder: folder, marketplace: marketplace, plugin: plugin.lastPathComponent,
                                           displayName: names[folder] ?? plugin.lastPathComponent,
                                           reason: "Codex manages this version. Atlas can’t confirm it is an older copy.",
                                           identity: FileIdentity(folder))
            entry.size = diskSize(of: folder)
            if try fileType(folder) == .typeSymbolicLink {
                entry.reason = "This is a link to another folder. Codex manages it."
                return entry
            }
            if folders.count == 1 {
                entry.reason = "This is the only cached version of this plugin."
                return entry
            }
            guard let latest else { return entry }
            guard folder != latest else {
                entry.reason = "This is the current cached version."
                return entry
            }
            guard entry.identity != nil,
                  let inventory = try? PackageScanner.inventory(of: folder),
                  inventory.limitMessage == nil, inventory.blockingEntries.isEmpty,
                  inventory.excluded.allSatisfy({ $0.path.components(separatedBy: "/").last == ".DS_Store" && $0.kind == .file }),
                  let fingerprint = inventory.fingerprint else {
                entry.reason = "Atlas couldn’t verify all the files in this version."
                return entry
            }
            entry.fingerprint = fingerprint
            entry.reason = "Version \(latest.lastPathComponent) is available in the same cache."
            return entry
        }
    }

    /// Allocated size of everything under `folder`, without following links.
    private func diskSize(of folder: URL) -> Int64 {
        guard (try? fileType(folder)) == .typeDirectory else { return 0 }
        let keys: [URLResourceKey] = [.totalFileAllocatedSizeKey, .fileAllocatedSizeKey, .isRegularFileKey]
        guard let walker = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: keys) else { return 0 }
        var total: Int64 = 0
        for case let url as URL in walker {
            guard let values = try? url.resourceValues(forKeys: Set(keys)), values.isRegularFile == true else { continue }
            total += Int64(values.totalFileAllocatedSize ?? values.fileAllocatedSize ?? 0)
        }
        return total
    }

    private func numericVersion(_ name: String) -> [UInt64]? {
        let fields = name.split(separator: ".", omittingEmptySubsequences: false)
        guard fields.count == 3 else { return nil }
        var numbers: [UInt64] = []
        for field in fields {
            guard field.wholeMatch(of: /0|[1-9][0-9]*/) != nil, let number = UInt64(field) else { return nil }
            numbers.append(number)
        }
        return numbers
    }

    private struct PluginManifest: Decodable {
        struct Interface: Decodable { let displayName: String? }
        let name: String
        let version: String?
        let interface: Interface?
    }

    private func pluginManifest(_ folder: URL, plugin: String) -> PluginManifest? {
        let file = folder.appending(path: ".codex-plugin/plugin.json")
        guard file.path == file.resolvingSymlinksInPath().path,
              let data = readSmallFile(file, limit: 1 << 20),
              let manifest = try? JSONDecoder().decode(PluginManifest.self, from: data),
              manifest.name == plugin else { return nil }
        return manifest
    }

    private func activeSkillPaths() throws -> Set<String> {
        let projectFolders: [URL?] = [nil] + (try projects()).map(\.url)
        var visited: Set<String> = []
        var paths: Set<String> = []
        for project in projectFolders {
            for root in discovery.roots(project: project, includePluginCache: false) where visited.insert(root.url.path).inserted {
                paths.insert(root.url.resolvingSymlinksInPath().path)
                for folder in skillFolders(in: root) {
                    paths.insert(folder.appending(path: "SKILL.md").resolvingSymlinksInPath().path)
                }
            }
        }
        return paths
    }
}
