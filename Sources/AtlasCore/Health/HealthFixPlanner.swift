import Foundation
import Yams

/// One change a Health fix makes, shown to the person before it runs.
public enum HealthFixOperation: Hashable, Sendable {
    /// Replaces a text file in the package. `before` is what the file held when the fix was planned;
    /// the fix refuses to run if it has changed since.
    case rewrite(path: String, before: String, after: String)
    /// Creates a pinned script at an unused path.
    case addScript(path: String, text: String)
    /// Moves a file or folder inside the package to the Trash.
    case trash(path: String)
}

/// Fixes Atlas can make to one skill folder, or to one broken link, without judgement calls.
public struct HealthFix: Identifiable, Sendable {
    public enum Target: String, Sendable, Hashable, Codable {
        /// A skill folder Atlas edits in place, after backing it up.
        case package
        /// A link in a skills folder whose target is gone. Atlas moves the link to the Trash.
        case brokenLink
    }

    public var id: String { folder.path }
    public let target: Target
    public let skillName: String
    /// The package folder, or the broken link itself.
    public let folder: URL
    /// The package's fingerprint when the fix was planned. Applying refuses if it changed.
    public let fingerprint: String?
    /// What will change, in plain words, one line each.
    public let changes: [String]
    public let operations: [HealthFixOperation]
    /// Findings revealed by the downloaded scripts, checked on the trial copy.
    public internal(set) var pinnedScriptFindings: [Finding] = []
    /// IDs of the findings this fix clears, checked by running the analysis on a trial copy.
    public let resolvedFindingIDs: Set<String>
    /// Health item IDs this fix clears completely.
    public internal(set) var resolvedItemIDs: Set<String> = []
    /// Health item IDs this fix improves, including items it clears only in part.
    public internal(set) var improvedItemIDs: Set<String> = []
}

/// Plans fixes for findings that have one right answer: settings-block mistakes the specification
/// defines, invisible characters, hidden comments and blanket command access.
///
/// Remote script pins are planned here only after the preview has fetched the script text.
enum HealthFixPlanner {
    /// Rules Atlas has a fix for. Health shows a Fix button only when an item has one of these.
    static let fixableRules: Set<FindingRule> = [
        .manifestByteOrderMark, .manifestYAMLError, .manifestMissingFrontmatter, .manifestMissingName, .manifestMissingDescription,
        .manifestInvalidName, .manifestNameTooLong, .manifestNameMismatch, .manifestDescriptionTooLong,
        .manifestCompatibilityLength, .manifestUnknownField, .manifestInvalidFieldType,
        .bidiControl, .invisibleTag, .zeroWidth, .hiddenComment, .unrestrictedShell, .interpreterShell,
    ]

    struct Plan {
        var changes: [String] = []
        var operations: [HealthFixOperation] = []
    }

    static let maxTextBytes = 2_000_000

