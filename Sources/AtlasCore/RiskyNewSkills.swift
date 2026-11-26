import Foundation

/// A skill copy Atlas already knew about: its path and package fingerprint when last seen.
public struct KnownSkillCopy: Hashable, Codable, Sendable {
    public let locationID: String
    public let fingerprint: String

    public init(locationID: String, fingerprint: String) {
        self.locationID = locationID
        self.fingerprint = fingerprint
    }
}

/// A personal or project copy that appeared since the last saved state and has a critical Health finding.
public struct RiskyNewSkillCandidate: Identifiable, Sendable, Equatable {
    public var id: String { locationID + "|" + contentKey }
    public let skillID: String
    public let skillName: String
    public let locationID: String
  /// Dedupes notifications when content changes on the same path.
    public let contentKey: String
    public let findingTitle: String

    public init(skillID: String, skillName: String, locationID: String, fingerprint: String?, findingTitle: String) {
        self.skillID = skillID
        self.skillName = skillName
        self.locationID = locationID
        contentKey = fingerprint ?? locationID
        self.findingTitle = findingTitle
    }
}

public enum RiskyNewSkillDetector {
    /// Rules Atlas treats as “downloads and runs code” for the notification wording.
    static let riskyRules: Set<FindingRule> = [
        .remotePipeToShell, .decodeAndExecute, .destructiveDelete, .credentialExfiltration,
        .ignoreInstructions, .bidiControl, .invisibleTag
    ]

    /// Copies worth tracking between scans. Built-in, plugin, cache and account-synced scopes are ignored.
    public static func knownCopies(from skills: [Skill]) -> Set<KnownSkillCopy> {
        var known = Set<KnownSkillCopy>()
        for skill in skills {
            for location in skill.locations where tracks(location) {
                let key = location.fingerprint ?? location.manifest.name
                known.insert(KnownSkillCopy(locationID: location.id, fingerprint: key))
            }
        }
        return known
    }

    /// Which copies are newly seen or materially changed, have a critical finding, and weren't installed by Atlas just now.
    public static func candidates(
        known: Set<KnownSkillCopy>,
        skills: [Skill],
        locationFindings: [String: [Finding]],
        atlasInstalledLocationIDs: Set<String> = []
    ) -> [RiskyNewSkillCandidate] {
        var results: [RiskyNewSkillCandidate] = []
        var seenIDs = Set<String>()
        for skill in skills {
            for location in skill.locations where tracks(location) {
                guard !atlasInstalledLocationIDs.contains(location.id) else { continue }
                let key = location.fingerprint ?? location.manifest.name
                let current = KnownSkillCopy(locationID: location.id, fingerprint: key)
                guard !known.contains(current) else { continue }
                let findings = locationFindings[location.id] ?? []
                guard let critical = findings.first(where: { $0.severity == .critical && riskyRules.contains($0.rule) })
                        ?? findings.first(where: { $0.severity == .critical })
                else { continue }
                let candidate = RiskyNewSkillCandidate(
                    skillID: skill.id, skillName: skill.displayName, locationID: location.id,
                    fingerprint: location.fingerprint, findingTitle: critical.title
                )
                guard seenIDs.insert(candidate.id).inserted else { continue }
                results.append(candidate)
            }
        }
        return results.sorted { $0.skillName.localizedCaseInsensitiveCompare($1.skillName) == .orderedAscending }
    }

    private static func tracks(_ location: SkillLocation) -> Bool {
        [.personal, .project].contains(location.scope)
    }
}

extension Library {
    var knownCopiesFile: URL { stateDirectory.appending(path: "known-copies.json") }
    var riskyNotifiedFile: URL { stateDirectory.appending(path: "risky-notified.json") }

    public func loadKnownCopies() throws -> Set<KnownSkillCopy> {
        guard FileManager.default.fileExists(atPath: knownCopiesFile.path) else { return [] }
        return try JSONDecoder().decode(Set<KnownSkillCopy>.self, from: Data(contentsOf: knownCopiesFile))
    }

    public func saveKnownCopies(_ copies: Set<KnownSkillCopy>) throws {
        let data = try JSONEncoder().encode(copies)
        guard (try? Data(contentsOf: knownCopiesFile)) != data else { return }
        try FileManager.default.createDirectory(at: knownCopiesFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: knownCopiesFile, options: .atomic)
    }

    public func loadRiskyNotified() throws -> Set<String> {
        guard FileManager.default.fileExists(atPath: riskyNotifiedFile.path) else { return [] }
        return try JSONDecoder().decode(Set<String>.self, from: Data(contentsOf: riskyNotifiedFile))
    }

    public func saveRiskyNotified(_ keys: Set<String>) throws {
        let data = try JSONEncoder().encode(keys)
        guard (try? Data(contentsOf: riskyNotifiedFile)) != data else { return }
        try FileManager.default.createDirectory(at: riskyNotifiedFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: riskyNotifiedFile, options: .atomic)
    }
}