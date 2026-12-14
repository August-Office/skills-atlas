import CryptoKit
import Foundation

/// Inputs from other subsystems that health checks can't work out on their own.
public struct HealthContext: Sendable {
    /// Skill IDs the updates subsystem knows have a newer version upstream.
    public var outdatedSkillIDs: Set<String>
    /// `HealthItem.reviewKey` values the person marked as reviewed. A key changes when the content
    /// behind its item does, so a skill that changes after review is checked again.
    public var reviewedKeys: Set<String>

    /// Provenance keys whose noncritical security findings go to Reviewed.
    public var trustedSources: Set<String>

    /// The agents on this Mac. Only they can be confused by copies that differ. Empty counts every agent.
    public var installedAgents: Set<Agent>

    public init(outdatedSkillIDs: Set<String> = [], reviewedKeys: Set<String> = [], trustedSources: Set<String> = [],
                installedAgents: Set<Agent> = []) {
        self.outdatedSkillIDs = outdatedSkillIDs
        self.reviewedKeys = reviewedKeys
        self.trustedSources = trustedSources
        self.installedAgents = installedAgents
    }
}

public enum HealthItemKind: String, Codable, Sendable, CaseIterable {
    case duplicatePackage
    case conflictingVersions
    case brokenLink
    case invalidManifest
    case unreadableFolder
    case oversizedPackage
    case historyProblem
    case missingMetadata
    case missingReferencedFile
    case manifestSuggestions
    case nameCollision
    case cacheOnly
    case unsupportedConfiguration
    case outdated
    case securityFindings
}

/// One entry in the Health section. It links to the skills and folders it's about.
public struct HealthItem: Identifiable, Sendable {
    /// Stable across rescans while the underlying problem stays the same.
    public let id: String
    public let kind: HealthItemKind
    public let severity: FindingSeverity
    public let title: String
    public let explanation: String
    public let suggestion: String
    /// `Skill.id` values this item is about.
    public let skillIDs: [String]
    /// Folder paths of the copies involved, or the path a scan issue points at.
    public let paths: [String]
    /// File-level detail, when the item comes from package checks.
    public let findings: [Finding]
    /// What "Mark as Reviewed" remembers: the ID plus a digest of the content the item is about,
    /// such as its findings or the fingerprints of the copies involved. `id` stays stable so the
    /// rest of the app can track an item; this changes whenever there is something new to review.
    public let reviewKey: String
    /// The source that placed this item in Reviewed, when applicable.
    public let trustedSource: String?

    init(id: String, kind: HealthItemKind, severity: FindingSeverity, title: String, explanation: String, suggestion: String,
         skillIDs: [String], paths: [String], findings: [Finding], reviewing content: [String], trustedSource: String? = nil) {
        self.id = id
        self.kind = kind
        self.severity = severity
        self.title = title
        self.explanation = explanation
        self.suggestion = suggestion
        self.skillIDs = skillIDs
        self.paths = paths
        self.findings = findings
        self.trustedSource = trustedSource
        let digest = SHA256.hash(data: Data(content.sorted().joined(separator: "\n").utf8)).hex.prefix(16)
        reviewKey = id + "|" + digest
    }

    /// One line per finding, covering everything the person saw when they reviewed it.
    static func content(of findings: [Finding]) -> [String] {
        findings.map { [$0.rule.rawValue, "\($0.severity)", $0.file ?? "", $0.line.map(String.init) ?? "", $0.evidence ?? ""].joined(separator: "|") }
    }
}

extension SkillLocation {
    /// The copy's content for a review key. A package too large to fingerprint falls back to its
    /// SKILL.md, so edits to the instructions still bring a reviewed item back.
    var reviewContent: String { folder.path + "|" + (fingerprint ?? "manifest:" + manifest.digest.hex) }
}

