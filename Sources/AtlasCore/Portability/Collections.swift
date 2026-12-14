import Foundation

/// A named, reusable set of skills, such as "Web project starter". Items name skills by identity,
/// not by folder, so a collection still applies after copies move.
public struct SkillCollection: Identifiable, Hashable, Codable, Sendable {
    public struct Item: Identifiable, Hashable, Codable, Sendable {
        public var id: String { "\(name)|\(provenance ?? "")|\(fingerprint ?? "")" }
        public var name: String
        /// Normalised source such as `github.com/owner/repo`, when known.
        public var provenance: String?
        /// Package fingerprint of the version the person picked.
        public var fingerprint: String?
        public var version: String?
        /// The folder the item was picked from. Local only; never exported unless asked.
        public var sourcePath: String?

        public init(name: String, provenance: String? = nil, fingerprint: String? = nil, version: String? = nil,
                    sourcePath: String? = nil) {
            self.name = name
            self.provenance = provenance
            self.fingerprint = fingerprint
            self.version = version
            self.sourcePath = sourcePath
        }

        public init(_ location: SkillLocation) {
            self.init(name: location.manifest.name, provenance: location.provenance, fingerprint: location.fingerprint,
                      version: location.manifest.version, sourcePath: location.folder.path)
        }
    }

    public let id: UUID
    public var name: String
    public var summary: String
    public var items: [Item]
    public let createdAt: Date
    public var modifiedAt: Date

    public init(id: UUID = UUID(), name: String, summary: String = "", items: [Item] = [],
                createdAt: Date = Date(), modifiedAt: Date? = nil) {
        self.id = id
        self.name = name
        self.summary = summary
        self.items = items
        self.createdAt = createdAt.wholeSeconds
        self.modifiedAt = (modifiedAt ?? createdAt).wholeSeconds
    }
}

struct CollectionList: Codable {
    var version = 1
    var collections: [SkillCollection] = []
}

extension Library {
    var collectionsFile: URL { stateDirectory.appending(path: "collections.json") }

    func loadCollections() throws -> CollectionList {
        guard let list = try PortableJSON.read(CollectionList.self, from: collectionsFile) else { return CollectionList() }
        guard list.version == 1 else { throw AtlasError("collections.json is from a newer version of Atlas.") }
        return list
    }

    public func collections() throws -> [SkillCollection] { try loadCollections().collections }

    @discardableResult
    public func createCollection(name: String, summary: String = "", items: [SkillCollection.Item] = []) throws -> SkillCollection {
        let title = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { throw AtlasError("Give the collection a name.") }
        var list = try loadCollections()
        let collection = SkillCollection(name: title, summary: summary, items: Self.unique(items))
        list.collections.append(collection)
        try PortableJSON.write(list, to: collectionsFile)
        return collection
    }

    /// Saves changes to an existing collection's name, summary or items.
    public func updateCollection(_ collection: SkillCollection) throws {
        let title = collection.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { throw AtlasError("Give the collection a name.") }
        var list = try loadCollections()
        guard let index = list.collections.firstIndex(where: { $0.id == collection.id }) else {
            throw AtlasError("This collection no longer exists.")
        }
        var updated = collection
        updated.name = title
        updated.items = Self.unique(collection.items)
        updated.modifiedAt = Date().wholeSeconds
        list.collections[index] = updated
        try PortableJSON.write(list, to: collectionsFile)
    }

    public func deleteCollection(_ id: UUID) throws {
        var list = try loadCollections()
        list.collections.removeAll { $0.id == id }
        try PortableJSON.write(list, to: collectionsFile)
    }

    private static func unique(_ items: [SkillCollection.Item]) -> [SkillCollection.Item] {
        var seen = Set<String>()
        return items.filter { seen.insert($0.id).inserted }
    }

    /// Finds the copy on this Mac that best matches an item: same fingerprint first, then the folder
    /// it was picked from, then the same source, then the only copy with that name.
    func resolve(_ item: SkillCollection.Item, in catalog: Catalog) -> (location: SkillLocation?, notes: [String]) {
        let candidates = catalog.skills.flatMap(\.activeLocations).filter {
            $0.manifest.name.lowercased() == item.name.lowercased() && $0.scope != .cache
        }
        if let fingerprint = item.fingerprint, let exact = candidates.first(where: { $0.fingerprint == fingerprint }) {
            return (exact, [])
        }
        let changed = item.fingerprint == nil ? [] : ["This is a different version from the one saved in the collection."]
        if let path = item.sourcePath, let picked = candidates.first(where: { $0.folder.path == path }) {
            return (picked, changed)
        }
        if let provenance = item.provenance {
            if let sameSource = candidates.first(where: { $0.provenance == provenance }) { return (sameSource, changed) }
            return (nil, [])
        }
        guard let only = candidates.first else { return (nil, []) }
        let comparison = PackageComparisonSummary(candidates.lazy.map(\.fingerprint))
        if comparison.differs { return (nil, ["Several different copies of “\(item.name)” exist. Pick one for the collection."]) }
        if comparison.isIncomplete { return (nil, ["Atlas couldn’t compare every copy of “\(item.name)”. Check the files and pick a copy."]) }
        return (only, changed)
    }

    /// What applying a collection would install where, for the given agents and project (nil for
    /// personal folders). Uses the fewest install folders that cover the agents. Writes nothing.
    public func planCollection(_ collection: SkillCollection, agents: Set<Agent>, project: URL?, catalog: Catalog) -> InstallPlan {
        let targets = installTargets(for: agents, project: project)
        var items: [InstallPlan.Item] = []
        for entry in collection.items {
            let (location, notes) = resolve(entry, in: catalog)
            for target in targets {
                items.append(planItem(
                    name: location?.manifest.name ?? entry.name, source: location?.folder, fingerprint: location?.fingerprint,
                    agent: target.agent, project: project, origin: location.map(portableOrigin(for:)) ?? entry.name,
                    notes: notes + (target.alsoReadBy.isEmpty ? [] : ["Also read by \(target.alsoReadBy.map(\.name).joined(separator: ", "))."]),
                    unavailable: location == nil ? (notes.first ?? "Atlas can’t find a copy of “\(entry.name)” on this Mac.") : nil
                ))
            }
        }
        return InstallPlan(title: "“\(collection.name)”", items: items)
    }
}
