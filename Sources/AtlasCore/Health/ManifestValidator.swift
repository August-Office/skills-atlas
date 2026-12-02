import Foundation
import Yams

/// Checks a `SKILL.md` against the Agent Skills specification (https://agentskills.io/specification)
/// and checks that files the instructions point at exist in the package.
///
/// The validator only parses text. It never follows instructions in the file.
public enum ManifestValidator {
    /// Fields agents add on top of the specification. Atlas doesn't flag these as unknown.
    static let agentFields: Set<String> = Set([
        "model", "disable-model-invocation", "user-invocable", "argument-hint", "context", "agent", "hooks",
        "version", "author", "authors", "tags", "when_to_use", "when-to-use", "effort", "paths", "shell", "source", "homepage",
        "repository", "category", "keywords", "title", "icon", "mode", "triggers", "dependencies", "requires",
        "platforms", "globs", "always-apply", "alwaysApply",
        // Grok Build (then Cursor), seen in the skills it ships.
        "environments", "disabled-environments",
    ] + SkillManifest.publicationDateKeys + SkillManifest.updateDateKeys)
    public static let maxNameLength = 64
    public static let maxDescriptionLength = 1024
    static let maxCompatibilityLength = 500
    static let recommendedBodyLines = 500

    /// What the validator learned about the manifest, for checks that build on it.
    struct Result: Sendable {
        var findings: [Finding] = []
        var name: String?
        /// Each `allowed-tools` entry with the line it's on.
        var allowedTools: [(tool: String, line: Int)] = []
        var model: (value: String, line: Int)?
        var hooksLine: Int?
        /// Every `command` string under `hooks`.
        var hookCommands: [String] = []
        var bodyLines: [Substring] = []
        var bodyStartLine = 1
    }

