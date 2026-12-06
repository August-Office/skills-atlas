import Foundation

/// A copy installed from a website's `/.well-known/agent-skills` index that Atlas can check for updates.
public struct WellKnownUpdateCandidate: Identifiable, Sendable, Equatable {
    public var id: String { location.id }
    public let location: SkillLocation
    /// The index link or site address to ask, such as `https://example.com`.
    public let address: String
    /// The name the site publishes the skill under. It differs from the folder name after `--rename`.
    public let sourceName: String
    /// `sha256:<hex>`: what the site's index listed when the copy was installed.
    public let recordedDigest: String
    public let installedFingerprint: String?
    public let lockEntry: SkillsCLILockEntry?

    /// The site's host (with its port, or a skills.sh pack's path), as shown next to the skill.
    public var siteName: String {
        (try? WellKnownSource(address: address))?.displayName ?? address
    }
}

/// A reviewed website update: the staged new version, what changes, and whether local edits are at stake.
/// Applied by `Library.applyUpdate`, like a GitHub update.
public struct WellKnownUpdatePlan: Sendable {
    public let status: WellKnownUpdateStatus
    public let staged: StagedPackage
    public let difference: PackageDifference
    public let localFingerprint: String
    public let localModifications: LocalModificationState

    public var location: SkillLocation { status.candidate.location }
    /// True when applying needs `.overwriteLocalChanges` or `.keepBoth`.
    public var requiresDecision: Bool { localModifications != .unmodified }
    public var decisionPreservingLocalChanges: UpdateDecision { requiresDecision ? .keepBoth : .update }
}

public struct WellKnownUpdateStatus: Identifiable, Sendable {
    public enum State: Sendable, Hashable {
        case upToDate
        case updateAvailable
        /// The site's index no longer lists this skill.
        case notFound
        case failed(String)
    }

    public var id: String { candidate.id }
    public let candidate: WellKnownUpdateCandidate
    public let state: State
    /// The digest the site lists now.
    public let remoteDigest: String?
    public let localModifications: LocalModificationState

    /// What Update All Without Local Changes installs: a newer version for a copy known to be unedited.
    public var isUpdateWithoutLocalChanges: Bool { state == .updateAvailable && localModifications == .unmodified }
}

extension Library {
    /// Copies installed from a website that Atlas can check: those with a receipt from a website
    /// install, and copies the `skills` CLI installed from a website (`wellKnownDigest` in its lock).
    /// A receipt wins over a lock entry for the same folder, as it does for GitHub copies.
    public func wellKnownUpdateCandidates(in skills: [Skill], project: URL? = nil) -> [WellKnownUpdateCandidate] {
        let history = try? loadHistory()
        let locks = skillsCLIEntries(project: project)
        let locksByFolder = Dictionary(locks.map { ($0.folder.resolvingSymlinksInPath().standardizedFileURL.path, $0) },
                                       uniquingKeysWith: { _, project in project })
        var seenFolders = Set<String>()
        var candidates: [WellKnownUpdateCandidate] = []
        for location in skills.flatMap(\.locations) where [.personal, .project].contains(location.scope) {
            let resolved = location.resolvedFolder.standardizedFileURL.path
            guard !location.linked, seenFolders.insert(resolved).inserted else { continue }
            let receipt = receipt(for: location, history: history)
            if let provenance = receipt?.provenance, provenance.kind == .wellKnown {
                guard let digest = provenance.contentHash, WellKnownSource.isDigest(digest), let name = provenance.path,
                      let address = Self.wellKnownAddress(origin: receipt?.source, site: provenance.repository)
                else { continue }
                candidates.append(WellKnownUpdateCandidate(location: location, address: address, sourceName: name,
                                                           recordedDigest: digest, installedFingerprint: receipt?.fingerprint,
                                                           lockEntry: nil))
            } else if receipt == nil || receipt?.provenance == nil, let lock = locksByFolder[resolved],
                      lock.sourceType == "well-known", let digest = lock.wellKnownDigest, WellKnownSource.isDigest(digest),
                      let address = lock.sourceBaseURL ?? (lock.scope == .project ? lock.sourceURL : nil),
                      WellKnownSource.url(address) != nil {
                // The CLI only checks entries that have both a site and a digest, and so does Atlas.
                candidates.append(WellKnownUpdateCandidate(location: location, address: address, sourceName: lock.upstreamName,
                                                           recordedDigest: digest, installedFingerprint: nil, lockEntry: lock))
            }
        }
        return candidates
    }

    /// The index an install asked for (the receipt's origin without its `#name`), else the site itself.
    /// Nil when neither is a website address: a skills.sh pack skill whose pointer names its GitHub
    /// repository records that repository instead, and is checked against GitHub like other copies from it.
    static func wellKnownAddress(origin: String?, site: String?) -> String? {
        if let origin, var parts = URLComponents(string: origin), parts.fragment != nil || parts.path.contains("/.well-known/") {
            parts.fragment = nil
            if let text = parts.url?.absoluteString, WellKnownSource.matches(text) { return text }
        }
        return site.flatMap { WellKnownSource.matches($0) ? $0 : nil }
    }
}