public struct HealthReport: Sendable {
    /// Most severe first.
    public let items: [HealthItem]
    /// Package findings for each copy, keyed by `SkillLocation.id`. The Security tab can show these
    /// without reviewing the folder again.
    public let locationFindings: [String: [Finding]]
    /// Distinct packages the report covers, and how many came from the cache.
    public let packageCount: Int
    public let cachedPackageCount: Int
    /// Manually reviewed items and findings from trusted sources, excluded from the counts.
    public var dismissed: [HealthItem] = []
    /// Warnings and notes about skills an agent built in or syncs, excluded from the counts.
    public var agentOwned: [HealthItem] = []

    public func items(of kind: HealthItemKind) -> [HealthItem] { items.filter { $0.kind == kind } }
    public var countsBySeverity: [FindingSeverity: Int] { items.reduce(into: [:]) { $0[$1.severity, default: 0] += 1 } }
}

/// Analyses of packages, keyed by fingerprint and folder name. A fingerprint covers every file and
/// execute bit, so a cached analysis stays valid for as long as the fingerprint matches.
final class HealthCache: @unchecked Sendable {
    private var values: [String: PackageAnalysis] = [:]
    private let lock = NSLock()

    static func key(fingerprint: String, folderName: String) -> String { fingerprint + "|" + folderName }

    func value(for key: String) -> PackageAnalysis? { lock.withLock { values[key] } }

    func store(_ analysis: PackageAnalysis, for key: String) { lock.withLock { values[key] = analysis } }

    /// Drops entries for packages that are no longer in the library, so memory tracks library size.
    func retain(only keys: Set<String>) { lock.withLock { values = values.filter { keys.contains($0.key) } } }

    var count: Int { lock.withLock { values.count } }
}

struct HealthAnalyzer: Sendable {
    let cache: HealthCache
    var allowNotarizationLookup = false
    var maxConcurrentPackages = min(8, max(2, ProcessInfo.processInfo.activeProcessorCount))

    private struct Job: Sendable {
        let key: String
        let cacheKey: String?
        let folder: URL
    }

    func report(for catalog: Catalog, context: HealthContext) async throws -> HealthReport {
        // One job per distinct package. Identical content in a same-named folder is analysed once.
        var jobs: [String: Job] = [:]
        var jobKey: [String: String] = [:]
        for skill in catalog.skills {
            for location in skill.activeLocations {
                let name = location.folder.lastPathComponent
                let cacheKey = location.fingerprint.map { HealthCache.key(fingerprint: $0, folderName: name) }
                let key = cacheKey ?? "path:" + location.folder.path
                jobKey[location.id] = key
                if jobs[key] == nil { jobs[key] = Job(key: key, cacheKey: cacheKey, folder: location.folder) }
            }
        }

        var analyses: [String: PackageAnalysis] = [:]
        var cached = 0
        try await withThrowingTaskGroup(of: (String, PackageAnalysis?, Bool).self) { group in
            var pending = jobs.values.sorted { $0.key < $1.key }[...]
            func addNext() {
                guard let job = pending.popFirst() else { return }
                group.addTask { [cache, allowNotarizationLookup] in
                    try Task.checkCancellation()
                    if let cacheKey = job.cacheKey, let hit = cache.value(for: cacheKey) { return (job.key, hit, true) }
                    guard let analysis = try? PackageAnalysis.analyze(
                        folder: job.folder, allowNotarizationLookup: allowNotarizationLookup
                    ) else { return (job.key, nil, false) }
                    if let fingerprint = analysis.fingerprint {
                        cache.store(analysis, for: HealthCache.key(fingerprint: fingerprint, folderName: job.folder.lastPathComponent))
                    }
                    return (job.key, analysis, false)
                }
            }
            for _ in 0..<maxConcurrentPackages { addNext() }
            while let (key, analysis, wasCached) = try await group.next() {
                if let analysis { analyses[key] = analysis }
                if wasCached { cached += 1 }
                addNext()
            }
        }
        try Task.checkCancellation()

        var items: [HealthItem] = []
        var locationFindings: [String: [Finding]] = [:]
        for skill in catalog.skills {
            items += packageItems(for: skill, analyses: analyses, jobKey: jobKey, trustedSources: context.trustedSources,
                                  locationFindings: &locationFindings)
            items += skillItems(for: skill, context: context)
        }
        items += duplicateItems(catalog)
        items += collisionItems(catalog)
        items += catalog.issues.map(issueItem)
        items.sort {
            $0.severity != $1.severity ? $0.severity > $1.severity
                : $0.kind != $1.kind ? $0.kind.rawValue < $1.kind.rawValue : $0.id < $1.id
        }
        func isReviewed(_ item: HealthItem) -> Bool {
            item.trustedSource != nil || context.reviewedKeys.contains(item.reviewKey)
        }
        // Built-in and account-synced copies belong to their agent: nobody here can fix them, so
        // what isn't critical stays out of the list and the badge.
        let agentFolders = Set(catalog.skills.flatMap(\.locations).filter { [.builtIn, .account].contains($0.scope) }.map(\.folder.path))
        func isAgentOwned(_ item: HealthItem) -> Bool {
            item.severity < .critical && !item.paths.isEmpty && item.paths.allSatisfy(agentFolders.contains)
        }
        let open = items.filter { !isReviewed($0) }
        var report = HealthReport(items: open.filter { !isAgentOwned($0) }, locationFindings: locationFindings,
                                  packageCount: jobs.count, cachedPackageCount: cached)
        report.agentOwned = open.filter(isAgentOwned)
        report.dismissed = items.filter(isReviewed)
        return report
    }

