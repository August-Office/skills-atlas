import Foundation

/// A downloaded or extracted package waiting for review, in a private temporary folder.
///
/// Atlas never installs straight from the network. Each source writes into a staging folder, then
/// this type validates it exactly like a local folder: the same `PackageInventory` the review UI
/// shows, the same limits, no links or special files, and a fingerprint that the install checks
/// again before publishing. Nothing inside is ever executed.
///
/// The temporary folder is removed by `discard()` or when the last reference goes away.
public final class StagedPackage: Sendable {
    /// The package folder. Read it for review; don't modify it.
    public let folder: URL
    public let manifest: SkillManifest
    public let instructions: SkillInstructions
    /// What the review UI shows and what install copies.
    public let inventory: PackageInventory
    public let provenance: ProvenanceRecord
    /// The origin string stored in the receipt. `Provenance.key` reads identity from it.
    public let origin: String
    public let remote: RemoteSkill?
    private let root: URL

    /// `fingerprint` is never nil: staging refuses packages Atlas can't fingerprint.
    public var fingerprint: String { inventory.fingerprint! }

    init(root: URL, folder: URL, provenance: ProvenanceRecord, origin: String, remote: RemoteSkill?) throws {
        self.root = root
        self.folder = folder
        try PackageScanner.removeExcludedEntries(in: folder)
        let inventory = try PackageScanner.inventory(of: folder)
        if let limit = inventory.limitMessage { throw AtlasError(limit + " Atlas installs packages within these limits only.") }
        if let blocked = inventory.blockingEntries.first {
            throw AtlasError("“\(blocked.path)” is a \(blocked.kind == .symlink ? "link" : "special file"). Atlas installs regular files and folders only.")
        }
        guard inventory.fingerprint != nil else { throw AtlasError("Atlas couldn’t fingerprint this package.") }
        let file = folder.appending(path: "SKILL.md")
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: file.path),
              attributes[.type] as? FileAttributeType == .typeRegular,
              let size = attributes[.size] as? NSNumber, size.intValue <= PackageFileReader.manifestLimit
        else { throw AtlasError("The package needs a SKILL.md file under 2 MB at its top level.") }
        let data = try Data(contentsOf: file)
        let manifest = try SkillManifest.read(data, fallback: folder.lastPathComponent)
        self.manifest = manifest
        instructions = try SkillInstructions.read(data)
        self.inventory = inventory
        var provenance = provenance
        provenance.version = manifest.version
        self.provenance = provenance
        self.origin = origin
        var remote = remote
        remote?.apply(manifest)
        self.remote = remote
    }

    deinit { try? FileManager.default.removeItem(at: root) }

    public func discard() { try? FileManager.default.removeItem(at: root) }

    /// Creates a private staging root, lets `populate` write the package into `<root>/package`, then
    /// validates it. On any failure the folder is removed.
    static func make(
        provenance: ProvenanceRecord, origin: String, remote: RemoteSkill?,
        populate: (URL) async throws -> Void
    ) async throws -> StagedPackage {
        let root = try makePrivateDirectory(prefix: "stage")
        let folder = root.appending(path: "package", directoryHint: .isDirectory)
        do {
            try await populate(folder)
            return try StagedPackage(root: root, folder: folder, provenance: provenance, origin: origin, remote: remote)
        } catch {
            try? FileManager.default.removeItem(at: root)
            throw error
        }
    }
}

/// Runs `work` on up to `width` items at once and hands each result to `each` as it arrives, on the
/// calling task, so `each` can write files without locking. Order isn't kept.
func forEachConcurrently<Item: Sendable, Output: Sendable>(
    _ items: [Item], width: Int = 6, _ work: @escaping @Sendable (Item) async throws -> Output,
    each: (Item, Output) throws -> Void
) async throws {
    try await withThrowingTaskGroup(of: (Item, Output).self) { group in
        var pending = items[...]
        func addNext() {
            guard let item = pending.popFirst() else { return }
            group.addTask { (item, try await work(item)) }
        }
        for _ in 0..<width { addNext() }
        while let (item, output) = try await group.next() {
            try each(item, output)
            addNext()
        }
    }
}

/// A new folder only this user can read, under the temporary directory.
func makePrivateDirectory(prefix: String) throws -> URL {
    let base = FileManager.default.temporaryDirectory.appending(path: "SkillsAtlas", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    let url = base.appending(path: "\(prefix)-\(UUID().uuidString)", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    return url.resolvingSymlinksInPath()
}

/// Writes one untrusted file below `root`, refusing anything that would leave it.
func writeContained(_ data: Data, path: String, under root: URL, executable: Bool = false) throws {
    guard let clean = GitHubReference.normalizedPath(path), !clean.isEmpty else {
        throw AtlasError("The package contains an invalid path: \(path)")
    }
    let target = root.appending(path: clean, directoryHint: .notDirectory).standardizedFileURL
    guard target.path.hasPrefix(root.standardizedFileURL.path + "/") else {
        throw AtlasError("The package contains a path outside its folder: \(path)")
    }
    try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
    try data.write(to: target, options: .withoutOverwriting)
    if executable {
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: target.path)
    }
}