    /// Plans changes for `findings` in the package at `root`. `folderName` is the name agents see.
    static func plan(root: URL, folderName: String, findings: [Finding],
                     pins: [HealthScriptPin: String] = [:], occupiedPaths: Set<String> = []) -> Plan {
        var plan = Plan()
        var files: [String: (before: String, after: String)] = [:]
        let byFile = Dictionary(grouping: findings.filter { $0.file != nil }) { $0.file! }
        var occupied = occupiedPaths
        var destinations: [URL: String] = [:]

        // Text files: invisible characters first (they keep line numbers), then hidden comments.
        for (path, fileFindings) in byFile.sorted(by: { $0.key < $1.key }) {
            guard let original = readText(root: root, path: path) else { continue }
            var text = original
            let pinned = pins.keys.filter { pin in
                pin.sourcePath == path && fileFindings.contains { $0.id == pin.findingID }
            }.sorted { $0.line < $1.line }
            if !pinned.isEmpty {
                var file = TextLines(original)
                for pin in pinned {
                    guard file.lines.indices.contains(pin.line - 1), file.lines[pin.line - 1].content == pin.sourceLine,
                          let command = ScriptPin.command(in: file, path: path, line: pin.line), command.url == pin.url,
                          let body = pins[pin] else { continue }
                    let destination: String
                    if let existing = destinations[pin.url] {
                        destination = existing
                    } else {
                        destination = ScriptPin.destination(for: pin.url, occupied: &occupied)
                        destinations[pin.url] = destination
                        plan.operations.append(.addScript(path: destination, text: ScriptPin.annotated(body, url: pin.url)))
                    }
                    let replacement: String
                    if path == "SKILL.md" {
                        replacement = "\(command.interpreter) \(destination)"
                    } else {
                        let parents = String(repeating: "../", count: path.split(separator: "/").count - 2)
                        let sibling = destination.dropFirst("scripts/".count)
                        replacement = "\(command.interpreter) \"$(dirname \"$0\")/\(parents)\(sibling)\""
                    }
                    file.lines[pin.line - 1].content.replaceSubrange(command.range, with: replacement)
                    let change = "Save the downloaded script as `\(destination)` and use it from `\(path)`"
                    if !plan.changes.contains(change) { plan.changes.append(change) }
                }
                text = file.text
            }
            let invisible = fileFindings.filter { [.bidiControl, .invisibleTag, .zeroWidth].contains($0.rule) }
            if !invisible.isEmpty, let stripped = stripInvisible(text, lines: Set(invisible.compactMap(\.line))) {
                text = stripped.text
                plan.changes.append("Remove \(stripped.count) invisible character\(stripped.count == 1 ? "" : "s") from `\(path)`")
            }
            let comments = fileFindings.filter { $0.rule == .hiddenComment }.compactMap { finding in finding.line.map { ($0, finding.evidence) } }
            if !comments.isEmpty, let removed = removeComments(text, flagged: comments) {
                text = removed.text
                plan.changes.append("Delete \(removed.count) hidden HTML comment\(removed.count == 1 ? "" : "s") from `\(path)`")
            }
            if text != original { files[path] = (original, text) }
        }

        // SKILL.md's settings block.
        let manifestFindings = byFile["SKILL.md"] ?? []
        if let original = files["SKILL.md"]?.after ?? readText(root: root, path: "SKILL.md") {
            var editor = ManifestEditor(text: original)
            for change in editor.apply(manifestFindings, folderName: folderName) { plan.changes.append(change) }
            if editor.text != original {
                files["SKILL.md"] = (files["SKILL.md"]?.before ?? original, editor.text)
            }
        }
        for (path, text) in files.sorted(by: { $0.key < $1.key }) {
            plan.operations.append(.rewrite(path: path, before: text.before, after: text.after))
        }

        return plan
    }

    /// Whether Atlas may have a fix for this finding, before planning one. Cheap, for showing a button.
    static func mayFix(_ finding: Finding) -> Bool {
        guard fixableRules.contains(finding.rule) else { return false }
        switch finding.rule {
        case .manifestInvalidFieldType: return finding.title.hasPrefix("`name`") || finding.title.hasPrefix("`description`")
        default: return true
        }
    }

    // MARK: Text

    static func readText(root: URL, path: String) -> String? {
        guard let data = try? PackageFileReader.read(root: root, path: path, limit: maxTextBytes) else { return nil }
        return decode(data)
    }

    /// UTF-8 text with a leading byte order mark kept: Foundation's decoder drops it silently, and
    /// then neither the BOM fix nor the changed-on-disk check could see it.
    static func decode(_ data: Data) -> String? {
        guard String(data: data, encoding: .utf8) != nil else { return nil }
        return String(decoding: data, as: UTF8.self)
    }