/// Checks website-installed copies for updates by comparing the digest the site's index lists with the
/// one recorded at install. Costs one request per site, however many skills come from it, with the
/// index size limit and the transport's timeouts. Nothing is downloaded or changed.
public struct WellKnownUpdateChecker: Sendable {
    let transport: any HTTPTransport

    public init(transport: any HTTPTransport = WellKnownSource.sharedTransport) { self.transport = transport }

    public func check(
        _ candidates: [WellKnownUpdateCandidate],
        didCheck: @Sendable ([WellKnownUpdateStatus]) async -> Void = { _ in }
    ) async -> [WellKnownUpdateStatus] {
        let sites = Dictionary(grouping: candidates, by: \.address)
        var results: [String: WellKnownUpdateStatus] = [:]
        for address in sites.keys.sorted() {
            let members = sites[address]!
            let batch: [WellKnownUpdateStatus]
            do {
                let listing = try await WellKnownSource(address: address, transport: transport).list()
                batch = members.map { status($0, listing: listing) }
            } catch {
                batch = members.map { status($0, .failed(error.localizedDescription), remote: nil) }
            }
            for result in batch { results[result.id] = result }
            await didCheck(batch)
        }
        return candidates.compactMap { results[$0.id] }
    }

    private func status(_ candidate: WellKnownUpdateCandidate, listing: RemoteListing) -> WellKnownUpdateStatus {
        let match = listing.skills.first { $0.name == candidate.sourceName }
        guard let match, case .wellKnown(let artifact) = match.origin else {
            return status(candidate, .notFound, remote: nil)
        }
        guard let remote = artifact.digest else {
            return status(candidate, .failed("This site lists no checksums (it uses the older index format), so Atlas can’t check it."),
                          remote: nil)
        }
        return status(candidate, remote == candidate.recordedDigest ? .upToDate : .updateAvailable, remote: remote)
    }

    private func status(_ candidate: WellKnownUpdateCandidate, _ state: WellKnownUpdateStatus.State, remote: String?) -> WellKnownUpdateStatus {
        WellKnownUpdateStatus(candidate: candidate, state: state, remoteDigest: remote, localModifications: Self.localModifications(candidate))
    }

    /// An Atlas receipt's fingerprint, or the project lock's `computedHash`. The global lock records
    /// no hash of the installed files for a website skill, so that state is unknown.
    static func localModifications(_ candidate: WellKnownUpdateCandidate, fingerprint: String? = nil) -> LocalModificationState {
        if let installed = candidate.installedFingerprint, let current = fingerprint ?? candidate.location.fingerprint {
            return installed == current ? .unmodified : .modified
        }
        if let recorded = candidate.lockEntry?.computedHash, !recorded.isEmpty,
           let local = try? SkillsCLILock.computedHash(of: candidate.location.folder) {
            return recorded == local ? .unmodified : .modified
        }
        return .unknown
    }
}

extension WellKnownUpdateChecker {
    /// Downloads the new version and compares it with the current copy. The download must match the
    /// digest the site's index lists, or `WellKnownSource` refuses it.
    public func plan(_ status: WellKnownUpdateStatus) async throws -> WellKnownUpdatePlan {
        let candidate = status.candidate
        guard status.state == .updateAvailable || status.state == .upToDate else {
            throw AtlasError("There’s no newer version to download.")
        }
        let source = try WellKnownSource(address: candidate.address, transport: transport)
        let listing = try await source.list()
        guard let skill = listing.skills.first(where: { $0.name == candidate.sourceName }),
              case .wellKnown(let artifact) = skill.origin else {
            throw AtlasError("\(source.displayName) no longer lists “\(candidate.sourceName)”.")
        }
        guard artifact.digest != nil else {
            throw AtlasError("\(source.displayName) lists no checksums (it uses the older index format), so Atlas can’t check it.")
        }
        let staged = try await source.stage(skill)
        let inventory = try PackageScanner.inventory(of: candidate.location.folder)
        guard let fingerprint = inventory.fingerprint else { throw AtlasError("Atlas can’t fingerprint the current copy.") }
        try inventory.validateReplacementTarget()
        let difference = try PackageComparison.compare(old: candidate.location.folder, new: staged.folder)
        return WellKnownUpdatePlan(status: status, staged: staged, difference: difference, localFingerprint: fingerprint,
                                   localModifications: Self.localModifications(candidate, fingerprint: fingerprint))
    }
}

extension WellKnownSource {
    /// `sha256: and 64 lowercase hex digits, the form the discovery index uses.
    static func isDigest(_ text: String) -> Bool { text.wholeMatch(of: /sha256:[0-9a-f]{64}/) != nil }
}
