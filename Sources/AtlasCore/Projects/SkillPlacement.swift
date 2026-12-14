import Foundation

/// A different copy already sits where Atlas would install. Nothing was changed.
public struct SkillConflictError: LocalizedError, Sendable {
    public let name: String
    public let destination: URL
    public let existingFingerprint: String?
    public let incomingFingerprint: String?
    let existingIdentity: FileIdentity

    public var errorDescription: String? {
        "A different copy of “\(name)” already exists at \(abbreviate(destination.path)). Choose Replace to back it up and replace it."
    }
}

public enum CopyOutcome: Equatable, Sendable {
    case installed(URL)
    /// An identical copy was already there. Nothing changed.
    case alreadyPresent(URL)
    /// The previous copy was backed up to `backup`, then replaced.
    case replaced(URL, backup: URL)

    public var destination: URL {
        switch self {
        case .installed(let url), .alreadyPresent(let url), .replaced(let url, _): url
        }
    }
}

/// A reviewable list of installs. Collections, collection imports and backup restores all produce
/// one; nothing is written until the person passes it to `execute(_:replacing:)`.
public struct InstallPlan: Sendable {
    public enum Action: Equatable, Sendable {
        case install
        /// An identical copy is already at the destination.
        case alreadyPresent
        /// A different copy is at the destination. It's replaced only if the person picks this item.
        case conflict(existingFingerprint: String?, existingIsModified: Bool)
        /// Atlas can't do this item, with the reason.
        case unavailable(String)
    }

    public struct Item: Identifiable, Sendable {
        public var id: String { "\(name)|\(destination?.path ?? "?")|\(agent?.rawValue ?? "")" }
        public let name: String
        public let agent: Agent?
        public let project: URL?
        public let destination: URL?
        /// The folder Atlas copies from. Preview it with `inventory(folder:)`.
        public let source: URL?
        public let sourceFingerprint: String?
        /// Recorded in the install receipt as where the copy came from.
        public let origin: String
        public let action: Action
        let existingIdentity: FileIdentity?
        /// Things the person should know, such as "the version differs from the one in the collection".
        public let notes: [String]
    }

    public let title: String
    public let items: [Item]

    public var installs: [Item] { items.filter { $0.action == .install } }
    public var conflicts: [Item] { items.filter { if case .conflict = $0.action { true } else { false } } }
    public var unavailable: [Item] { items.filter { if case .unavailable = $0.action { true } else { false } } }
}

public struct PlanReport: Sendable {
    public enum Result: Equatable, Sendable {
        case installed
        case replaced(backup: URL)
        case skipped(String)
        case failed(String)
    }

    public let results: [(item: InstallPlan.Item, result: Result)]

    public var installedCount: Int {
        results.filter { if case .installed = $0.result { true } else if case .replaced = $0.result { true } else { false } }.count
    }
    public var failures: [(item: InstallPlan.Item, message: String)] {
        results.compactMap { if case .failed(let message) = $0.result { ($0.item, message) } else { nil } }
    }
}

extension Library {
    /// The receipt origin to record when copying `location`: its published source when known, else
    /// its folder, so provenance survives copies between projects.
    func portableOrigin(for location: SkillLocation) -> String {
        if let origin = location.origin, let url = URL(string: origin), url.scheme == "https" { return origin }
        return location.folder.path
    }

    /// Pass the conflict shown in the review to authorize that particular replacement.
    @discardableResult
    public func copySkill(_ location: SkillLocation, to agent: Agent, project: URL?,
                          replacing conflict: SkillConflictError? = nil) throws -> CopyOutcome {
        let target = destination(for: location.manifest.name, agent: agent, project: project).standardizedFileURL
        if let conflict {
            guard conflict.destination == target, conflict.incomingFingerprint == location.fingerprint,
                  conflict.existingFingerprint != nil else {
                throw AtlasError("The copy selection changed. Review it again.")
            }
        }
        return try place(source: location.folder, fingerprint: location.fingerprint, agent: agent, project: project,
                         destination: target, origin: portableOrigin(for: location),
                         replacing: conflict?.existingFingerprint, reviewedIdentity: conflict?.existingIdentity)
    }