    /// Removes invisible characters on the given 1-based lines, keeping joiners that scripts and
    /// emoji need. Line endings are left as they are, and counted as the checks count them.
    static func stripInvisible(_ text: String, lines: Set<Int>) -> (text: String, count: Int)? {
        var count = 0
        var number = 1
        var output = String.UnicodeScalarView()
        let scalars = Array(text.unicodeScalars)
        for (index, scalar) in scalars.enumerated() {
            if scalar == "\n" || (scalar == "\r" && (index + 1 == scalars.count || scalars[index + 1] != "\n")) { number += 1 }
            if lines.contains(number), let kind = InvisibleCharacters.kind(of: scalar) {
                // A byte order mark at the very start is an encoding marker, handled on its own.
                let isLeadingMark = scalar == "\u{FEFF}" && index == 0
                let keep = isLeadingMark || (kind == .zeroWidth && SecurityScanner.isLegitimateJoiner(
                    scalar, before: index > 0 ? scalars[index - 1] : nil,
                    after: index + 1 < scalars.count ? scalars[index + 1] : nil))
                if !keep {
                    count += 1
                    continue
                }
            }
            output.append(scalar)
        }
        return count > 0 ? (String(output), count) : nil
    }

    /// Deletes each flagged HTML comment, found on the line where it opens. Like the check, it looks
    /// only outside code, so a comment written in a code span or a fenced block stays: that's an
    /// example, not hidden text. A comment that filled its lines takes them with it, so no blank
    /// gap is left behind.
    static func removeComments(_ text: String, flagged: [(line: Int, evidence: String?)]) -> (text: String, count: Int)? {
        var file = TextLines(text)
        var count = 0
        // Bottom up, so removing one comment doesn't move the lines of the next.
        for target in flagged.sorted(by: { $0.line > $1.line }) {
            let fenced = MarkdownLines(file.lines.map { Substring($0.content) }).lines.map(\.inFence)
            guard let comment = flaggedComment(in: file, fenced: fenced, line: target.line - 1, evidence: target.evidence) else { continue }
            file.remove(comment)
            count += 1
        }
        return count > 0 ? (file.text, count) : nil
    }

    /// The comment on line `index` the check flagged: the one whose text matches the finding's
    /// excerpt, or else the first that reads like hidden instructions.
    private static func flaggedComment(in file: TextLines, fenced: [Bool], line index: Int, evidence: String?) -> TextLines.Span? {
        guard file.lines.indices.contains(index), !fenced[index] else { return nil }
        func collapsed(_ text: String) -> String { text.split(whereSeparator: \.isWhitespace).joined(separator: " ") }
        let wanted = evidence.map { collapsed($0.hasSuffix("…") ? String($0.dropLast()) : $0) }
        var fallback: TextLines.Span?
        var from = file.lines[index].content.startIndex
        while let open = proseRange(of: "<!--", in: file.lines[index].content, from: from) {
            from = open.upperBound
            // The closing marker, on this line or a later one, also outside code.
            var body: [Substring] = []
            var line = index
            var searchFrom = open.upperBound
            var close: Range<String.Index>?
            while line < file.lines.count, !fenced[line] {
                let content = file.lines[line].content
                if let end = proseRange(of: "-->", in: content, from: searchFrom) {
                    body += proseParts(content).compactMap { clamp($0, searchFrom..<end.lowerBound) }.map { content[$0] }
                    close = end
                    break
                }
                body += proseParts(content).compactMap { clamp($0, searchFrom..<content.endIndex) }.map { content[$0] }
                line += 1
                searchFrom = line < file.lines.count ? file.lines[line].content.startIndex : searchFrom
            }
            guard let close else { return fallback }
            let span = TextLines.Span(startLine: index, start: open.lowerBound, endLine: line, end: close.upperBound)
            let text = collapsed(body.joined(separator: " "))
            if let wanted, Evidence.sanitize(text).hasPrefix(wanted) { return span }
            if fallback == nil, text.count >= 20, SecurityScanner.commentKeywords.matches(text) { fallback = span }
            if line > index { break }
            from = close.upperBound
        }
        return fallback
    }