    /// Validates `SKILL.md` data. `folderName` is the package folder's name, or nil to skip the
    /// name-matches-folder check (a staged download has no meaningful folder name yet).
    /// `paths` lists every entry in the package, for the missing-file check.
    static func validate(_ data: Data?, folderName: String?, paths: Set<String>) -> Result {
        var result = Result()
        func add(_ rule: FindingRule, _ severity: FindingSeverity, _ title: String, _ explanation: String,
                 _ suggestion: String, line: Int? = nil, evidence: String? = nil) {
            result.findings.append(Finding(rule, severity, title: title, explanation: explanation,
                                           suggestion: suggestion, file: "SKILL.md", line: line, evidence: evidence))
        }

        guard var data else {
            add(.manifestMissingManifest, .warning, "SKILL.md is missing",
                "Every skill needs a SKILL.md file at the top of its folder. Agents ignore folders without one.",
                "Add a SKILL.md with a name and description.")
            return result
        }
        if data.starts(with: [0xEF, 0xBB, 0xBF]) {
            add(.manifestByteOrderMark, .warning, "SKILL.md starts with a byte order mark",
                "The file begins with an invisible UTF-8 byte order mark. Some agents then don’t recognise the opening `---`, so they miss the name and description.",
                "Save SKILL.md as UTF-8 without a BOM.", line: 1)
            data = data.dropFirst(3)
        }
        guard let source = String(data: data, encoding: .utf8) else {
            add(.manifestNotUTF8, .warning, "SKILL.md isn’t UTF-8 text",
                "The specification expects UTF-8 Markdown. Agents may show garbled text or skip the skill.",
                "Save SKILL.md as UTF-8.")
            return result
        }
        let lines = PackageContents.normalizeNewlines(source).split(separator: "\n", omittingEmptySubsequences: false)
        func trimmedEnd(_ line: Substring) -> Substring {
            line.reversed().drop { $0 == " " || $0 == "\t" }.reversed().reduce(into: Substring()) { $0.append($1) }
        }

        guard let first = lines.first, trimmedEnd(first) == "---" else {
            add(.manifestMissingFrontmatter, .warning, "No settings block at the top",
                "SKILL.md must start with a settings block between `---` lines that sets `name` and `description`. Agents use the description to decide when to load the skill.",
                "Add a settings block at the top of SKILL.md.", line: 1)
            result.bodyLines = Array(lines)
            checkBody(&result, folderPaths: paths)
            return result
        }
        guard let closing = lines.indices.dropFirst().first(where: { trimmedEnd(lines[$0]) == "---" }) else {
            add(.manifestUnterminatedFrontmatter, .warning, "Settings block isn’t closed",
                "The settings block opens with `---` on line 1 but has no closing `---` line, so agents can’t tell where it ends.",
                "Add a `---` line after the last setting.", line: 1)
            return result
        }
        let frontmatter = lines[1..<closing].joined(separator: "\n")
        result.bodyLines = Array(lines[(closing + 1)...])
        result.bodyStartLine = closing + 2

        // Frontmatter starts on line 2, so YAML line N is file line N + 1.
        let node: Node?
        do {
            node = try Yams.compose(yaml: frontmatter)
        } catch {
            let (line, problem) = describe(error)
            let place = line.map { "Line \($0 + 1) of SKILL.md" } ?? "The settings block"
            let colon = problem.contains("mapping values are not allowed")
            add(.manifestYAMLError, .warning, "Settings block has a formatting error",
                colon ? "\(place) has a colon that’s read as the start of another setting, so some agents can’t read the skill’s name or description."
                      : "\(place) can’t be read, so some agents miss the skill’s name or description. \(problem)",
                (colon ? "Put quotes around the whole value" : "Check the quotes and indentation") + (line.map { " on line \($0 + 1)." } ?? "."),
                line: line.map { $0 + 1 })
            checkBody(&result, folderPaths: paths)
            return result
        }
        guard let mapping = node?.mapping else {
            if node == nil {
                add(.manifestMissingName, .warning, "No name", "The frontmatter is empty. The specification requires `name`.",
                    "Add `name:` with the folder’s name.", line: 1)
                add(.manifestMissingDescription, .warning, "No description",
                    "The frontmatter is empty. Agents use `description` to decide when to load a skill.",
                    "Add `description:` saying what the skill does and when to use it.", line: 1)
            } else {
                add(.manifestNotMapping, .warning, "Settings block isn’t a list of settings",
                    "The settings block must be `key: value` lines.", "Rewrite the settings block with `name:` and `description:` lines.",
                    line: 2)
            }
            checkBody(&result, folderPaths: paths)
            return result
        }

        func line(_ node: Node) -> Int { (node.mark?.line ?? 1) + 1 }
        func isString(_ node: Node) -> Bool {
            guard let scalar = node.scalar else { return false }
            return node.tag.description.hasSuffix(":str") || scalar.style != .plain
        }
        var seen: Set<String> = []
        for (keyNode, value) in mapping {
            guard let key = keyNode.string else { continue }
            seen.insert(key)
            let keyLine = line(keyNode)
            switch key {
            case "name":
                guard isString(value), let name = value.string?.trimmingCharacters(in: .whitespaces) else {
                    add(.manifestInvalidFieldType, .warning, "`name` isn’t text",
                        "`name` must be a text value made of lowercase letters, numbers and hyphens.",
                        "Set `name:` to the folder’s name.", line: keyLine)
                    continue
                }
                result.name = name
                validateName(name, folderName: folderName, line: keyLine, into: &result)
            case "description":
                guard isString(value), let description = value.string?.trimmingCharacters(in: .whitespacesAndNewlines) else {
                    add(.manifestInvalidFieldType, .warning, "`description` isn’t text",
                        "`description` must be a text value.", "Write the description as plain text.", line: keyLine)
                    continue
                }
                if description.isEmpty {
                    add(.manifestMissingDescription, .warning, "Empty description",
                        "Agents use the description to decide when to load the skill. An empty one means it may never be used.",
                        "Describe what the skill does and when to use it.", line: keyLine)
                } else if description.count > maxDescriptionLength {
                    add(.manifestDescriptionTooLong, .warning, "Description is too long",
                        "The specification allows up to \(maxDescriptionLength) characters; this one has \(description.count). Agents may truncate or reject it.",
                        "Shorten the description and move detail into the body.", line: keyLine)
                }
            case "license":
                if !isString(value) {
                    add(.manifestInvalidFieldType, .info, "`license` isn’t text",
                        "`license` should be a license name or the name of a bundled license file.", "Write the license as text, such as `MIT`.",
                        line: keyLine)
                }
            case "compatibility":
                guard isString(value), let text = value.string else {
                    add(.manifestInvalidFieldType, .warning, "`compatibility` isn’t text",
                        "`compatibility` must be a short text describing environment requirements.", "Write it as text.", line: keyLine)
                    continue
                }
                if text.isEmpty || text.count > maxCompatibilityLength {
                    add(.manifestCompatibilityLength, .warning, "`compatibility` length is out of range",
                        "The specification allows 1–\(maxCompatibilityLength) characters; this one has \(text.count).",
                        text.isEmpty ? "Remove the empty field." : "Shorten it to the essential requirements.", line: keyLine)
                }
            case "metadata":
                guard let map = value.mapping else {
                    add(.manifestInvalidFieldType, .warning, "`metadata` isn’t a map",
                        "The specification defines `metadata` as a map from text keys to text values.",
                        "Write `metadata:` followed by indented `key: value` lines.", line: keyLine)
                    continue
                }
                let nonText = map.filter { !isString($0.value) && $0.value.scalar == nil }.compactMap(\.key.string)
                if !nonText.isEmpty {
                    add(.manifestInvalidFieldType, .info, "`metadata` has non-text values",
                        "The specification expects text values, but \(nonText.sorted().joined(separator: ", ")) hold lists or maps. Some agents ignore them.",
                        "Use plain text values in `metadata`.", line: keyLine)
                }
            case "allowed-tools":
                if let text = value.string, value.scalar != nil {
                    result.allowedTools = tokenizeTools(text).map { ($0, keyLine) }
                } else if let list = value.sequence {
                    var tools: [(String, Int)] = []
                    var valid = true
                    for item in list {
                        guard let text = item.string, item.scalar != nil else { valid = false; continue }
                        tools += tokenizeTools(text).map { ($0, line(item)) }
                    }
                    result.allowedTools = tools
                    if !valid {
                        add(.manifestInvalidFieldType, .warning, "`allowed-tools` has invalid entries",
                            "`allowed-tools` should be a space-separated string of tool names.", "List tool names as text.", line: keyLine)
                    }
                } else {
                    add(.manifestInvalidFieldType, .warning, "`allowed-tools` isn’t text",
                        "`allowed-tools` should be a space-separated string of tool names, such as `Bash(git:*) Read`.",
                        "Rewrite it as text.", line: keyLine)
                }
            case "model":
                if let text = value.string { result.model = (text, keyLine) }
            case "hooks":
                result.hooksLine = keyLine
                result.hookCommands = commands(in: value)
            default:
                if !agentFields.contains(key) {
                    add(.manifestUnknownField, .info, "Unknown field `\(key)`",
                        "`\(key)` isn’t in the Agent Skills specification or used by an agent Atlas knows, so it probably has no effect.",
                        "Move custom values under `metadata:`, or remove the field.", line: keyLine)
                }
            }
        }
        if !seen.contains("name") {
            add(.manifestMissingName, .warning, "No name",
                "The specification requires `name`. Without it, agents fall back to the folder name or skip the skill.",
                "Add `name:` with the folder’s name.", line: 2)
        }
        if !seen.contains("description") {
            add(.manifestMissingDescription, .warning, "No description",
                "The specification requires `description`. Agents use it to decide when to load the skill.",
                "Add `description:` saying what the skill does and when to use it.", line: 2)
        }
        checkBody(&result, folderPaths: paths)
        return result
    }

