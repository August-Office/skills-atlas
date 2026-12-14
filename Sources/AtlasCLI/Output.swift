import AtlasCore
import Foundation

// Plain value types for each command's output. They are built from AtlasCore results in one
// place (Reports.swift) and formatted here with pure functions, so both can be tested.

public struct SkillRow: Codable, Equatable, Sendable {
    public var id: String
    public var name: String
    public var sources: [String]
    public var agents: [String]
    /// Display names of who installed the skill's active copies. Empty when no record says.
    public var installedBy: [String] = []
    public var copies: Int
    public var copiesDiffer: Bool
    public var uncheckedCopies: Int?
}

public struct FindingRow: Codable, Equatable, Sendable {
    public var id: String
    public var rule: String
    public var severity: String
    public var title: String
    public var file: String?
    public var line: Int?

    enum CodingKeys: String, CodingKey { case id, rule, severity, title, file, line }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(rule, forKey: .rule)
        try c.encode(severity, forKey: .severity)
        try c.encode(title, forKey: .title)
        try c.encode(file, forKey: .file)
        try c.encode(line, forKey: .line)
    }
}

public struct HealthRow: Codable, Equatable, Sendable {
    public var id: String
    public var kind: String
    public var severity: String
    public var title: String
    public var explanation: String
    public var suggestion: String
    public var skills: [String]
    public var paths: [String]
    public var findings: [FindingRow]

    var level: Severity { Severity(name: severity) ?? .info }
}

public struct HealthSummary: Codable, Equatable, Sendable {
    public var packages: Int
    public var counts: [String: Int]
    public var items: [HealthRow]

    public init(packages: Int, items: [HealthRow]) {
        self.packages = packages
        self.items = items
        counts = Dictionary(uniqueKeysWithValues: Severity.allCases.map { severity in
            (severity.name, items.filter { $0.level == severity }.count)
        })
    }

    /// Items at `severity` or worse.
    public func count(atLeast severity: Severity) -> Int { items.filter { $0.level >= severity }.count }
}

public struct LockItemRow: Codable, Equatable, Sendable {
    public var name: String
    public var path: String
    /// matches, missing, modified, unexpected or unverified.
    public var status: String
    public var actualFingerprint: String?

    enum CodingKeys: String, CodingKey { case name, path, status, actualFingerprint }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(name, forKey: .name)
        try c.encode(path, forKey: .path)
        try c.encode(status, forKey: .status)
        try c.encode(actualFingerprint, forKey: .actualFingerprint)
    }
}

public struct SkillsCLIRow: Codable, Equatable, Sendable {
    public var name: String
    public var source: String
    public var present: Bool
}

public struct LockSummary: Codable, Equatable, Sendable {
    public var project: String
    public var lockfile: String
    public var lockfilePresent: Bool
    public var drift: Bool
    public var items: [LockItemRow]
    public var skillsCLI: [SkillsCLIRow]
}

public enum Format {
    public static func json<T: Encodable>(_ value: T) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        guard let data = try? encoder.encode(value) else { return "{}" }
        return String(decoding: data, as: UTF8.self)
    }

    /// `{"skills": [...]}`.
    public static func listJSON(_ rows: [SkillRow]) -> String { json(ListEnvelope(skills: rows)) }
    private struct ListEnvelope: Encodable { let skills: [SkillRow] }

    public static func listText(_ rows: [SkillRow]) -> String {
        guard !rows.isEmpty else { return "No skills found." }
        let table = [["NAME", "SOURCE", "AGENTS", "INSTALLED BY", "COPIES", "DIFFER"]] + rows.map { row in
            [row.name, row.sources.isEmpty ? "-" : row.sources.joined(separator: ", "),
             row.agents.isEmpty ? "-" : row.agents.joined(separator: ", "),
             row.installedBy.isEmpty ? "-" : row.installedBy.joined(separator: ", "),
             String(row.copies), row.copiesDiffer ? "yes" : (row.uncheckedCopies == nil ? "no" : "unknown")]
        }
        let widths = (0..<6).map { column in table.map { $0[column].count }.max() ?? 0 }
        let lines = table.map { cells in
            zip(cells, widths).enumerated().map { index, pair in
                index == 5 ? pair.0 : pair.0.padding(toLength: pair.1, withPad: " ", startingAt: 0)
            }.joined(separator: "  ")
        }
        return (lines + ["", "\(rows.count) skill\(rows.count == 1 ? "" : "s")"]).joined(separator: "\n")
    }

    public static func healthText(_ summary: HealthSummary) -> String {
        var lines: [String] = []
        for severity in Severity.allCases.reversed() {
            let items = summary.items.filter { $0.level == severity }
            guard !items.isEmpty else { continue }
            lines.append("\(severity.name.capitalized) (\(items.count))")
            for item in items {
                lines.append("  - \(item.title)")
                if !item.explanation.isEmpty { lines.append("      \(item.explanation)") }
                if !item.skills.isEmpty { lines.append("      Skills: \(item.skills.joined(separator: ", "))") }
                for path in item.paths.prefix(5) { lines.append("      Path: \(path)") }
                if item.paths.count > 5 { lines.append("      … and \(item.paths.count - 5) more paths") }
                if !item.suggestion.isEmpty { lines.append("      Suggestion: \(item.suggestion)") }
            }
            lines.append("")
        }
        let counts = Severity.allCases.reversed().map { "\(summary.counts[$0.name] ?? 0) \($0.name)" }.joined(separator: ", ")
        lines.append(summary.items.isEmpty
            ? "No findings across \(summary.packages) packages."
            : "\(summary.items.count) findings (\(counts)) across \(summary.packages) packages.")
        return lines.joined(separator: "\n")
    }

    public static func lockText(_ summary: LockSummary) -> String {
        guard summary.lockfilePresent else {
            return "No \(summary.lockfile) in \(summary.project). Run “atlas lock write --project …” to create one."
        }
        var lines: [String] = []
        for item in summary.items where item.status != "matches" {
            let label = switch item.status {
            case "missing": "missing"
            case "modified": "modified"
            case "unexpected": "not in lockfile"
            case "unverified": "no fingerprint (not checked)"
            default: item.status
            }
            lines.append("  \(label): \(item.name) (\(item.path))")
        }
        for item in summary.skillsCLI where !item.present {
            lines.append("  missing: \(item.name) (Skills CLI lock, source \(item.source))")
        }
        let matching = summary.items.filter { $0.status == "matches" }.count
        lines.append(summary.drift
            ? "Drift found. \(matching) of \(summary.items.count) entries match."
            : "No drift. \(matching) of \(summary.items.count) entries match.")
        return lines.joined(separator: "\n")
    }
}