    /// The parts of a line outside inline code spans, split on backticks the way the checks split them.
    static func proseParts(_ line: String) -> [Range<String.Index>] {
        var parts: [Range<String.Index>] = []
        var start = line.startIndex
        while let tick = line[start...].firstIndex(of: "`") {
            parts.append(start..<tick)
            start = line.index(after: tick)
        }
        parts.append(start..<line.endIndex)
        // Even parts are prose; a trailing unmatched backtick leaves the last part as prose too.
        return parts.enumerated().filter { $0.offset % 2 == 0 || $0.offset == parts.count - 1 }.map(\.element)
    }

    private static func proseRange(of marker: String, in line: String, from: String.Index) -> Range<String.Index>? {
        for part in proseParts(line) {
            guard let range = clamp(part, from..<line.endIndex), let found = line.range(of: marker, range: range) else { continue }
            return found
        }
        return nil
    }

    private static func clamp(_ range: Range<String.Index>, _ limit: Range<String.Index>) -> Range<String.Index>? {
        let lower = max(range.lowerBound, limit.lowerBound), upper = min(range.upperBound, limit.upperBound)
        return lower < upper ? lower..<upper : nil
    }
}

/// A text split into lines, each keeping its own ending, so an edit leaves the rest of a file's
/// line endings exactly as they were. `\r\n`, `\n` and a lone `\r` each end a line, as in the checks.
struct TextLines {
    struct Line: Equatable {
        var content: String
        /// Empty for the last line.
        var ending: String
    }

    /// From an opening position on one line to a closing position on the same or a later line.
    struct Span {
        let startLine: Int
        let start: String.Index
        let endLine: Int
        let end: String.Index
    }

    var lines: [Line]

    init(_ text: String) {
        var lines: [Line] = []
        let scalars = text.unicodeScalars
        var start = scalars.startIndex
        var index = start
        while index < scalars.endIndex {
            let scalar = scalars[index]
            guard scalar == "\n" || scalar == "\r" else {
                index = scalars.index(after: index)
                continue
            }
            var next = scalars.index(after: index)
            if scalar == "\r", next < scalars.endIndex, scalars[next] == "\n" { next = scalars.index(after: next) }
            lines.append(Line(content: String(String.UnicodeScalarView(scalars[start..<index])),
                              ending: String(String.UnicodeScalarView(scalars[index..<next]))))
            start = next
            index = next
        }
        lines.append(Line(content: String(String.UnicodeScalarView(scalars[start...])), ending: ""))
        self.lines = lines
    }

    var text: String { lines.map { $0.content + $0.ending }.joined() }

    /// The ending most lines use, for lines Atlas adds.
    var predominantEnding: String {
        let counts = Dictionary(grouping: lines.map(\.ending).filter { !$0.isEmpty }, by: { $0 }).mapValues(\.count)
        return counts.max { $0.value != $1.value ? $0.value < $1.value : $0.key > $1.key }?.key ?? "\n"
    }

    /// Removes the span. When nothing but spaces sits around it, its whole lines go too.
    mutating func remove(_ span: Span) {
        let first = lines[span.startLine], last = lines[span.endLine]
        let before = first.content[..<span.start], after = last.content[span.end...]
        let blank: (Substring) -> Bool = { $0.allSatisfy { $0 == " " || $0 == "\t" } }
        if blank(before), blank(after), span.endLine + 1 < lines.count || span.startLine > 0 {
            if span.endLine + 1 < lines.count {
                lines.removeSubrange(span.startLine...span.endLine)
            } else {
                // The last line: the line before it gives up its ending instead.
                lines.removeSubrange(span.startLine...span.endLine)
                lines[span.startLine - 1].ending = ""
            }
        } else {
            lines.replaceSubrange(span.startLine...span.endLine, with: [Line(content: String(before + after), ending: last.ending)])
        }
    }
}

