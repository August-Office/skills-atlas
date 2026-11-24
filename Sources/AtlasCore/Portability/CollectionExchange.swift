import Foundation

/// The portable form of a collection. Written as `<name>.atlascollection` (manifest only) or inside
/// `<name>.atlascollection.zip` next to the bundled packages. See docs/ARCHITECTURE.md for the format.
public struct CollectionManifest: Codable, Sendable {
    public static let format = "skills-atlas.collection"
    public static let fileName = "collection.atlascollection"

    public struct Entry: Codable, Sendable {
        public var name: String
        public var provenance: String?
        public var fingerprint: String?
        public var version: String?
        /// Folder of the bundled package, relative to the manifest, such as `packages/01-review`.
        public var package: String?
    }

    public var format: String
    public var version: Int
    public var name: String
    public var summary: String
    public var exportedAt: Date
    public var items: [Entry]
}

/// A validated collection file, staged and ready to review. Nothing is installed or saved until
/// the person asks: plan it with `planCollectionImport`, save it with `saveImportedCollection`.
public struct CollectionImport: Identifiable, Sendable {
    public struct Package: Sendable {
        public let folder: URL
        public let fingerprint: String
    }

    public let id: UUID
    public let collection: SkillCollection
    /// Bundled packages by `SkillCollection.Item.id`. Preview each with `inventory(folder:)`.
    public let packages: [String: Package]
    let staging: URL?
}

extension Library {
    static let maxCollectionItems = 1_000

    /// Writes a collection for sharing. Without `bundlePackages` this is a small JSON manifest that
    /// names skills by source and fingerprint. With it, Atlas also copies each skill's package (minus
    /// `.git` and `.DS_Store`) into a zip. Local folder paths are never written. Returns the new file.
    public func exportCollection(_ collection: SkillCollection, to directory: URL, bundlePackages: Bool,
                                 catalog: Catalog) throws -> URL {
        let manager = FileManager.default
        let slug = safeFileName(collection.name, fallback: "Collection")
        let staging = directory.appending(path: ".atlas-export-\(UUID().uuidString)", directoryHint: .isDirectory)
        try manager.createDirectory(at: staging, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: staging) }
        let bundle = staging.appending(path: slug, directoryHint: .isDirectory)
        try manager.createDirectory(at: bundle, withIntermediateDirectories: true)