    // MARK: Package findings

    private func packageItems(for skill: Skill, analyses: [String: PackageAnalysis], jobKey: [String: String],
                              trustedSources: Set<String>, locationFindings: inout [String: [Finding]]) -> [HealthItem] {
        var items: [HealthItem] = []
        let byPackage = Dictionary(grouping: skill.activeLocations) { jobKey[$0.id] ?? $0.id }
        for (key, locations) in byPackage.sorted(by: { $0.key < $1.key }) {
            guard let analysis = analyses[key] else { continue }
            for location in locations { locationFindings[location.id] = analysis.findings }
            // Identical packages in differently named folders can have distinct manifest findings.
            let packageID = SHA256.hash(data: Data(key.utf8)).hex.prefix(16)
            var groups: [HealthItemKind: [Finding]] = [:]
            for finding in analysis.findings {
                guard let kind = Self.kind(for: finding) else { continue }
                groups[kind, default: []].append(finding)
            }
            for (kind, findings) in groups where !(kind == .manifestSuggestions && skill.isCacheOnly) {
                let id = "\(kind.rawValue)|\(skill.id)|\(packageID)"
                func append(_ findings: [Finding], in copies: [SkillLocation], suffix: String = "", source: String? = nil) {
                    guard let severity = findings.highestSeverity else { return }
                    let (title, explanation, suggestion) = Self.describe(kind, findings: findings)
                    items.append(HealthItem(id: id + suffix, kind: kind, severity: severity,
                                            title: title, explanation: explanation, suggestion: suggestion,
                                            skillIDs: [skill.id], paths: copies.map(\.folder.path), findings: findings,
                                            reviewing: HealthItem.content(of: findings) + copies.map(\.reviewContent),
                                            trustedSource: source))
                }
                guard kind == .securityFindings, locations.contains(where: { $0.provenance != nil }) else {
                    append(findings, in: locations)
                    continue
                }

                // Keep critical reviews independent of source trust. Copies with identical bytes
                // still have their own provenance, so trust applies only to the matching paths.
                let critical = findings.filter { $0.severity == .critical }
                let other = findings.filter { $0.severity < .critical }
                append(critical, in: locations)
                let bySource = Dictionary(grouping: locations, by: \.provenance)
                for (source, copies) in bySource {
                    let suffix = critical.isEmpty && bySource.count == 1 ? "" :
                        "|source:" + String(SHA256.hash(data: Data((source ?? "").utf8)).hex.prefix(16))
                    append(other, in: copies, suffix: suffix, source: source.flatMap { trustedSources.contains($0) ? $0 : nil })
                }
            }
        }
        return items
    }