// MARK: - SKILL.md settings block

/// Edits SKILL.md's settings block line by line, so comments, quoting and the order of other
/// fields stay as the author wrote them. Values Atlas writes are quoted only when YAML needs it.
struct ManifestEditor {
    private(set) var text: String

    init(text: String) {
        self.text = text
    }

    /// Applies the fix for each finding it knows, returning one description per change.
    mutating func apply(_ findings: [Finding], folderName: String) -> [String] {
        var changes: [String] = []
        let rules = Set(findings.map(\.rule))
        if rules.contains(.manifestByteOrderMark), text.hasPrefix("\u{FEFF}") {
            text.removeFirst()
            changes.append("Remove the invisible byte order mark at the start of SKILL.md")
        }
        let file = TextLines(text.hasPrefix("\u{FEFF}") ? String(text.dropFirst()) : text)
        let bom = text.hasPrefix("\u{FEFF}") ? "\u{FEFF}" : ""
        let (lines, frontmatter) = Self.split(file)
        let validFolderName = isInstallableSkillName(folderName) ? folderName : nil

        if rules.contains(.manifestMissingFrontmatter), frontmatter == nil {
            guard let name = validFolderName, let description = Self.description(fromBody: lines) else { return changes }
            let block = ["---", "name: \(SkillTemplate.yamlScalar(name))", "description: \(SkillTemplate.yamlScalar(description))", "---", ""]
            let ending = file.predominantEnding
            text = bom + block.map { $0 + ending }.joined() + file.text
            changes.append("Add a settings block with the name `\(name)` and a description from the instructions")
            return changes
        }
        guard let range = frontmatter else { return changes }
        var block = Array(lines[range])
        if rules.contains(.manifestYAMLError), let repaired = Self.quoteBrokenValues(in: block) {
            block = repaired.block
            changes += repaired.keys.map { "Put quotes around `\($0)` so it’s read as text" }
        }
        // The line editor can preserve neighboring fields only if it recognizes every key.
        // YAML also accepts quoted keys, flow mappings and explicitly marked complex keys.
        let values: [String: Any]
        if block.allSatisfy({ $0.trimmingCharacters(in: .whitespaces).isEmpty || $0.trimmingCharacters(in: .whitespaces).hasPrefix("#") }) {
            values = [:]
        } else {
            guard let node = try? Yams.compose(yaml: block.joined(separator: "\n")),
                  let mapping = node.mapping,
                  mapping.allSatisfy({ key, _ in
                      guard let mark = key.mark, mark.column == 1, block.indices.contains(mark.line - 1),
                            let name = key.scalar?.string else { return false }
                      return Self.topLevelKey(block[mark.line - 1]) == name
                  }),
                  let fields = SafeYAML.construct(node) as? [String: Any] else { return changes }
            values = fields
        }

        // Name: the specification requires it to match the folder, and the folder is what agents find.
        let nameRules: Set<FindingRule> = [.manifestMissingName, .manifestInvalidName, .manifestNameTooLong, .manifestNameMismatch]
        let nameFindings = findings.filter {
            nameRules.contains($0.rule) || ($0.rule == .manifestInvalidFieldType && $0.title.hasPrefix("`name`"))
        }
        if !nameFindings.isEmpty, let name = validFolderName, values["name"] as? String != name {
            Self.set("name", to: name, in: &block)
            changes.append(values["name"] == nil ? "Add `name: \(name)`, the folder’s name" : "Set `name` to `\(name)` so it matches the folder")
        }

        // Description: written from the instructions when it's missing, shortened when it's too long.
        let current = (values["description"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let needsDescription = findings.contains {
            $0.rule == .manifestMissingDescription || ($0.rule == .manifestInvalidFieldType && $0.title.hasPrefix("`description`"))
        }
        if needsDescription, current.isEmpty || !(values["description"] is String),
           let description = Self.description(fromBody: Array(lines[(range.upperBound + 1)...])) {
            Self.set("description", to: description, in: &block)
            changes.append("Add a description from the instructions’ first paragraph")
        } else if findings.contains(where: { $0.rule == .manifestDescriptionTooLong }), current.count > ManifestValidator.maxDescriptionLength {
            let shorter = Self.shorten(current, to: ManifestValidator.maxDescriptionLength)
            Self.set("description", to: shorter, in: &block)
            changes.append("Shorten the description from \(current.count) to \(shorter.count) characters, ending at a sentence")
        }

        if findings.contains(where: { $0.rule == .manifestCompatibilityLength }), let value = values["compatibility"] as? String {
            if value.trimmingCharacters(in: .whitespaces).isEmpty {
                Self.remove("compatibility", from: &block)
                changes.append("Remove the empty `compatibility` field")
            } else if value.count > ManifestValidator.maxCompatibilityLength {
                let shorter = Self.shorten(value, to: ManifestValidator.maxCompatibilityLength)
                Self.set("compatibility", to: shorter, in: &block)
                changes.append("Shorten `compatibility` to \(shorter.count) characters")
            }
        }

        // Unknown fields: the specification's place for custom values is `metadata`.
        let unknown = findings.filter { $0.rule == .manifestUnknownField }.compactMap { finding -> String? in
            guard let start = finding.title.firstIndex(of: "`"), let end = finding.title.lastIndex(of: "`"), start < end else { return nil }
            return String(finding.title[finding.title.index(after: start)..<end])
        }
        for key in unknown {
            guard let value = values[key], let scalar = Self.scalarText(value),
                  values["metadata"] == nil || values["metadata"] is [String: Any],
                  (values["metadata"] as? [String: Any])?[key] == nil else { continue }
            Self.remove(key, from: &block)
            Self.addMetadata(key, value: scalar, to: &block)
            changes.append("Move `\(key)` under `metadata`, where the specification keeps custom values")
        }

        // Blanket command access: drop the entries that pre-approve any command. The agent then
        // asks before it runs one, and every narrower permission stays.
        let blanket = Set(findings.filter { [.unrestrictedShell, .interpreterShell].contains($0.rule) }.compactMap(\.evidence))
        if !blanket.isEmpty, let tools = Self.toolList(values["allowed-tools"]) {
            let kept = tools.filter { !blanket.contains($0) }
            if kept.count < tools.count {
                if kept.isEmpty { Self.remove("allowed-tools", from: &block) } else { Self.set("allowed-tools", to: kept.joined(separator: " "), in: &block) }
                let removed = tools.filter(blanket.contains).map { "`\($0)`" }.joined(separator: ", ")
                changes.append("Stop pre-approving \(removed), so the agent asks before running commands")
            }
        }

        guard !changes.isEmpty || block != Array(lines[range]) else { return changes }
        // Lines Atlas kept keep their own endings; lines it wrote use the file's usual one.
        var endings = Dictionary(grouping: file.lines[range], by: \.content).mapValues { $0.map(\.ending) }
        let ending = file.predominantEnding
        let edited = block.map { content in
            let kept = endings[content]?.first
            if kept != nil { endings[content]?.removeFirst() }
            return TextLines.Line(content: content, ending: kept ?? ending)
        }
        var result = file
        result.lines.replaceSubrange(range, with: edited)
        text = bom + result.text
        return changes
    }

    /// The file's lines without line endings, and the range of settings lines between the `---`s.
    private static func split(_ file: TextLines) -> ([String], Range<Int>?) {
        let lines = file.lines.map(\.content)
        guard let first = lines.first, isFrontmatterDelimiter(first),
              let closing = lines.indices.dropFirst().first(where: { isFrontmatterDelimiter(lines[$0]) }) else { return (lines, nil) }
        return (lines, 1..<closing)
    }

    // MARK: Fields

    /// A top-level `key:` line and everything up to the next top-level key: indented lines, a list
    /// written at the key's own indentation (`- Bash`), and continuation lines of a plain value.
    private static func fieldRange(_ key: String, in block: [String]) -> Range<Int>? {
        guard let start = block.firstIndex(where: { topLevelKey($0) == key }) else { return nil }
        var end = start + 1
        while end < block.count, topLevelKey(block[end]) == nil { end += 1 }
        // Blank lines and comments just above the next key belong to that key; leave them in place.
        while end > start + 1, block[end - 1].allSatisfy(\.isWhitespace) || block[end - 1].hasPrefix("#") { end -= 1 }
        return start..<end
    }

    private static func topLevelKey(_ line: String) -> String? {
        guard let match = line.firstMatch(of: /^([A-Za-z0-9_][A-Za-z0-9_.\-]*)[ \t]*:(?:[ \t]|$)/) else { return nil }
        return String(match.1)
    }

    static func set(_ key: String, to value: String, in block: inout [String]) {
        let line = "\(key): \(SkillTemplate.yamlScalar(value))"
        if let range = fieldRange(key, in: block) {
            block.replaceSubrange(range, with: [line])
        } else {
            // Name and description go first, as in every example in the specification.
            let index = key == "name" ? 0 : key == "description" ? (fieldRange("name", in: block)?.upperBound ?? 0) : block.count
            block.insert(line, at: index)
        }
    }

    /// Quotes each value that stops the block from parsing, such as a description with `: ` in it.
    /// Nil unless every field then reads as the text the author typed, so a block that's broken in
    /// any other way stays as it is.
    static func quoteBrokenValues(in block: [String]) -> (block: [String], keys: [String])? {
        guard (try? Yams.compose(yaml: block.joined(separator: "\n"))) == nil else { return nil }
        var result = block
        var texts: [String: String] = [:]
        var keys: [String] = []
        for key in block.compactMap(topLevelKey) {
            guard let range = fieldRange(key, in: result),
                  (try? Yams.compose(yaml: result[range].joined(separator: "\n"))) == nil,
                  let text = brokenValue(key, lines: Array(result[range])) else { continue }
            result.replaceSubrange(range, with: ["\(key): \(quoted(text))"])
            texts[key] = text
            keys.append(key)
        }
        guard !keys.isEmpty,
              let node = try? Yams.compose(yaml: result.joined(separator: "\n")),
              let fields = SafeYAML.construct(node) as? [String: Any],
              texts.allSatisfy({ fields[$0.key] as? String == $0.value }) else { return nil }
        return (result, keys)
    }

    /// The text a person meant by a one-line value YAML can't read, or by a description that
    /// continues on indented lines. Nil when it could be anything else, such as a list.
    private static func brokenValue(_ key: String, lines: [String]) -> String? {
        let prose = key == "description"
        guard let colon = lines[0].firstIndex(of: ":") else { return nil }
        let rest = lines.dropFirst()
        guard rest.isEmpty || prose, rest.allSatisfy({ line in
            let text = line.trimmingCharacters(in: .whitespaces)
            return line.hasPrefix(" ") && !text.isEmpty && !text.hasPrefix("- ") && !text.hasPrefix("#")
        }) else { return nil }
        let parts = [String(lines[0][lines[0].index(after: colon)...])] + rest
        let value = parts.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.joined(separator: " ")
        guard let first = value.first, !"|>".contains(first) else { return nil }
        // A list, a mapping or a comment may be meant to be one. A description never is.
        guard prose || (!"[{&*!".contains(first) && !value.contains(" #")) else { return nil }
        guard first == "\"" || first == "'" else { return value }
        // Quotes inside quotes: the outer pair is the author's, the inner ones are text.
        guard rest.isEmpty, !value.contains("\\") else { return nil }
        guard value.count > 1, value.last == first else { return value.filter { $0 == first }.count > 1 ? value : nil }
        let inner = String(value.dropFirst().dropLast())
        // `"a" or "b"` starts and ends with a quote, but not the same pair.
        return inner.firstMatch(of: /^[^"']*["']\s[^"']*\s["'][^"']*$/) == nil ? inner : value
    }

    /// A one-line quoted scalar. Yams wraps long values, which would reflow the author's line.
    private static func quoted(_ text: String) -> String {
        text.contains("\"") || text.contains("\\")
            ? "'" + text.replacingOccurrences(of: "'", with: "''") + "'"
            : "\"" + text + "\""
    }

    static func remove(_ key: String, from block: inout [String]) {
        if let range = fieldRange(key, in: block) { block.removeSubrange(range) }
    }

    static func addMetadata(_ key: String, value: String, to block: inout [String]) {
        let entry = "\(key): \(SkillTemplate.yamlScalar(value))"
        if let range = fieldRange("metadata", in: block) {
            let indent = block[range].dropFirst().first { !$0.allSatisfy(\.isWhitespace) }
                .map { String($0.prefix { $0 == " " }) } ?? "  "
            block.insert((indent.isEmpty ? "  " : indent) + entry, at: range.upperBound)
        } else {
            block.append("metadata:")
            block.append("  " + entry)
        }
    }

    // MARK: Values

    static func scalarText(_ value: Any) -> String? {
        switch value {
        case let text as String: text
        case let flag as Bool: flag ? "true" : "false"
        case let number as Int: String(number)
        case let number as Double: String(number)
        default: nil
        }
    }

    static func toolList(_ value: Any?) -> [String]? {
        if let text = value as? String { return ManifestValidator.tokenizeTools(text) }
        if let list = value as? [Any] {
            let strings = list.compactMap { $0 as? String }
            guard strings.count == list.count else { return nil }
            return strings.flatMap(ManifestValidator.tokenizeTools)
        }
        return nil
    }

    /// Cuts at the last sentence end that fits, or the last word, with an ellipsis.
    static func shorten(_ text: String, to limit: Int) -> String {
        let flat = text.split(whereSeparator: \.isNewline).joined(separator: " ")
        guard flat.count > limit else { return flat }
        let head = String(flat.prefix(limit))
        if let end = head.lastIndex(where: { ".!?".contains($0) }), head.distance(from: head.startIndex, to: end) >= limit / 3 {
            return String(head[...end])
        }
        let words = String(flat.prefix(limit - 1))
        let cut = words.lastIndex(of: " ").map { String(words[..<$0]) } ?? words
        return cut.trimmingCharacters(in: CharacterSet(charactersIn: " ,;:-")) + "…"
    }

    /// The first paragraph of prose, without Markdown markup, as a description. Nil when the
    /// instructions start with nothing that reads as a sentence.
    static func description(fromBody lines: [String]) -> String? {
        var paragraph: [String] = []
        var inFence = false
        for raw in lines {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("```") || line.hasPrefix("~~~") { inFence.toggle(); if !paragraph.isEmpty { break }; continue }
            if inFence { continue }
            let structural = line.hasPrefix("#") || line.hasPrefix("<") || line.hasPrefix("|") || line.hasPrefix("---")
                || line.hasPrefix("- ") || line.hasPrefix("* ") || line.hasPrefix(">") || line.firstMatch(of: #/^\d+\. /#) != nil
            if line.isEmpty || structural {
                if !paragraph.isEmpty { break }
                continue
            }
            paragraph.append(line)
        }
        var text = paragraph.joined(separator: " ")
        text = text.replacing(/!?\[([^\]]*)\]\([^)]*\)/) { String($0.1) }
        text = text.replacing(/\*\*|__|`/, with: "")
        text = text.trimmingCharacters(in: .whitespaces)
        // At least a short sentence of the author's own words; Atlas doesn't invent a description.
        guard text.count >= 8, text.contains(" ") else { return nil }
        return shorten(text, to: ManifestValidator.maxDescriptionLength)
    }
}