    static func validateName(_ name: String, folderName: String?, line: Int, into result: inout Result) {
        func add(_ rule: FindingRule, _ title: String, _ explanation: String, _ suggestion: String) {
            result.findings.append(Finding(rule, .warning, title: title, explanation: explanation, suggestion: suggestion,
                                           file: "SKILL.md", line: line, evidence: name))
        }
        if name.isEmpty {
            add(.manifestMissingName, "Empty name", "The specification requires a name of 1–64 characters.", "Set `name:` to the folder’s name.")
            return
        }
        if name.count > maxNameLength {
            add(.manifestNameTooLong, "Name is too long",
                "The specification allows up to \(maxNameLength) characters; this name has \(name.count).", "Shorten the name and rename the folder to match.")
        }
        if name.wholeMatch(of: /[a-z0-9]+(-[a-z0-9]+)*/) == nil {
            let reason = if name.contains(where: \.isUppercase) {
                "It contains uppercase letters."
            } else if name.hasPrefix("-") || name.hasSuffix("-") {
                "It starts or ends with a hyphen."
            } else if name.contains("--") {
                "It contains consecutive hyphens."
            } else {
                "It contains characters other than a–z, 0–9 and hyphens."
            }
            add(.manifestInvalidName, "Name doesn’t follow the naming rules",
                "Names may use only lowercase letters, numbers and single hyphens. \(reason) Some agents refuse or rename skills like this.",
                "Use a name such as `\(suggestedName(name))` and rename the folder to match.")
        }
        if let folderName, folderName != name {
            add(.manifestNameMismatch, "Name doesn’t match the folder",
                "The specification requires `name` to match the folder name (`\(folderName)`). Agents differ in which one they show and invoke.",
                "Rename the folder or change `name:` so they match.")
        }
    }