    static func kind(for finding: Finding) -> HealthItemKind? {
        switch finding.rule {
        case .manifestMissingName, .manifestMissingDescription, .manifestMissingManifest:
            return .missingMetadata
        case .missingReferencedFile, .referenceOutsidePackage:
            // Bare paths in prose are often examples for the person's project, so only broken links count.
            return finding.severity >= .warning ? .missingReferencedFile : nil
        case .largePackage, .manyFiles:
            return .oversizedPackage
        case .overLimit, .unscannedFiles:
            // The scan already reports packages over the limits as a scan issue.
            return nil
        default:
            switch finding.category {
            case .manifest: return finding.severity >= .warning ? .invalidManifest : .manifestSuggestions
            case .package, .scripts, .promptInjection, .permissions:
                return .securityFindings
            case .references, .size: return nil
            }
        }
    }

    static func describe(_ kind: HealthItemKind, findings: [Finding]) -> (String, String, String) {
        let count = findings.count
        let first = findings[0]
        switch kind {
        case .missingMetadata:
            let suggestion = count == 1 ? first.suggestion : "Add a name and a description that says when to use the skill."
            return ("Missing name or description", first.explanation, suggestion)
        case .invalidManifest:
            return count == 1 ? (first.title, first.explanation, first.suggestion)
                : ("SKILL.md has \(count) problems", "SKILL.md doesn’t follow the Agent Skills format in \(count) places, so some agents may skip or misread it.", "Open the details and fix each one.")
        case .manifestSuggestions:
            let suggestion = count == 1 ? first.suggestion : "Review the suggested edits if you maintain this skill."
            return ("SKILL.md suggestions", "\(count) small thing\(count == 1 ? "" : "s") in SKILL.md could be tidied up. Agents still load the skill.", suggestion)
        case .missingReferencedFile:
            let files = findings.compactMap(\.evidence).prefix(3).map { "`\($0)`" }.joined(separator: ", ")
            return ("Missing referenced file\(count == 1 ? "" : "s")", "The instructions mention \(files)\(count > 3 ? " and more" : ""), but the package doesn’t contain \(count == 1 ? "it" : "them"). An agent following the instructions will fail at that step.", "Add the files or fix the paths in SKILL.md.")
        case .oversizedPackage:
            return (first.title, first.explanation, first.suggestion)
        case .securityFindings:
            if count == 1 { return (first.title, first.explanation, first.suggestion) }
            let counts = FindingSeverity.allCases.reversed().compactMap { severity -> String? in
                let number = findings.count { $0.severity == severity }
                return number == 0 ? nil : "\(number) \(severity.title.lowercased())"
            }.joined(separator: ", ")
            let title = first.severity == .info ? "Security notes" : "Check this skill before using it"
            return (title, "Some files match patterns worth reviewing (\(counts)).",
                    "Review each flagged file before using this copy.")
        default:
            return (first.title, first.explanation, first.suggestion)
        }
    }

    // MARK: Skill-level checks

