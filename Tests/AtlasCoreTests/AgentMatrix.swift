import Foundation
import Testing
@testable import AtlasCore

/// Regenerates the supported-agent table in docs/AGENTS.md from the registry, so the docs never drift.
/// Opt in with `ATLAS_WRITE_AGENT_DOCS=1 ./scripts/test.sh --filter AgentMatrix`. CI runs it and fails
/// when the file changes.
struct AgentMatrix {
    static let begin = "<!-- BEGIN GENERATED AGENT TABLE: run `ATLAS_WRITE_AGENT_DOCS=1 ./scripts/test.sh --filter AgentMatrix` -->"
    static let end = "<!-- END GENERATED AGENT TABLE -->"

    @Test(.enabled(if: ProcessInfo.processInfo.environment["ATLAS_WRITE_AGENT_DOCS"] == "1"))
    func writeAgentTable() throws {
        let file = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "docs/AGENTS.md")
        let document = try String(contentsOf: file, encoding: .utf8)
        let start = try #require(document.range(of: Self.begin), "docs/AGENTS.md is missing the begin marker")
        let finish = try #require(document.range(of: Self.end), "docs/AGENTS.md is missing the end marker")
        let updated = document[..<start.upperBound] + "\n" + Self.table(AgentRegistry().all) + document[finish.lowerBound...]
        try String(updated).write(to: file, atomically: true, encoding: .utf8)
    }

    @Test func tableListsEveryBuiltInAgent() {
        let table = Self.table(AgentRegistry().all)
        for definition in AgentRegistry.builtIn { #expect(table.contains("| \(definition.name) |")) }
    }

    static func table(_ definitions: [AgentDefinition]) -> String {
        var lines = [
            "| Agent | Support | Personal folders | Project folders | Atlas installs to | Docs |",
            "|---|---|---|---|---|---|"
        ]
        for definition in definitions where definition.support != .custom {
            let cells = [
                definition.name,
                definition.support.rawValue,
                definition.globalRoots.map { rule($0, project: false) }.joined(separator: "<br>"),
                definition.projectRoots.map { rule($0, project: true) }.joined(separator: "<br>"),
                "\(code(location(definition.personalInstall, project: false)))<br>\(code(definition.projectInstall))",
                definition.documentation.map { "[docs](\($0.absoluteString))" } ?? "–"
            ]
            lines.append("| " + cells.joined(separator: " | ") + " |")
        }
        return lines.joined(separator: "\n") + "\n"
    }

    private static func rule(_ rule: RootRule, project: Bool) -> String {
        var text = code(location(rule.location, project: project))
        var notes: [String] = []
        if rule.depth > 1 { notes.append("\(rule.depth) levels") }
        if rule.readsRootManifest { notes.append("root `SKILL.md`") }
        if rule.walksParents { notes.append("parent folders") }
        if let scope = rule.scope { notes.append(scope.rawValue.lowercased()) }
        if !notes.isEmpty { text += " (" + notes.joined(separator: ", ") + ")" }
        return text
    }

    private static func location(_ location: RootLocation, project: Bool) -> String {
        switch location {
        case .home(let path): project ? path : "~/" + path
        case .environment(let key, let fallback, let path):
            "$\(key)/\(path)".replacingOccurrences(of: "//", with: "/")
                + " or " + ("~/" + [fallback, path].filter { !$0.isEmpty }.joined(separator: "/"))
        case .absolute(let path): path
        }
    }

    private static func code(_ text: String) -> String {
        text.split(separator: " or ").map { "`\($0)`" }.joined(separator: " or ")
    }
}
