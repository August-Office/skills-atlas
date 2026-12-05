import Foundation

/// Where a package came from.
public enum SourceKind: String, Codable, Hashable, Sendable {
    case skillsSh = "skills.sh"
    case github
    case git
    case zip
    case local
    /// A website's `/.well-known/agent-skills/` index.
    case wellKnown = "well-known"
    case iCloud = "icloud"
    /// Installed by the `skills` CLI; read from its lock file, not from an Atlas receipt.
    case skillsCLI = "skills-cli"
}

/// Everything Atlas knows about where a package came from. Stored in install receipts, so every
/// field is optional except the kind, and new fields must stay optional to keep old receipts readable.
public struct ProvenanceRecord: Codable, Hashable, Sendable {
    public var kind: SourceKind
    /// `https://github.com/owner/repo`, a git URL with credentials removed, a ZIP file path, a folder,
    /// or a website (`https://example.com`) that publishes a discovery index.
    public var repository: String?
    /// Folder inside the repository or archive, `""` for the root.
    public var path: String?
    /// Branch or tag the person asked for, when they named one.
    public var ref: String?
    /// Commit the package was read from, when known.
    public var commit: String?
    /// Git tree SHA of the package folder, the value GitHub and the `skills` CLI compare for updates.
    public var tree: String?
    /// `version` from SKILL.md at install time.
    public var version: String?
    /// A source-specific content hash, such as the skills.sh `hash` or the CLI's `computedHash`.
    public var contentHash: String?

    public init(kind: SourceKind, repository: String? = nil, path: String? = nil, ref: String? = nil,
                commit: String? = nil, tree: String? = nil, version: String? = nil, contentHash: String? = nil) {
        self.kind = kind
        self.repository = repository
        self.path = path
        self.ref = ref
        self.commit = commit
        self.tree = tree
        self.version = version
        self.contentHash = contentHash
    }

    /// The GitHub repository, when the package came from one.
    public var github: GitHubReference? {
        guard kind == .github || kind == .skillsCLI || kind == .skillsSh, let repository,
              let base = GitHubReference(repository) else { return nil }
        return GitHubReference(owner: base.owner, repo: base.repo, ref: ref, path: path ?? "")
    }
}

/// How to fetch a remote skill again.
public enum RemoteOrigin: Sendable {
    case github(GitHubReference)
    case git(url: String, path: String)
    case zip(file: URL, path: String)
    case local(URL)
    case wellKnown(WellKnownArtifact)
}

/// A skill offered by a source, before anything is installed.
public struct RemoteSkill: Identifiable, Sendable {
    public var id: String
    public var name: String
    public var description: String?
    public var author: String?
    /// The repository page or git URL.
    public var repository: String?
    public var license: String?
    public var version: String?
    /// Date of the last commit that touched the skill folder, when the source can tell.
    public var lastUpdated: Date?
    /// skills.sh install count. Only skills.sh reports popularity.
    public var installs: Int?
    /// The manifest's `compatibility` field, verbatim. Nil means unknown: Atlas never guesses.
    public var compatibility: String?
    public var origin: RemoteOrigin
    public var provenance: ProvenanceRecord

    /// `github.com/owner/repo`, or a website's host, when known. Matches `SkillLocation.provenance`.
    public var provenanceKey: String? {
        if case .wellKnown(let artifact) = origin { return Provenance.key(origin: artifact.origin, scope: .personal) }
        return provenance.github?.provenanceKey
    }

    mutating func apply(_ manifest: SkillManifest) {
        name = manifest.name
        description = manifest.description.isEmpty ? description : manifest.description
        author = manifest.author ?? author
        license = manifest.metadata["license"] ?? license
        version = manifest.version ?? version
        compatibility = manifest.metadata["compatibility"] ?? compatibility
        provenance.version = manifest.version
    }
}

public enum RemoteInstallStatus: Sendable {
    case notInstalled
    /// Copies with this name from the same source.
    case installed([SkillLocation])
    /// Copies with this name whose source is different or unknown. They may or may not be the same skill.
    case sameNameOnly([SkillLocation])

    public var isInstalled: Bool { if case .installed = self { true } else { false } }
}

extension RemoteSkill {
    /// Matches against a scanned catalog by provenance key and name.
    public func installStatus(in skills: [Skill]) -> RemoteInstallStatus {
        let named = skills.flatMap(\.locations).filter {
            $0.scope != .cache && $0.manifest.name.lowercased() == name.lowercased()
        }
        guard !named.isEmpty else { return .notInstalled }
        if let key = provenanceKey {
            let same = named.filter { $0.provenance == key }
            if !same.isEmpty { return .installed(same) }
        }
        return .sameNameOnly(named)
    }
}

/// The result of listing a source.
public struct RemoteListing: Sendable {
    public var skills: [RemoteSkill]
    /// Things the person should know, such as a truncated listing or skipped entries.
    public var warnings: [String]
    /// Commit or tree the listing was read from, when known.
    public var revision: String?
    /// The name a skills.sh pack gives itself, when its index has one.
    public var title: String? = nil
}

/// A place skills come from. Listing and staging only happen when the person asks.
public protocol SkillSource: Sendable {
    var displayName: String { get }
    func list() async throws -> RemoteListing
    /// Downloads one skill into a private temporary folder, validates it and returns it for review.
    func stage(_ skill: RemoteSkill) async throws -> StagedPackage
}