    private func skillItems(for skill: Skill, context: HealthContext) -> [HealthItem] {
        var items: [HealthItem] = []
        let active = skill.activeLocations
        // Any change to a copy, or a copy added or removed, brings a reviewed item back.
        let copies = active.map(\.reviewContent)
        if skill.hasDifferentPackages, !skill.isCacheOnly {
            // Copies that differ matter most when one agent on this Mac sees more than one of them.
            var seenBy: [Agent: Set<String>] = [:]
            for location in skill.comparableLocations {
                guard let fingerprint = location.fingerprint else { continue }
                for agent in location.agents where context.installedAgents.isEmpty || context.installedAgents.contains(agent) {
                    seenBy[agent, default: []].insert(fingerprint)
                }
            }
            let confused = seenBy.filter { $0.value.count > 1 }.keys.sorted()
            let scopes = Set(skill.comparableLocations.map(\.scope.rawValue)).sorted().joined(separator: ", ")
            let explanation = confused.isEmpty
                ? "\(skill.versionCount) versions are installed (\(scopes)). No agent\(context.installedAgents.isEmpty ? "" : " on this Mac") reads more than one of the versions Atlas could verify."
                : "\(skill.versionCount) different versions are installed (\(scopes)). \(confused.map(\.name).prefix(4).joined(separator: ", ")) \(confused.count == 1 ? "reads" : "read") more than one, so the agent decides which version it uses."
            items.append(HealthItem(id: "conflictingVersions|\(skill.id)", kind: .conflictingVersions,
                                    severity: confused.isEmpty ? .info : .warning, title: "Different versions of this skill",
                                    explanation: explanation, suggestion: "Compare the copies and choose the version each agent should use.",
                                    skillIDs: [skill.id], paths: skill.comparableLocations.map(\.folder.path), findings: [], reviewing: copies))
        }
        if skill.isCacheOnly {
            items.append(HealthItem(id: "cacheOnly|\(skill.id)", kind: .cacheOnly, severity: .info, title: "Only in a plugin cache",
                                    explanation: "This skill is only in a plugin’s cache. Cached copies may be old, or belong to a plugin you no longer have, so agents may not use it.",
                                    suggestion: "Install the original plugin or install a copy for the agent you want to use it with.",
                                    skillIDs: [skill.id], paths: skill.locations.map(\.folder.path), findings: [],
                                    reviewing: skill.locations.map(\.reviewContent)))
        }
        let unattributed = skill.locations.filter(\.agents.isEmpty)
        if !unattributed.isEmpty {
            items.append(HealthItem(id: "unsupportedConfiguration|unread|\(skill.id)", kind: .unsupportedConfiguration, severity: .warning,
                                    title: "No agent can find this skill",
                                    explanation: "This copy is nested deeper than agents search, so no agent will load it.",
                                    suggestion: "Move the folder directly into a skills folder.",
                                    skillIDs: [skill.id], paths: unattributed.map(\.folder.path), findings: [],
                                    reviewing: unattributed.map(\.reviewContent)))
        }
        let reserved = skill.locations.filter { location in
            location.agents.contains(.claude) && [.personal, .project].contains(location.scope)
                && ["anthropic", "claude"].contains { location.manifest.name.lowercased().contains($0) }
        }
        if !reserved.isEmpty {
            items.append(HealthItem(id: "unsupportedConfiguration|reserved|\(skill.id)", kind: .unsupportedConfiguration, severity: .info,
                                    title: "Name can’t be uploaded to Claude",
                                    explanation: "Claude doesn’t allow “anthropic” or “claude” in skill names. Claude apps and the API reject uploads with these names, but Claude Code can still load this copy.",
                                    suggestion: "If you plan to upload this skill to Claude, rename both the folder and the name in SKILL.md.",
                                    skillIDs: [skill.id], paths: reserved.map(\.folder.path), findings: [],
                                    reviewing: reserved.map(\.reviewContent)))
        }
        if context.outdatedSkillIDs.contains(skill.id) {
            items.append(HealthItem(id: "outdated|\(skill.id)", kind: .outdated, severity: .info, title: "Update available",
                                    explanation: "A newer version of this skill is available from where you got it.",
                                    suggestion: "Review the changes and update.", skillIDs: [skill.id],
                                    paths: active.map(\.folder.path), findings: [], reviewing: ["outdated"] + copies))
        }
        return items
    }

