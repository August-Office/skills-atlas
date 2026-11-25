import Foundation
import Yams

/// A starting point for a new skill. Templates follow the Agent Skills format: YAML frontmatter
/// with `name` and `description`, then Markdown instructions.
public struct SkillTemplate: Identifiable, Hashable, Sendable {
    public let id: String
    public let title: String
    public let summary: String
    let body: String

    public func document(name: String, description: String) -> String {
        "---\nname: \(name)\ndescription: \(Self.yamlScalar(description))\n---\n\n" + body
            .replacingOccurrences(of: "{{name}}", with: name)
    }

    /// Quotes a scalar only when YAML would otherwise misread it.
    static func yamlScalar(_ value: String) -> String {
        let plain = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if let parsed = try? SafeYAML.load("k: \(plain)") as? [String: Any], parsed["k"] as? String == plain {
            return plain
        }
        return (try? Yams.dump(object: plain).trimmingCharacters(in: .newlines)) ?? "\"\(plain)\""
    }

    public static let all: [SkillTemplate] = [
        SkillTemplate(id: "general", title: "General Coding", summary: "A reusable coding workflow.", body: """
            # {{name}}

            ## When to use
            Describe the situations where an agent should use this skill.

            ## Steps
            1. Understand the request and read the relevant code first.
            2. Make the smallest change that solves it.
            3. Run the project's tests and report the results.

            ## Constraints
            - Follow the conventions already used in the codebase.
            """),
        SkillTemplate(id: "frontend", title: "Frontend Development", summary: "UI components, styling and accessibility.", body: """
            # {{name}}

            ## When to use
            Building or changing user interface components.

            ## Guidelines
            - Reuse existing components and design tokens before adding new ones.
            - Support keyboard navigation and screen readers.
            - Check the layout at narrow and wide sizes, in light and dark appearance.

            ## Verification
            Run the app and look at the change before calling it done.
            """),
        SkillTemplate(id: "backend", title: "Backend Development", summary: "APIs, data and services.", body: """
            # {{name}}

            ## When to use
            Changing APIs, data models, or server-side logic.

            ## Guidelines
            - Validate input at the boundary and return actionable errors.
            - Keep migrations reversible.
            - Add tests for new behaviour and for the failure paths.
            """),
        SkillTemplate(id: "review", title: "Code Review", summary: "A checklist for reviewing changes.", body: """
            # {{name}}

            ## When to use
            Reviewing a diff or pull request.

            ## Checklist
            - Correctness: does the change do what it claims, including edge cases?
            - Safety: input validation, error handling, secrets, permissions.
            - Tests: are new paths covered?
            - Clarity: names, structure, and comments where intent isn't obvious.

            Report findings ranked by severity, each with a file and line.
            """),
        SkillTemplate(id: "design", title: "Design", summary: "Visual and interaction design guidance.", body: """
            # {{name}}

            ## When to use
            Designing or polishing screens and interactions.

            ## Principles
            - Clear hierarchy: one primary action per screen.
            - Consistent spacing, type scale, and colour roles.
            - Motion only where it explains a change.
            """),
        SkillTemplate(id: "testing", title: "Testing", summary: "Writing and running tests.", body: """
            # {{name}}

            ## When to use
            Adding or fixing tests.

            ## Steps
            1. Find the existing test framework and conventions.
            2. Write a failing test that captures the behaviour.
            3. Make it pass, then run the full suite.

            Never weaken an assertion to make a test pass.
            """),
        SkillTemplate(id: "research", title: "Research", summary: "Investigating a question with sources.", body: """
            # {{name}}

            ## When to use
            Answering a question that needs investigation.

            ## Method
            - Prefer primary sources: official documentation and source code.
            - Record each source with its URL.
            - Separate verified facts from assumptions.
            """),
        SkillTemplate(id: "documentation", title: "Documentation", summary: "Writing and updating docs.", body: """
            # {{name}}

            ## When to use
            Writing READMEs, guides, or API documentation.

            ## Guidelines
            - Lead with what the reader can do, then how.
            - Keep examples runnable and current.
            - Remove stale statements when behaviour changes.
            """),
        SkillTemplate(id: "project", title: "Project Workflow", summary: "Conventions specific to one project.", body: """
            # {{name}}

            ## Project facts
            - Build: `…`
            - Test: `…`
            - Directory layout: …

            ## Conventions
            Describe naming, branching, and review rules for this project.
            """)
    ]
}

/// A snapshot of a SKILL.md being edited, so saves can detect changes made elsewhere.
public struct EditableSkill: Sendable, Equatable {
    public let file: URL
    public var text: String
    /// Contents and modification date when loaded or last saved.
    public let baseline: String
    let baselineDate: Date?

    public var hasChanges: Bool { text != baseline }
}

/// Problems that stop a SKILL.md from being saved as a valid skill.
public struct ManifestProblem: Hashable, Sendable {
    public let message: String
    public let line: Int?
}