    private func place(source: URL, fingerprint: String?, agent: Agent, project: URL?, destination reviewed: URL,
                       origin: String, replacing expected: String?, reviewedIdentity: FileIdentity?) throws -> CopyOutcome {
        let resolved = source.resolvingSymlinksInPath().standardizedFileURL
        let manifest = try inspect(folder: resolved)
        let target = try checkedDestination(for: manifest, agent: agent, project: project, source: resolved)
        guard target == reviewed, let incoming = fingerprint,
              try PackageScanner.inventory(of: resolved).fingerprint == incoming else {
            throw AtlasError("The source or destination changed. Refresh the library and review the copy again.")
        }
        let stage: (URL) throws -> Void = { staging in
            try FileManager.default.copyItem(at: resolved, to: staging)
            try PackageScanner.removeExcludedEntries(in: staging)
        }
        guard exists(target) else {
            guard expected == nil else { throw AtlasError("The reviewed copy is gone. Review the destination again.") }
            _ = try install(manifest: manifest, agent: agent, project: project, origin: origin, source: resolved,
                            reviewedFingerprint: incoming, stage: stage)
            return .installed(target)
        }
        let physicalTarget = target.resolvingSymlinksInPath().path
        if physicalTarget == resolved.path { return .alreadyPresent(target) }
        guard !resolved.path.hasPrefix(physicalTarget + "/") else {
            throw AtlasError("The destination contains the source skill. Choose a different destination.")
        }
        guard !isSymbolicLink(target) else {
            throw AtlasError("\(abbreviate(target.path)) is a link. Remove or replace it in Finder first.")
        }
        guard let identity = FileIdentity(target) else { throw AtlasError("Couldn’t verify the destination folder.") }
        let inventory = try PackageScanner.inventory(of: target)
        guard let existing = inventory.fingerprint else {
            throw AtlasError("Atlas couldn’t compare the destination. Check its files before trying again.")
        }
        if existing == incoming { return .alreadyPresent(target) }
        try inventory.validateReplacementTarget()
        guard let expected else {
            throw SkillConflictError(name: manifest.name, destination: target, existingFingerprint: existing, incomingFingerprint: incoming,
                                     existingIdentity: identity)
        }
        guard expected == existing, reviewedIdentity == identity else {
            throw AtlasError("The copy at \(abbreviate(target.path)) changed after you reviewed it. Review it again.")
        }
        try validatePackage(resolved)
        var history = try loadHistory()
        let previous = receipt(forFolder: target, history: history)
        let saved = try backups.save(target, name: manifest.name, fingerprint: existing, reason: .overwrite,
                                     pinned: previous?.fingerprint.map { $0 != existing } ?? false,
                                     receipt: previous, version: try? inspect(folder: target).version,
                                     lock: cliLockSnapshot(for: target))
        let now = Date()
        let installation = Installation(date: now, source: origin, fingerprint: incoming)
        try replacePackage(at: target, with: resolved, expectedNew: incoming, expectedOld: existing,
                           installation: installation, firstSeen: now, history: &history, expectedOldIdentity: identity)
        backups.prune(.standard, keeping: [saved.id])
        return .replaced(target, backup: saved.packageFolder)
    }

    /// Builds one plan item for installing `source` for `agent` in `project`, checking what's at
    /// the destination now.
    func planItem(name: String, source: URL?, fingerprint: String?, agent: Agent, project: URL?,
                  origin: String, notes: [String] = [], unavailable: String? = nil) -> InstallPlan.Item {
        let target = destination(for: name, agent: agent, project: project).standardizedFileURL
        func item(_ action: InstallPlan.Action, identity: FileIdentity? = nil) -> InstallPlan.Item {
            InstallPlan.Item(name: name, agent: agent, project: project, destination: target, source: source,
                             sourceFingerprint: fingerprint, origin: origin, action: action, existingIdentity: identity, notes: notes)
        }
        if let unavailable { return item(.unavailable(unavailable)) }
        guard source != nil else { return item(.unavailable("Atlas can’t find a copy of “\(name)” on this Mac.")) }
        guard fingerprint != nil else { return item(.unavailable("Atlas couldn’t compare the source. Refresh and review it again.")) }
        if let project, !exists(project) { return item(.unavailable("The project folder is missing.")) }
        guard exists(target) else { return item(.install) }
        if isSymbolicLink(target) { return item(.unavailable("\(abbreviate(target.path)) is a link. Remove it in Finder first.")) }
        guard let identity = FileIdentity(target), let inventory = try? PackageScanner.inventory(of: target),
              let existing = inventory.fingerprint else {
            return item(.unavailable("Atlas couldn’t compare the destination. Check its files before trying again."))
        }
        if existing == fingerprint { return item(.alreadyPresent) }
        guard !inventory.hasUnrestorableContents else {
            return item(.unavailable("The destination contains Git metadata, links or special files Atlas can’t restore. Move it aside first."))
        }
        let receipt = receipt(forFolder: target, history: try? loadHistory())?.fingerprint
        let modified = receipt.map { $0 != existing } ?? true
        return item(.conflict(existingFingerprint: existing, existingIsModified: modified), identity: identity)
    }

    /// Runs a reviewed plan. Items marked `.install` are installed; conflicts are replaced (after a
    /// backup) only when their id is in `replacing`, and only if the existing copy is unchanged since
    /// the plan was made. Each item is its own transaction; one failure doesn't stop the rest.
    public func execute(_ plan: InstallPlan, replacing: Set<String> = []) -> PlanReport {
        var results: [(item: InstallPlan.Item, result: PlanReport.Result)] = []
        for item in plan.items {
            let result: PlanReport.Result
            switch item.action {
            case .alreadyPresent:
                result = .skipped("Already installed.")
            case .unavailable(let reason):
                result = .skipped(reason)
            case .conflict where !replacing.contains(item.id):
                result = .skipped("Kept the existing copy.")
            case .install, .conflict:
                guard let source = item.source, let agent = item.agent, let target = item.destination else {
                    results.append((item, .failed("Nothing to install.")))
                    continue
                }
                var expected: String?
                if case .conflict(let existing, _) = item.action { expected = existing }
                do {
                    switch try place(source: source, fingerprint: item.sourceFingerprint, agent: agent, project: item.project,
                                     destination: target, origin: item.origin, replacing: expected,
                                     reviewedIdentity: item.existingIdentity) {
                    case .installed: result = .installed
                    case .alreadyPresent: result = .skipped("Already installed.")
                    case .replaced(_, let backup): result = .replaced(backup: backup)
                    }
                } catch {
                    result = .failed(error.localizedDescription)
                }
            }
            results.append((item, result))
        }
        return PlanReport(results: results)
    }
}