    private func duplicateItems(_ catalog: Catalog) -> [HealthItem] {
        var byFingerprint: [String: [(skill: String, location: SkillLocation)]] = [:]
        for skill in catalog.skills {
            // Built-in and account-synced copies can't be linked or removed, so they aren't duplicates to tidy.
            for location in skill.locations where ![.cache, .builtIn, .account].contains(location.scope) {
                if let fingerprint = location.fingerprint { byFingerprint[fingerprint, default: []].append((skill.id, location)) }
            }
        }
        return byFingerprint.compactMap { fingerprint, copies in
            let folders = Set(copies.map(\.location.resolvedFolder.path))
            guard folders.count > 1 else { return nil }
            let skillIDs = Array(Set(copies.map(\.skill))).sorted()
            return HealthItem(id: "duplicatePackage|\(fingerprint.suffix(16))", kind: .duplicatePackage, severity: .info,
                              title: "Same skill saved in \(folders.count) folders",
                              explanation: "Each agent keeps its own copy in \(folders.count) folders. Editing one copy won’t change the others.",
                              suggestion: "Keep one copy and link the rest to it. If each agent needs its own, you can leave them.",
                              skillIDs: skillIDs, paths: copies.map(\.location.folder.path).sorted(), findings: [],
                              reviewing: copies.map(\.location.reviewContent))
        }
    }

    private func collisionItems(_ catalog: Catalog) -> [HealthItem] {
        let split = catalog.skills.filter { $0.qualifier != nil && $0.qualifier != "plugin-cache" }
        return Dictionary(grouping: split) { $0.manifest.name.lowercased() }.compactMap { name, skills in
            guard skills.count > 1 else { return nil }
            return HealthItem(id: "nameCollision|\(name)", kind: .nameCollision, severity: .info,
                              title: "\(skills.count) skills share the name “\(skills[0].manifest.name)”",
                              explanation: "These skills come from different sources but have the same name. An agent that reads more than one may use either, and you can’t tell which from the name.",
                              suggestion: "Compare the sources. Keep the skill you use, or give the skills distinct names if you need both.",
                              skillIDs: skills.map(\.id).sorted(), paths: skills.flatMap { $0.locations.map(\.folder.path) }, findings: [],
                              reviewing: skills.flatMap { $0.locations.map(\.reviewContent) })
        }
    }

    private func issueItem(_ issue: ScanIssue) -> HealthItem {
        let (kind, suggestion): (HealthItemKind, String) = switch issue.kind {
        case .brokenLink:
            (.brokenLink, "Restore the missing target, or move the broken link to the Trash.")
        case .invalidManifest:
            (.invalidManifest, "Restore a readable SKILL.md from the original source, then choose Check Again.")
        case .unreadableFolder:
            (.unreadableFolder, "Check the folder’s read permissions in Finder, then choose Check Again.")
        case .tooManyFolders:
            (.unreadableFolder, "Look for links to large directories in this skills folder. Move links you don’t need out of that folder, then choose Check Again.")
        case .oversizedPackage:
            (.oversizedPackage, "Move large assets and generated files the skill doesn’t need out of its folder, then choose Check Again.")
        case .history:
            (.historyProblem, "Check the history file and its folder permissions. Restore the file from a backup if it’s damaged, then choose Check Again.")
        }
        return HealthItem(id: "scan|\(issue.id)", kind: kind, severity: .warning, title: issue.title, explanation: issue.message,
                          suggestion: suggestion,
                          skillIDs: [], paths: issue.path.map { [$0] } ?? [], findings: [],
                          reviewing: [issue.id, issue.message])
    }
}

extension Library {
    /// Health of the whole library: version conflicts, duplicates, scan problems, manifest and
    /// reference problems, oversized packages, name collisions, cache-only skills, unsupported
    /// configurations, updates and security findings that need a read.
    ///
    /// Runs off the caller's actor and off this actor, in parallel across packages. Package results
    /// are cached by fingerprint, so a rescan only analyses packages that changed. Throws
    /// `CancellationError` when the calling task is cancelled.
    nonisolated public func health(for catalog: Catalog, context: HealthContext = HealthContext()) async throws -> HealthReport {
        let cache = healthCache
        let report = try await HealthAnalyzer(cache: cache, allowNotarizationLookup: allowNotarizationLookup).report(for: catalog, context: context)
        let keys = catalog.skills.flatMap(\.activeLocations).compactMap { location in
            location.fingerprint.map { HealthCache.key(fingerprint: $0, folderName: location.folder.lastPathComponent) }
        }
        cache.retain(only: Set(keys))
        return report
    }
}
