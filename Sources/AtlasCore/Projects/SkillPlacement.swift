import Darwin
import Foundation

/// A different copy already sits where Atlas would install. Nothing was changed.
public struct SkillConflictError: LocalizedError, Sendable {
    public let name: String
    public let destination: URL
    public let existingFingerprint: String?
    public let incomingFingerprint: String?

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

enum ReplacePolicy {
    case never
    /// Replace after a backup, but only if the existing copy still has this fingerprint (nil: any).
    case replace(expectedExisting: String?)
}

extension Library {
    /// The receipt origin to record when copying `location`: its published source when known, else
    /// its folder, so provenance survives copies between projects.
    func portableOrigin(for location: SkillLocation) -> String {
        if let origin = location.origin, let url = URL(string: origin), url.scheme == "https" { return origin }
        return location.folder.path
    }

    /// Copies a skill into another scope through the install pipeline. An identical copy already at
    /// the destination is a no-op; a different one throws `SkillConflictError` unless
    /// `replaceExisting` is true, in which case it is first backed up with the other package versions.
    @discardableResult
    public func copySkill(_ location: SkillLocation, to agent: Agent, project: URL?,
                          replaceExisting: Bool = false) throws -> CopyOutcome {
        try place(
            source: location.folder, fingerprint: location.fingerprint, agent: agent, project: project,
            origin: portableOrigin(for: location),
            policy: replaceExisting ? .replace(expectedExisting: nil) : .never,
            reason: "Replaced by a copy from \(abbreviate(location.folder.path))"
        )
    }

    func place(source: URL, fingerprint: String?, agent: Agent, project: URL?, origin: String,
               policy: ReplacePolicy, reason: String) throws -> CopyOutcome {
        let resolved = source.resolvingSymlinksInPath().standardizedFileURL
        let manifest = try inspect(folder: resolved)
        let incoming = try fingerprint ?? PackageScanner.inventory(of: resolved).fingerprint
        let target = destination(for: manifest.name, agent: agent, project: project).standardizedFileURL
        let stage: (URL) throws -> Void = { staging in
            try FileManager.default.copyItem(at: resolved, to: staging)
            try PackageScanner.removeExcludedEntries(in: staging)
        }
        guard exists(target) else {
            _ = try install(manifest: manifest, agent: agent, project: project, origin: origin, source: resolved,
                            reviewedFingerprint: incoming, stage: stage)
            return .installed(target)
        }
        if target.resolvingSymlinksInPath().path == resolved.path { return .alreadyPresent(target) }
        guard !isSymbolicLink(target) else {
            throw AtlasError("\(abbreviate(target.path)) is a link. Remove or replace it in Finder first.")
        }
        let existing = try PackageScanner.inventory(of: target).fingerprint
        if let existing, existing == incoming { return .alreadyPresent(target) }
        guard case .replace(let expected) = policy else {
            throw SkillConflictError(name: manifest.name, destination: target, existingFingerprint: existing, incomingFingerprint: incoming)
        }
        if let expected, expected != existing {
            throw AtlasError("The copy at \(abbreviate(target.path)) changed after you reviewed it. Review it again.")
        }

        guard let existing else {
            throw AtlasError("Atlas can’t fingerprint the copy at \(abbreviate(target.path)), so it won’t replace it without a backup.")
        }
        let saved = try backups.save(target, name: manifest.name, fingerprint: existing, reason: .overwrite, pinned: false,
                                     receipt: nil, version: manifest.version)
        backups.prune(.standard, keeping: [saved.id])
        let backup = saved.packageFolder
        let replacedIdentity = FileIdentity(target)
        let aside = target.deletingLastPathComponent().appending(path: ".atlas-replaced-\(UUID().uuidString)", directoryHint: .isDirectory)
        guard renamex_np(target.path, aside.path, UInt32(RENAME_EXCL)) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        do {
            _ = try install(manifest: manifest, agent: agent, project: project, origin: origin, source: resolved,
                            reviewedFingerprint: incoming, stage: stage)
        } catch {
            if renamex_np(aside.path, target.path, UInt32(RENAME_EXCL)) != 0 {
                throw AtlasError("\(error.localizedDescription) The previous copy is at \(aside.path) and in \(abbreviate(backup.path)).")
            }
            throw error
        }
        try? FileManager.default.removeItem(at: aside)
        // Links to the replaced copy now lead to the new one, so they carry its receipt.
        if var history = try? loadHistory(), let seen = history.locations[target.appending(path: "SKILL.md").path] {
            if syncLinkedReceipts(to: target, replacing: replacedIdentity, identity: seen.identity, installation: seen.installation, history: &history) {
                try? saveHistory(history)
            }
        }
        return .replaced(target, backup: backup)
    }

    /// Builds one plan item for installing `source` for `agent` in `project`, checking what's at
    /// the destination now.
    func planItem(name: String, source: URL?, fingerprint: String?, agent: Agent, project: URL?,
                  origin: String, notes: [String] = [], unavailable: String? = nil) -> InstallPlan.Item {
        let target = destination(for: name, agent: agent, project: project).standardizedFileURL
        func item(_ action: InstallPlan.Action) -> InstallPlan.Item {
            InstallPlan.Item(name: name, agent: agent, project: project, destination: target, source: source,
                             sourceFingerprint: fingerprint, origin: origin, action: action, notes: notes)
        }
        if let unavailable { return item(.unavailable(unavailable)) }
        guard source != nil else { return item(.unavailable("Atlas can’t find a copy of “\(name)” on this Mac.")) }
        if let project, !exists(project) { return item(.unavailable("The project folder is missing.")) }
        guard exists(target) else { return item(.install) }
        if isSymbolicLink(target) { return item(.unavailable("\(abbreviate(target.path)) is a link. Remove it in Finder first.")) }
        let existing = try? PackageScanner.inventory(of: target).fingerprint
        if let existing, existing == fingerprint { return item(.alreadyPresent) }
        let key = target.appending(path: "SKILL.md").path
        let receipt = (try? loadHistory())?.locations[key]?.installation?.fingerprint
        let modified = receipt.map { $0 != existing } ?? true
        return item(.conflict(existingFingerprint: existing, existingIsModified: modified))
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
                guard let source = item.source, let agent = item.agent else {
                    results.append((item, .failed("Nothing to install.")))
                    continue
                }
                var policy = ReplacePolicy.never
                if case .conflict(let existing, _) = item.action { policy = .replace(expectedExisting: existing) }
                do {
                    switch try place(source: source, fingerprint: item.sourceFingerprint, agent: agent, project: item.project,
                                     origin: item.origin, policy: policy, reason: "Replaced while applying \(plan.title)") {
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