    static func suggestedName(_ name: String) -> String {
        let lowered = name.lowercased().map { $0.isLetter && $0.isASCII || $0.isNumber && $0.isASCII ? $0 : "-" }
        let collapsed = String(lowered).split(separator: "-").joined(separator: "-")
        return collapsed.isEmpty ? "my-skill" : String(collapsed.prefix(maxNameLength))
    }

    /// Splits `allowed-tools` on spaces and commas outside parentheses: `Bash(git status:*) Read`.
    static func tokenizeTools(_ text: String) -> [String] {
        var tools: [String] = []
        var current = ""
        var depth = 0
        for character in text {
            if depth == 0, character == "," || character.isWhitespace {
                if !current.isEmpty { tools.append(current) }
                current = ""
                continue
            }
            if character == "(" { depth += 1 } else if character == ")" { depth = max(0, depth - 1) }
            current.append(character)
        }
        if !current.isEmpty { tools.append(current) }
        return tools
    }

    /// Bounded like `SafeYAML`, because aliases can make a short block expand exponentially.
    private static func commands(in node: Node) -> [String] {
        var budget = SafeYAML.maxNodes
        var found: [String] = []
        func visit(_ node: Node, depth: Int) {
            budget -= 1
            guard budget >= 0, depth <= SafeYAML.maxDepth else { return }
            if let mapping = node.mapping {
                for (key, value) in mapping {
                    if key.string == "command", let command = value.string { found.append(command) } else { visit(value, depth: depth + 1) }
                }
            } else if let sequence = node.sequence {
                for item in sequence { visit(item, depth: depth + 1) }
            }
        }
        visit(node, depth: 0)
        return found
    }

    private static func describe(_ error: Error) -> (Int?, String) {
        guard let error = error as? YamlError else { return (nil, "") }
        switch error {
        case let .scanner(_, problem, mark, _), let .parser(_, problem, mark, _), let .composer(_, problem, mark, _):
            return (mark.line, "The parser reports: \(problem).")
        case let .duplicatedKeysInMapping(duplicates, context):
            return (context.mark.line, "Fields appear twice: \(duplicates.joined(separator: ", ")).")
        default:
            return (nil, "")
        }
    }

    // MARK: Body

    private static func checkBody(_ result: inout Result, folderPaths: Set<String>) {
        let body = result.bodyLines
        if body.allSatisfy({ $0.allSatisfy(\.isWhitespace) }) {
            result.findings.append(Finding(.manifestEmptyBody, .warning, title: "No instructions",
                explanation: "SKILL.md has metadata but no instructions after the frontmatter, so the skill gives the agent nothing to follow.",
                suggestion: "Add the steps the agent should take.", file: "SKILL.md", line: result.bodyStartLine))
            return
        }
        let count = body.count
        if count > recommendedBodyLines {
            result.findings.append(Finding(.manifestLongBody, .info, title: "Long instructions",
                explanation: "The specification recommends keeping SKILL.md under \(recommendedBodyLines) lines; this body has \(count). Agents load all of it whenever the skill is used.",
                suggestion: "Move reference material into `references/` and link to it.", file: "SKILL.md", line: result.bodyStartLine))
        }
        result.findings += references(in: body, firstLine: result.bodyStartLine, paths: folderPaths)
    }

