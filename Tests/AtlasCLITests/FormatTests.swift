import Foundation
import Testing
@testable import AtlasCLI

struct FormatTests {
    @Test func listTextAlignsColumns() {
        let rows = [
            SkillRow(id: "a", name: "alpha", sources: ["github.com/o/r"], agents: ["claude", "codex"], installedBy: ["Grok Build", "Skills CLI"], copies: 2, copiesDiffer: true),
            SkillRow(id: "b", name: "b", sources: [], agents: [], copies: 1, copiesDiffer: false)
        ]
        let lines = Format.listText(rows).split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        #expect(lines[0].hasPrefix("NAME   SOURCE") && lines[0].contains("INSTALLED BY"))
        #expect(lines[1].contains("github.com/o/r") && lines[1].contains("Grok Build, Skills CLI") && lines[1].hasSuffix("yes"))
        #expect(lines[2].hasPrefix("b      -"))
        #expect(lines.last == "2 skills")
        #expect(Format.listText([]) == "No skills found.")
    }

    @Test func incompleteListResultsPreserveKnownDifferences() throws {
        var row = SkillRow(id: "a", name: "alpha", sources: [], agents: [], copies: 3, copiesDiffer: false, uncheckedCopies: 1)
        #expect(Format.listText([row]).contains("unknown"))
        let json = try #require(JSONSerialization.jsonObject(with: Data(Format.listJSON([row]).utf8)) as? [String: Any])
        let first = try #require((json["skills"] as? [[String: Any]])?.first)
        #expect(first["uncheckedCopies"] as? Int == 1)
        row.copiesDiffer = true
        #expect(Format.listText([row]).contains("yes"))
    }

    @Test func listJSONHasStableKeys() throws {
        let rows = [SkillRow(id: "a", name: "alpha", sources: [], agents: ["claude"], copies: 1, copiesDiffer: false)]
        let object = try #require(JSONSerialization.jsonObject(with: Data(Format.listJSON(rows).utf8)) as? [String: Any])
        let skill = try #require((object["skills"] as? [[String: Any]])?.first)
        #expect(Set(skill.keys) == ["id", "name", "sources", "agents", "installedBy", "copies", "copiesDiffer"])
    }

    private func row(_ severity: String, _ title: String) -> HealthRow {
        HealthRow(id: title, kind: "k", severity: severity, title: title, explanation: "why", suggestion: "fix",
                  skills: ["s"], paths: ["/p"], findings: [FindingRow(id: "f", rule: "r", severity: severity, title: "t", file: nil, line: nil)])
    }

    @Test func healthSummaryCountsAndText() throws {
        let summary = HealthSummary(packages: 4, items: [row("info", "i"), row("critical", "c"), row("warning", "w"), row("warning", "w2")])
        #expect(summary.counts == ["info": 1, "warning": 2, "critical": 1])
        #expect(summary.count(atLeast: .warning) == 3)
        #expect(summary.count(atLeast: .critical) == 1)
        let text = Format.healthText(summary)
        let critical = try #require(text.range(of: "Critical (1)"))
        let warning = try #require(text.range(of: "Warning (2)"))
        let info = try #require(text.range(of: "Info (1)"))
        #expect(critical.lowerBound < warning.lowerBound && warning.lowerBound < info.lowerBound)
        #expect(text.hasSuffix("4 findings (1 critical, 2 warning, 1 info) across 4 packages."))
        #expect(Format.healthText(HealthSummary(packages: 2, items: [])) == "No findings across 2 packages.")
    }

    @Test func healthJSONKeepsNullsForMissingOptionals() throws {
        let json = Format.json(HealthSummary(packages: 1, items: [row("info", "i")]))
        let object = try #require(JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
        #expect(Set(object.keys) == ["packages", "counts", "items"])
        let finding = try #require(((object["items"] as? [[String: Any]])?.first?["findings"] as? [[String: Any]])?.first)
        #expect(Set(finding.keys) == ["id", "rule", "severity", "title", "file", "line"])
        #expect(finding["file"] is NSNull)
    }

    @Test func lockTextDescribesDrift() {
        let summary = LockSummary(project: "/p", lockfile: "skills-atlas.lock.json", lockfilePresent: true, drift: true, items: [
            LockItemRow(name: "a", path: ".claude/skills/a", status: "matches", actualFingerprint: nil),
            LockItemRow(name: "b", path: ".claude/skills/b", status: "modified", actualFingerprint: "sha256:x")
        ], skillsCLI: [])
        let text = Format.lockText(summary)
        #expect(text.contains("modified: b (.claude/skills/b)"))
        #expect(text.hasSuffix("Drift found. 1 of 2 entries match."))
        let missing = LockSummary(project: "/p", lockfile: "skills-atlas.lock.json", lockfilePresent: false, drift: true, items: [], skillsCLI: [])
        #expect(Format.lockText(missing).hasPrefix("No skills-atlas.lock.json in /p."))
    }
}