extension Library {
    public func edit(_ file: URL) throws -> EditableSkill {
        let readable = try readableManifest(file)
        let text = try String(contentsOf: readable, encoding: .utf8)
        let date = try? readable.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
        return EditableSkill(file: readable, text: text, baseline: text, baselineDate: date)
    }

    /// Writes the edited text atomically. Refuses if the file changed on disk since it was loaded,
    /// unless `overwriteExternalChanges` is set after the person chose to.
    public func save(_ skill: EditableSkill, overwriteExternalChanges: Bool = false) throws -> EditableSkill {
        let current = try? String(contentsOf: skill.file, encoding: .utf8)
        if !overwriteExternalChanges, current != skill.baseline {
            throw AtlasError("SKILL.md changed on disk since you opened it. Review the other changes before saving.")
        }
        guard skill.text.utf8.count <= 2_000_000 else { throw AtlasError("SKILL.md must be under 2 MB.") }
        try Data(skill.text.utf8).write(to: skill.file, options: .atomic)
        return try edit(skill.file)
    }

    /// Spec checks that matter while typing. Deeper checks live in the health analysis.
    public nonisolated func validate(text: String, folderName: String) -> [ManifestProblem] {
        var problems: [ManifestProblem] = []
        let lines = text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
        guard let first = lines.first, isFrontmatterDelimiter(first), lines.count > 1 else {
            return [ManifestProblem(message: "Start SKILL.md with YAML frontmatter between --- lines.", line: 1)]
        }
        let manifest: SkillManifest
        do {
            manifest = try SkillManifest.read(Data(text.utf8), fallback: "")
        } catch {
            return [ManifestProblem(message: error.localizedDescription, line: nil)]
        }
        let frontmatter = lines.dropFirst().prefix { !isFrontmatterDelimiter($0) }.joined(separator: "\n")
        do { _ = try Yams.compose(yaml: frontmatter) } catch let error as YamlError {
            problems.append(ManifestProblem(message: "The frontmatter isn’t valid YAML. \(error)", line: nil))
        } catch {}
        if manifest.name.isEmpty {
            problems.append(ManifestProblem(message: "Add a name.", line: 2))
        } else if !isInstallableSkillName(manifest.name) {
            problems.append(ManifestProblem(message: "Use up to 64 lowercase letters, numbers, and single hyphens for the name.", line: 2))
        } else if !folderName.isEmpty, manifest.name != folderName {
            problems.append(ManifestProblem(message: "The name should match the folder name, “\(folderName)”.", line: 2))
        }
        if manifest.description.isEmpty {
            problems.append(ManifestProblem(message: "Add a description that says when to use this skill.", line: nil))
        } else if manifest.description.count > 1024 {
            problems.append(ManifestProblem(message: "Keep the description under 1,024 characters.", line: nil))
        }
        return problems
    }

    /// Creates a new skill from a template in an agent's personal or project folder.
    public func create(name: String, description: String, template: SkillTemplate, agent: Agent, project: URL?) throws -> URL {
        let text = template.document(name: name, description: description)
        let manifest = try SkillManifest.read(Data(text.utf8), fallback: name)
        _ = try install(manifest: manifest, agent: agent, project: project, origin: "Created in Skills Atlas") { staging in
            try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: false)
            try Data(text.utf8).write(to: staging.appending(path: "SKILL.md"))
        }
        return destination(for: name, agent: agent, project: project)
    }

    /// Copies a skill package under a new name, rewriting only the `name` field.
    public func duplicate(_ location: SkillLocation, as name: String, agent: Agent, project: URL?) throws -> URL {
        let source = location.folder.resolvingSymlinksInPath()
        let original = try String(contentsOf: readableManifest(location.file), encoding: .utf8)
        let renamed = Self.replacingName(in: original, with: name)
        let manifest = try SkillManifest.read(Data(renamed.utf8), fallback: name)
        guard manifest.name == name else { throw AtlasError("Atlas couldn’t rename the skill in its frontmatter.") }
        _ = try install(manifest: manifest, agent: agent, project: project, origin: location.folder.path, source: source) { staging in
            try FileManager.default.copyItem(at: source, to: staging)
            try PackageScanner.removeExcludedEntries(in: staging)
            try Data(renamed.utf8).write(to: staging.appending(path: "SKILL.md"), options: .atomic)
        }
        return destination(for: name, agent: agent, project: project)
    }

    static func replacingName(in text: String, with name: String) -> String {
        // Lines keep a trailing "\r" in CRLF files, so the delimiter check and the new line allow for it.
        var lines = text.components(separatedBy: "\n")
        guard let first = lines.first, isFrontmatterDelimiter(first) else { return text }
        for index in lines.indices.dropFirst() {
            let line = lines[index]
            if isFrontmatterDelimiter(line) { break }
            if line.hasPrefix("name:") {
                lines[index] = "name: \(name)" + (line.hasSuffix("\r") ? "\r" : "")
                break
            }
        }
        return lines.joined(separator: "\n")
    }
}