    private static let linkPattern = NSRegularExpression(
        pattern: #"!?\[[^\]]*\]\(\s*<?([^)\s>]+)>?(?:\s+"[^"]*")?\s*\)"#, caseInsensitive: false)
    private static let linkWords = LinePrefilter.Words(["]"], ["("])
    private static let pathWords = LinePrefilter.Words(["scripts/", "references/", "assets/"])
    private static let barePathPattern = NSRegularExpression(
        pattern: #"(?<![\w/.\-])((?:scripts|references|assets)/[A-Za-z0-9_./\-]+)"#, caseInsensitive: false)

    /// Relative Markdown links, and `scripts/…`, `references/…` and `assets/…` paths, that name a
    /// file the package doesn't contain.
    static func references(in body: [Substring], firstLine: Int, paths: Set<String>) -> [Finding] {
        let known = Set(paths.map { $0.lowercased() })
        var findings: [Finding] = []
        var reported: Set<String> = []
        for line in MarkdownLines(body, firstLine: firstLine).lines {
            // Most lines name no file at all.
            let words = LinePrefilter(line.text)
            let mayLink = !line.inFence && words.mayMatch(linkWords), mayName = words.mayMatch(pathWords)
            guard mayLink || mayName else { continue }
            let text = String(line.text)
            // Folder trees in examples describe layouts, not this package.
            if text.contains("├") || text.contains("└") || text.contains("│") { continue }
            var candidates: [(String, isLink: Bool)] = []
            if mayLink {
                // A link inside an inline code span is an example, not a link.
                let prose = text.replacing(/`[^`]*`/, with: "")
                for (match, _) in linkPattern.allMatches(in: prose, group: 1) { candidates.append((match, true)) }
            }
            if mayName {
                for (match, _) in barePathPattern.allMatches(in: text, group: 1) { candidates.append((match, false)) }
            }
            for (raw, isLink) in candidates {
                guard let path = normalizeReference(raw, isLink: isLink) else { continue }
                guard reported.insert(path).inserted else { continue }
                if path == ".." || path.hasPrefix("../") {
                    findings.append(Finding(.referenceOutsidePackage, .info, title: "Reference outside the skill folder",
                        explanation: "The instructions point at `\(raw)`, which is outside this skill’s folder. Atlas doesn’t copy it on install, and other people who install the skill won’t have it.",
                        suggestion: "Copy the file into the skill folder and link to it with a relative path.",
                        file: "SKILL.md", line: line.number, evidence: raw))
                    continue
                }
                let trimmed = path.hasSuffix("/") ? String(path.dropLast()) : path
                if !known.contains(trimmed.lowercased()) {
                    findings.append(Finding(.missingReferencedFile, isLink ? .warning : .info, title: "Missing referenced file",
                        explanation: "The instructions mention `\(trimmed)`, but the package has no such file. An agent that follows the instructions will fail to find it.",
                        suggestion: "Add the file, or fix the path in SKILL.md.", file: "SKILL.md", line: line.number, evidence: raw))
                }
            }
        }
        return findings
    }

    /// Returns a package-relative path, or nil for URLs, anchors, absolute paths and placeholders.
    static func normalizeReference(_ raw: String, isLink: Bool) -> String? {
        var path = raw
        if isLink {
            if path.hasPrefix("#") || path.hasPrefix("/") || path.hasPrefix("~") { return nil }
            if path.firstMatch(of: /^[A-Za-z][A-Za-z0-9+.\-]*:/) != nil { return nil }
            if let index = path.firstIndex(where: { $0 == "#" || $0 == "?" }) { path = String(path[..<index]) }
            path = path.removingPercentEncoding ?? path
        } else {
            while let last = path.last, ".,:;".contains(last) { path.removeLast() }
        }
        if path.isEmpty || path.contains(where: { "<>{}*$[]|".contains($0) }) || path.contains("...") { return nil }
        // Resolve `.` and `..` without touching the filesystem.
        var parts: [String] = []
        var escapes = 0
        for part in path.split(separator: "/", omittingEmptySubsequences: true) {
            if part == "." { continue }
            if part == ".." {
                if parts.isEmpty { escapes += 1 } else { parts.removeLast() }
                continue
            }
            parts.append(String(part))
        }
        if escapes > 0 { return Array(repeating: "..", count: escapes).joined(separator: "/") + (parts.isEmpty ? "" : "/" + parts.joined(separator: "/")) }
        guard !parts.isEmpty else { return nil }
        // Bare mentions without an extension are usually folder names in prose, such as `scripts/`.
        if !isLink, parts.count == 1 { return nil }
        return parts.joined(separator: "/") + (path.hasSuffix("/") ? "/" : "")
    }
}