        var entries: [CollectionManifest.Entry] = []
        for (index, item) in collection.items.enumerated() {
            var entry = CollectionManifest.Entry(name: item.name, provenance: item.provenance, fingerprint: item.fingerprint,
                                                 version: item.version, package: nil)
            if bundlePackages {
                guard let location = resolve(item, in: catalog).location else {
                    throw AtlasError("Atlas can’t find a copy of “\(item.name)” to bundle. Remove it from the collection or export without packages.")
                }
                let relative = String(format: "packages/%02d-%@", index + 1, location.manifest.name)
                let inventory = try stagePackage(from: location.folder, to: bundle.appending(path: relative, directoryHint: .isDirectory),
                                                 expectedFingerprint: location.fingerprint)
                entry.package = relative
                entry.fingerprint = inventory.fingerprint
                entry.version = location.manifest.version
                entry.provenance = location.provenance ?? item.provenance
            }
            entries.append(entry)
        }
        let manifest = CollectionManifest(format: CollectionManifest.format, version: 1, name: collection.name,
                                          summary: collection.summary, exportedAt: Date(), items: entries)
        if bundlePackages {
            try PortableJSON.write(manifest, to: bundle.appending(path: CollectionManifest.fileName))
            let archive = staging.appending(path: "archive.zip")
            try DittoArchive.create(from: bundle, at: archive)
            let target = directory.appending(path: slug + ".atlascollection.zip")
            try publishExclusively(archive, to: target)
            return target
        }
        let file = staging.appending(path: "manifest.atlascollection")
        try PortableJSON.write(manifest, to: file)
        let target = directory.appending(path: slug + ".atlascollection")
        try publishExclusively(file, to: target)
        return target
    }

    /// Reads and validates a `.atlascollection` file or `.atlascollection.zip` bundle: format and
    /// version, names, sizes, paths (no escapes or links) and that every bundled package matches
    /// its recorded fingerprint. Throws on anything unexpected; installs nothing.
    public func prepareCollectionImport(from url: URL) throws -> CollectionImport {
        let id = UUID()
        if try Self.isZip(url) {
            let staging = stateDirectory.appending(path: "imports/\(id.uuidString)", directoryHint: .isDirectory)
            do {
                try DittoArchive.extract(url, into: staging)
                try validatePackage(staging)
                let top = try Self.singleFolder(in: staging)
                guard let manifest = try PortableJSON.read(CollectionManifest.self, from: top.appending(path: CollectionManifest.fileName),
                                                           limit: 2 * 1024 * 1024)
                else { throw AtlasError("This archive has no collection manifest.") }
                let (collection, packages) = try validate(manifest, root: top)
                return CollectionImport(id: id, collection: collection, packages: packages, staging: staging)
            } catch {
                try? FileManager.default.removeItem(at: staging)
                throw error
            }
        }
        guard let manifest = try PortableJSON.read(CollectionManifest.self, from: url, limit: 2 * 1024 * 1024) else {
            throw AtlasError("Atlas can’t find \(url.lastPathComponent).")
        }
        let (collection, packages) = try validate(manifest, root: nil)
        return CollectionImport(id: id, collection: collection, packages: packages, staging: nil)
    }

    private func validate(_ manifest: CollectionManifest, root: URL?) throws -> (SkillCollection, [String: CollectionImport.Package]) {
        guard manifest.format == CollectionManifest.format else { throw AtlasError("This isn’t a Skills Atlas collection.") }
        guard manifest.version == 1 else { throw AtlasError("This collection was made by a newer version of Atlas.") }
        let name = manifest.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name.count <= 200, manifest.summary.count <= 10_000 else { throw AtlasError("The collection’s name or description is invalid.") }
        guard manifest.items.count <= Self.maxCollectionItems else { throw AtlasError("The collection has too many skills.") }
        var items: [SkillCollection.Item] = []
        var packages: [String: CollectionImport.Package] = [:]
        var usedPackages = Set<String>()
        for entry in manifest.items {
            guard isInstallableSkillName(entry.name) else { throw AtlasError("“\(entry.name.prefix(80))” isn’t a valid skill name.") }
            if let fingerprint = entry.fingerprint, fingerprint.wholeMatch(of: /sha256:[0-9a-f]{64}/) == nil {
                throw AtlasError("The fingerprint for “\(entry.name)” is malformed.")
            }
            if let provenance = entry.provenance, provenance.count > 300 || provenance.contains(where: \.isNewline) {
                throw AtlasError("The source for “\(entry.name)” is malformed.")
            }
            let item = SkillCollection.Item(name: entry.name, provenance: entry.provenance, fingerprint: entry.fingerprint,
                                            version: entry.version.map { String($0.prefix(100)) })
            items.append(item)
            guard let relative = entry.package else { continue }
            guard let root else { throw AtlasError("“\(entry.name)” refers to a bundled package, but this file has none.") }
            let parts = relative.split(separator: "/", omittingEmptySubsequences: false)
            guard parts.count == 2, parts[0] == "packages", !parts[1].isEmpty, !parts[1].hasPrefix("."),
                  usedPackages.insert(relative).inserted else {
                throw AtlasError("The package path for “\(entry.name)” is invalid.")
            }
            let folder = root.appending(path: relative, directoryHint: .isDirectory).standardizedFileURL
            guard folder.path.hasPrefix(root.standardizedFileURL.path + "/"), !isSymbolicLink(folder),
                  (try? folder.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
            else { throw AtlasError("The bundled package for “\(entry.name)” is missing.") }
            let inventory = try PackageScanner.inventory(of: folder)
            if let limit = inventory.limitMessage { throw AtlasError(limit) }
            guard inventory.blockingEntries.isEmpty else { throw AtlasError("The package for “\(entry.name)” contains links.") }
            guard let fingerprint = inventory.fingerprint, fingerprint == entry.fingerprint else {
                throw AtlasError("The package for “\(entry.name)” doesn’t match its recorded fingerprint. The file may have been altered. Atlas won’t import it.")
            }
            let skill = try inspect(folder: folder)
            guard skill.name == entry.name, skill.warning == nil else {
                throw AtlasError("The package for “\(entry.name)” has a different name in its SKILL.md.")
            }
            packages[item.id] = CollectionImport.Package(folder: folder, fingerprint: fingerprint)
        }
        return (SkillCollection(name: name, summary: manifest.summary, items: items), packages)
    }

    /// What importing would install: bundled packages where present, otherwise matching copies
    /// already on this Mac. Writes nothing.
    public func planCollectionImport(_ imported: CollectionImport, agents: Set<Agent>, project: URL?, catalog: Catalog) -> InstallPlan {
        let targets = installTargets(for: agents, project: project)
        var items: [InstallPlan.Item] = []
        for entry in imported.collection.items {
            let package = imported.packages[entry.id]
            let resolved: (location: SkillLocation?, notes: [String]) = package == nil ? resolve(entry, in: catalog) : (nil, [])
            let source = package?.folder ?? resolved.location?.folder
            let fingerprint = package?.fingerprint ?? resolved.location?.fingerprint
            let origin = Self.origin(for: entry.provenance) ?? resolved.location.map(portableOrigin(for:))
                ?? "Skills Atlas collection “\(imported.collection.name)”"
            for target in targets {
                items.append(planItem(name: entry.name, source: source, fingerprint: fingerprint, agent: target.agent,
                                      project: project, origin: origin, notes: resolved.notes))
            }
        }
        return InstallPlan(title: "“\(imported.collection.name)”", items: items)
    }

    /// Saves an imported collection to the person's collections. Bundled packages aren't kept.
    @discardableResult
    public func saveImportedCollection(_ imported: CollectionImport) throws -> SkillCollection {
        try createCollection(name: imported.collection.name, summary: imported.collection.summary, items: imported.collection.items)
    }

    /// Removes an import's staged files. Call when the person finishes or cancels.
    public func discardImport(_ imported: CollectionImport) {
        if let staging = imported.staging { try? FileManager.default.removeItem(at: staging) }
    }

    /// A receipt origin that keeps a GitHub provenance attributable after import.
    static func origin(for provenance: String?) -> String? {
        guard let provenance, provenance.hasPrefix("github.com/"), provenance.split(separator: "/").count >= 3 else { return nil }
        return "https://" + provenance
    }

    static func isZip(_ url: URL) throws -> Bool {
        guard !isSymbolicLink(url) else { throw AtlasError("Choose the file itself, not a link to it.") }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        return try handle.read(upToCount: 4) == Data([0x50, 0x4B, 0x03, 0x04])
    }

    static func singleFolder(in staging: URL) throws -> URL {
        let names = try FileManager.default.contentsOfDirectory(atPath: staging.path).filter { $0 != "__MACOSX" && $0 != ".DS_Store" }
        guard names.count == 1 else { throw AtlasError("The archive should contain one folder.") }
        let folder = staging.appending(path: names[0], directoryHint: .isDirectory)
        guard (try? folder.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else {
            throw AtlasError("The archive should contain one folder.")
        }
        return folder
    }
}
