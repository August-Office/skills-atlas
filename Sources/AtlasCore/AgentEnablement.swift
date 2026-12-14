import Foundation

// Read-only readers for the settings that turn Codex plugins and Gemini CLI extensions on or off.
// Each reader answers nil when it can't be sure, so Atlas shows `unknown` rather than a guess.

// MARK: - Codex

/// Plugin and skill switches from Codex's user `config.toml`.
///
/// Checked against openai/codex (`codex-rs`, commit d18dddd):
/// - `[plugins."<plugin>@<marketplace>"] enabled = true|false`. A table without `enabled` takes
///   `[plugins._default] enabled`, else true. A plugin with no table isn't loaded from config
///   (it may still be a remote install), so Atlas can't say (`config/src/types.rs`,
///   `core-plugins/src/loader.rs`).
/// - `[features] plugins = false` turns every plugin off (`features/src/lib.rs`).
/// - With the remote catalog active (`features.remote_plugin`, on by default, plus a ChatGPT
///   sign-in), local `openai-curated` entries are dropped, so only `enabled = false` is certain.
/// - `[[skills.config]]` entries with `enabled` and either `name` or an absolute `path` to
///   SKILL.md; the last match wins. Plugin skills are named `<plugin manifest name>:<skill>`
///   (`config/src/skills_config.rs`, `ext/skills/src/loader/namespace.rs`).
/// - Only the active version of a cached plugin loads: `local` if present, else the highest
///   version, comparing SemVer when both parse and the names otherwise
///   (`core-plugin-common/src/installed.rs`).
struct CodexConfig {
    let root: [String: TOMLValue]

    init(root: [String: TOMLValue]) {
        self.root = root
    }

    init?(file: URL) {
        guard let data = readConfigFile(file, limit: 4 * 1_048_576),
              let text = String(data: data, encoding: .utf8),
              let root = try? TOMLReader.parse(text)
        else { return nil }
        self.root = root
    }

    /// `.enabled`, `.disabled`, or nil when the config doesn't settle it.
    func pluginState(_ identifier: String) -> SkillAvailability? {
        var features: [String: TOMLValue] = [:]
        if let value = root["features"] {
            guard case .table(let table) = value else { return nil }
            features = table
        }
        switch features["plugins"] {
        case nil, .bool(true)?: break
        case .bool(false)?: return .disabled
        default: return nil
        }
        guard case .table(let plugins)? = root["plugins"] else { return nil }
        // Codex reads the whole `[plugins]` table at once, so one bad `enabled` voids every entry.
        var defaultEnabled = true
        for (key, value) in plugins {
            guard case .table(let entry) = value else { return nil }
            switch entry["enabled"] {
            case nil: break // `_default` without `enabled` means true.
            case .bool(let flag)?: if key == "_default" { defaultEnabled = flag }
            default: return nil
            }
        }
        guard identifier != "_default", case .table(let entry)? = plugins[identifier] else { return nil }
        let enabled = if case .bool(let flag)? = entry["enabled"] { flag } else { defaultEnabled }
        guard enabled else { return .disabled }
        let marketplace = identifier.split(separator: "@", maxSplits: 1).dropFirst().first
        if marketplace == "openai-curated" {
            guard case .bool(false)? = features["remote_plugin"] else { return nil }
        }
        return .enabled
    }

    /// `[[skills.config]]` rules, or nil when an entry can't be read the way Codex reads it.
    func skillRules() -> [CodexSkillRule]? {
        guard let skills = root["skills"] else { return [] }
        guard case .table(let table) = skills else { return nil }
        guard let config = table["config"] else { return [] }
        guard case .array(let entries) = config else { return nil }
        var rules: [CodexSkillRule] = []
        for entry in entries {
            guard case .table(let fields) = entry, case .bool(let enabled)? = fields["enabled"] else { return nil }
            switch (fields["name"], fields["path"]) {
            case (.string(let name)?, nil):
                let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
                if !name.isEmpty { rules.append(CodexSkillRule(selector: .name(name), enabled: enabled)) }
            case (nil, .string(let path)?):
                // Codex resolves relative paths against the config folder; Atlas doesn't guess.
                guard path.hasPrefix("/") else { return nil }
                let canonical = URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL.path
                rules.append(CodexSkillRule(selector: .path(canonical), enabled: enabled))
            case (nil, nil), (.some, .some):
                continue // Codex ignores entries with neither or both selectors.
            default:
                return nil
            }
        }
        return rules
    }

    /// The cached version Codex loads for a plugin, or nil when Atlas can't rank the folders.
    static func activeVersion(in plugin: URL) -> String? {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: plugin.path) else { return nil }
        let versions = names.filter { name in
            guard !name.isEmpty, name != ".", name != "..",
                  name.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "-_.+".contains($0)) }),
                  let type = try? FileManager.default.attributesOfItem(atPath: plugin.appending(path: name).path)[.type] as? FileAttributeType
            else { return false }
            return type == .typeDirectory
        }
        if versions.contains("local") { return "local" }
        // Each name is parsed once: the checks below compare every pair.
        let parsed = versions.map { (name: $0, version: SemanticVersion($0)) }
        let sorted = parsed.sorted { compareVersions($0, $1) == .orderedAscending }
        // A mix of SemVer and other names may not sort consistently; give up rather than guess.
        for i in sorted.indices {
            for j in sorted.indices where j > i {
                guard let order = compareVersions(sorted[i], sorted[j]), order != .orderedDescending else { return nil }
            }
        }
        if let last = sorted.last, sorted.dropLast().contains(where: { compareVersions($0, last) == .orderedSame }) { return nil }
        return sorted.last?.name
    }

    /// Codex's `compare_plugin_versions`: SemVer when both names parse, else byte order.
    /// Nil when build metadata would decide, because Atlas doesn't model that ordering.
    private static func compareVersions(_ left: (name: String, version: SemanticVersion?),
                                        _ right: (name: String, version: SemanticVersion?)) -> ComparisonResult? {
        if let a = left.version, let b = right.version {
            if (a.hasBuild || b.hasBuild) { return nil }
            return a.compare(b)
        }
        let a = Array(left.name.utf8), b = Array(right.name.utf8)
        if a == b { return .orderedSame }
        return a.lexicographicallyPrecedes(b) ? .orderedAscending : .orderedDescending
    }
}

struct CodexSkillRule: Equatable, Sendable {
    enum Selector: Equatable, Sendable {
        /// Qualified name, such as `plugin:skill`.
        case name(String)
        /// Canonical path to SKILL.md.
        case path(String)
    }

    let selector: Selector
    let enabled: Bool
}

/// SemVer 2.0 precedence for `major.minor.patch[-pre][+build]`.
struct SemanticVersion {
    let core: [UInt64]
    let prerelease: [String]
    let hasBuild: Bool

    init?(_ text: String) {
        var rest = Substring(text)
        var build: Substring?
        if let plus = rest.firstIndex(of: "+") {
            build = rest[rest.index(after: plus)...]
            rest = rest[..<plus]
        }
        var pre: Substring?
        if let dash = rest.firstIndex(of: "-") {
            pre = rest[rest.index(after: dash)...]
            rest = rest[..<dash]
        }
        let fields = rest.split(separator: ".", omittingEmptySubsequences: false)
        guard fields.count == 3 else { return nil }
        var core: [UInt64] = []
        for field in fields {
            guard field.wholeMatch(of: /0|[1-9][0-9]*/) != nil, let number = UInt64(field) else { return nil }
            core.append(number)
        }
        var identifiers: [String] = []
        if let pre {
            for identifier in pre.split(separator: ".", omittingEmptySubsequences: false) {
                guard identifier.wholeMatch(of: /[0-9A-Za-z-]+/) != nil else { return nil }
                if identifier.allSatisfy(\.isNumber), identifier.count > 1, identifier.first == "0" { return nil }
                identifiers.append(String(identifier))
            }
        }
        if let build {
            for identifier in build.split(separator: ".", omittingEmptySubsequences: false) {
                guard identifier.wholeMatch(of: /[0-9A-Za-z-]+/) != nil else { return nil }
            }
        }
        self.core = core
        prerelease = identifiers
        hasBuild = build != nil
    }

    func compare(_ other: SemanticVersion) -> ComparisonResult {
        for (a, b) in zip(core, other.core) where a != b {
            return a < b ? .orderedAscending : .orderedDescending
        }
        switch (prerelease.isEmpty, other.prerelease.isEmpty) {
        case (true, true): return .orderedSame
        case (true, false): return .orderedDescending
        case (false, true): return .orderedAscending
        case (false, false): break
        }
        for (a, b) in zip(prerelease, other.prerelease) where a != b {
            switch (UInt64(a), UInt64(b)) {
            case let (x?, y?): return x < y ? .orderedAscending : .orderedDescending
            case (.some, nil): return .orderedAscending
            case (nil, .some): return .orderedDescending
            case (nil, nil): return Array(a.utf8).lexicographicallyPrecedes(Array(b.utf8)) ? .orderedAscending : .orderedDescending
            }
        }
        if prerelease.count == other.prerelease.count { return .orderedSame }
        return prerelease.count < other.prerelease.count ? .orderedAscending : .orderedDescending
    }
}

// MARK: - Gemini CLI

/// `extensions/extension-enablement.json`: `{"<extension name>": {"overrides": ["!/path/*", ...]}}`.
///
/// Checked against google-gemini/gemini-cli (commit 03862c4),
/// `packages/cli/src/config/extensions/extensionEnablement.ts`: extensions are on by default, and
/// the last override whose glob matches the folder Gemini runs in wins. `!` disables, a trailing
/// `*` covers subfolders. User scope writes the home folder, workspace scope the project folder.
/// A missing file means no overrides; a file that doesn't match the schema means Atlas can't tell.
struct GeminiEnablement {
    let overrides: [String: [String]]

    init(overrides: [String: [String]]) {
        self.overrides = overrides
    }

    /// Nil when the file exists but isn't valid.
    init?(file: URL) {
        guard exists(file) else {
            overrides = [:]
            return
        }
        guard let data = readConfigFile(file, limit: 1_048_576),
              let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        else { return nil }
        var overrides: [String: [String]] = [:]
        for (name, value) in object {
            guard let entry = value as? [String: Any],
                  let rules = entry["overrides"] as? [Any]
            else { return nil }
            let strings = rules.compactMap { $0 as? String }
            guard strings.count == rules.count else { return nil }
            overrides[name] = strings
        }
        self.overrides = overrides
    }

    /// Whether Gemini CLI treats the extension `name` as active when run in `folder`, or nil when a rule
    /// can't be evaluated.
    func isEnabled(_ name: String, in folder: String) -> Bool? {
        let path = Self.withSlashes(folder)
        var enabled = true
        for rule in overrides[name] ?? [] {
            let disable = rule.hasPrefix("!")
            guard let regex = Self.regex(disable ? String(rule.dropFirst()) : rule) else { return nil }
            if regex.firstMatch(in: path, range: NSRange(path.startIndex..., in: path)) != nil {
                enabled = !disable
            }
        }
        return enabled
    }

    static func withSlashes(_ path: String) -> String {
        var result = path.replacingOccurrences(of: "\\", with: "/")
        if !result.hasPrefix("/") { result = "/" + result }
        if !result.hasSuffix("/") { result += "/" }
        return result
    }

    /// Gemini's `globToRegex`: every `*`, with the `/` before it if any, becomes an optional
    /// `(/.*)?` group; everything else is literal; the match is anchored at both ends.
    static func regex(_ glob: String) -> NSRegularExpression? {
        var pattern = "^"
        var literal = ""
        var characters = Array(glob)[...]
        while let character = characters.popFirst() {
            if character == "/", characters.first == "*" {
                characters.removeFirst()
                pattern += NSRegularExpression.escapedPattern(for: literal) + "(/.*)?"
                literal = ""
            } else if character == "*" {
                pattern += NSRegularExpression.escapedPattern(for: literal) + "(.*)?"
                literal = ""
            } else {
                literal.append(character)
            }
        }
        pattern += NSRegularExpression.escapedPattern(for: literal) + "$"
        return try? NSRegularExpression(pattern: pattern)
    }
}

/// The parts of Gemini CLI `settings.json` that can hide extension skills.
///
/// Checked against `packages/cli/src/config/settingsSchema.ts`, `config.ts` and
/// `extension-manager.ts`: `skills.enabled`, `admin.skills.enabled` and `admin.extensions.enabled`
/// turn skills or extensions off; `skills.disabled` lists skill names (case-insensitive);
/// `security.allowedExtensions` and `security.blockGitExtensions` can stop an extension loading,
/// which depends on its install source, so Atlas reports those as unknown.
struct GeminiSettings {
    enum Verdict: Equatable {
        case allowed(disabledSkills: Set<String>)
        case disabled
        case unknown
    }

    /// Settings files from lowest to highest precedence. Missing files are skipped.
    static func verdict(files: [URL]) -> Verdict {
        var skillsEnabled: [Bool] = []
        var disabled = Set<String>()
        for file in files where exists(file) {
            guard let data = readConfigFile(file, limit: 1_048_576),
                  let object = (try? JSONSerialization.jsonObject(with: data, options: [.json5Allowed])) as? [String: Any]
            else { return .unknown }
            let skills = object["skills"] as? [String: Any]
            let admin = object["admin"] as? [String: Any]
            let security = object["security"] as? [String: Any]
            guard (object["skills"] == nil) == (skills == nil), (object["admin"] == nil) == (admin == nil),
                  (object["security"] == nil) == (security == nil)
            else { return .unknown }
            if let enabled = skills?["enabled"] {
                guard let flag = enabled as? Bool else { return .unknown }
                skillsEnabled.append(flag)
            }
            for key in ["skills", "extensions"] {
                if let section = admin?[key] as? [String: Any], let enabled = section["enabled"] {
                    guard let flag = enabled as? Bool else { return .unknown }
                    if !flag { return .disabled }
                }
            }
            if let names = skills?["disabled"] {
                guard let list = names as? [Any] else { return .unknown }
                disabled.formUnion(list.compactMap { ($0 as? String)?.lowercased() })
            }
            if let allowed = security?["allowedExtensions"], (allowed as? [Any])?.isEmpty != true { return .unknown }
            if let block = security?["blockGitExtensions"], (block as? Bool) != false { return .unknown }
        }
        if let last = skillsEnabled.last, !last {
            // A later file can turn skills back on only if Gemini trusts it, which Atlas can't check.
            return skillsEnabled.allSatisfy { !$0 } ? .disabled : .unknown
        }
        if skillsEnabled.contains(false) { return .unknown }
        return .allowed(disabledSkills: disabled)
    }
}

// MARK: - Per-skill switches

/// Settings that turn single skills off on top of a plugin's or extension's state.
enum SkillSwitches: Sendable {
    /// Codex `[[skills.config]]`. `namespace` is the plugin manifest name.
    case codex(namespace: String?, rules: [CodexSkillRule])
    /// Gemini CLI `skills.disabled`, lowercased.
    case gemini(disabled: Set<String>)
    /// The agent has per-skill settings Atlas can't evaluate.
    case unreadable

    /// Narrows an `enabled` state; other states pass through.
    func availability(_ base: SkillAvailability, name: String, file: URL) -> SkillAvailability {
        guard base == .enabled else { return base }
        switch self {
        case .unreadable:
            return .unknown
        case .gemini(let disabled):
            return disabled.contains(name.lowercased()) ? .disabled : base
        case .codex(let namespace, let rules):
            let path = file.resolvingSymlinksInPath().standardizedFileURL.path
            var enabled = true
            for rule in rules {
                switch rule.selector {
                case .path(let selected):
                    if selected == path { enabled = rule.enabled }
                case .name(let selected):
                    guard let namespace else { return .unknown }
                    if selected == "\(namespace):\(name)" { enabled = rule.enabled }
                }
            }
            return enabled ? base : .disabled
        }
    }
}

// MARK: - TOML

/// The values Atlas needs from TOML. Numbers and dates are kept as `other`.
enum TOMLValue: Equatable, Sendable {
    case string(String)
    case bool(Bool)
    case array([TOMLValue])
    case table([String: TOMLValue])
    case other
}

struct TOMLError: Error {
    let line: Int
    let message: String
}

/// A small TOML 1.0 reader: tables, arrays of tables, dotted and quoted keys, inline tables,
/// arrays, all four string forms and comments. It rejects duplicate keys and tables like TOML does.
/// It doesn't check number or date syntax beyond the characters they may contain.
struct TOMLReader {
    private var bytes: [UInt8]
    private var index = 0
    private var line = 1
    private var root: [String: TOMLValue] = [:]
    /// Tables opened with a `[header]` or inline, which TOML forbids extending again.
    private var closed: Set<[String]> = []
    /// Tables a `[header]` defined; each may be defined once.
    private var defined: Set<[String]> = []

    static func parse(_ text: String) throws -> [String: TOMLValue] {
        var reader = TOMLReader(bytes: Array(text.utf8))
        try reader.document()
        return reader.root
    }

    private init(bytes: [UInt8]) {
        self.bytes = bytes
        if bytes.starts(with: [0xEF, 0xBB, 0xBF]) { index = 3 }
    }

    private var current: UInt8? { index < bytes.count ? bytes[index] : nil }
    private func peek(_ offset: Int) -> UInt8? { index + offset < bytes.count ? bytes[index + offset] : nil }

    private func fail(_ message: String) -> TOMLError { TOMLError(line: line, message: message) }

    private mutating func document() throws {
        var table: [String] = []
        while true {
            skipBlank()
            guard let byte = current else { return }
            switch byte {
            case UInt8(ascii: "\n"):
                index += 1; line += 1
            case UInt8(ascii: "\r") where peek(1) == UInt8(ascii: "\n"):
                index += 2; line += 1
            case UInt8(ascii: "#"):
                try skipComment()
            case UInt8(ascii: "["):
                if peek(1) == UInt8(ascii: "[") {
                    index += 2
                    skipBlank()
                    let path = try key()
                    skipBlank()
                    guard current == UInt8(ascii: "]"), peek(1) == UInt8(ascii: "]") else { throw fail("Expected ]]") }
                    index += 2
                    try appendArrayTable(path)
                    table = path
                } else {
                    index += 1
                    skipBlank()
                    let path = try key()
                    skipBlank()
                    guard current == UInt8(ascii: "]") else { throw fail("Expected ]") }
                    index += 1
                    try defineTable(path)
                    table = path
                }
                try endOfLine()
            default:
                let path = try key()
                skipBlank()
                guard current == UInt8(ascii: "=") else { throw fail("Expected =") }
                index += 1
                skipBlank()
                let value = try self.value()
                try assign(value, at: path, under: table)
                try endOfLine()
            }
        }
    }

    // MARK: Structure

    /// Resolves a header path to concrete keys, stepping into the last element of arrays of tables.
    private func resolve(_ path: [String], in table: [String: TOMLValue], prefix: [String] = []) -> [String] {
        guard let first = path.first else { return prefix }
        let here = prefix + [first]
        if case .array(let items)? = table[first], case .table(let last)? = items.last {
            return resolve(Array(path.dropFirst()), in: last, prefix: here + ["\(items.count - 1)"])
        }
        if case .table(let inner)? = table[first] {
            return resolve(Array(path.dropFirst()), in: inner, prefix: here)
        }
        return here + path.dropFirst()
    }

    /// Whether `path` is, or lies inside, an inline table or a static array.
    private func isClosed(_ path: [String]) -> Bool {
        (1...max(path.count, 1)).contains { closed.contains(Array(path.prefix($0))) }
    }

    private mutating func defineTable(_ path: [String]) throws {
        let concrete = resolve(path, in: root)
        guard !isClosed(concrete) else { throw fail("Table already closed") }
        guard defined.insert(concrete).inserted else { throw fail("Table defined twice") }
        try Self.update(&root, path: path, line: line) { value in
            switch value {
            case nil: value = .table([:])
            case .table?: break
            default: throw TOMLError(line: 0, message: "Key is not a table")
            }
        }
    }

    private mutating func appendArrayTable(_ path: [String]) throws {
        guard !isClosed(resolve(path, in: root)) else { throw fail("Array is static") }
        try Self.update(&root, path: path, line: line) { value in
            switch value {
            case nil: value = .array([.table([:])])
            case .array(var items)? where items.allSatisfy({ if case .table = $0 { true } else { false } }) && !items.isEmpty:
                items.append(.table([:]))
                value = .array(items)
            default: throw TOMLError(line: 0, message: "Key is not an array of tables")
            }
        }
    }

    private mutating func assign(_ value: TOMLValue, at key: [String], under table: [String]) throws {
        let concrete = resolve(table + key, in: root)
        // Dotted keys may not reach into an inline table or a static array.
        guard !isClosed(concrete) else { throw fail("Key extends a closed table") }
        try Self.update(&root, path: table + key, line: line) { slot in
            guard slot == nil else { throw TOMLError(line: 0, message: "Duplicate key") }
            slot = value
        }
        for length in (resolve(table, in: root).count + 1)..<concrete.count {
            defined.insert(Array(concrete.prefix(length)))
        }
        switch value {
        case .table, .array: closeInline(value, at: concrete)
        default: break
        }
    }

    private mutating func closeInline(_ value: TOMLValue, at path: [String]) {
        closed.insert(path)
        if case .table(let fields) = value {
            for (key, inner) in fields { closeInline(inner, at: path + [key]) }
        }
    }

    /// Walks `path`, creating tables, and stepping into the last table of arrays of tables.
    private static func update(_ table: inout [String: TOMLValue], path: [String], line: Int,
                               _ body: (inout TOMLValue?) throws -> Void) throws {
        guard let first = path.first else { return }
        if path.count == 1 {
            do { try body(&table[first]) } catch let error as TOMLError { throw TOMLError(line: line, message: error.message) }
            return
        }
        let rest = Array(path.dropFirst())
        switch table[first] {
        case nil:
            var inner: [String: TOMLValue] = [:]
            try update(&inner, path: rest, line: line, body)
            table[first] = .table(inner)
        case .table(var inner)?:
            try update(&inner, path: rest, line: line, body)
            table[first] = .table(inner)
        case .array(var items)?:
            guard case .table(var inner)? = items.last else { throw TOMLError(line: line, message: "Key is not a table") }
            try update(&inner, path: rest, line: line, body)
            items[items.count - 1] = .table(inner)
            table[first] = .array(items)
        default:
            throw TOMLError(line: line, message: "Key is not a table")
        }
    }

    // MARK: Lexing

    private mutating func skipBlank() {
        while let byte = current, byte == UInt8(ascii: " ") || byte == UInt8(ascii: "\t") { index += 1 }
    }

    private mutating func skipComment() throws {
        while let byte = current, byte != UInt8(ascii: "\n") {
            if byte == UInt8(ascii: "\r"), peek(1) == UInt8(ascii: "\n") { break }
            if byte < 0x20 && byte != UInt8(ascii: "\t") || byte == 0x7F { throw fail("Control character in comment") }
            index += 1
        }
    }

    private mutating func endOfLine() throws {
        skipBlank()
        if current == UInt8(ascii: "#") { try skipComment() }
        switch current {
        case nil: return
        case UInt8(ascii: "\n"): index += 1; line += 1
        case UInt8(ascii: "\r") where peek(1) == UInt8(ascii: "\n"): index += 2; line += 1
        default: throw fail("Expected end of line")
        }
    }

    /// Skips whitespace, newlines and comments inside arrays.
    private mutating func skipArraySpace() throws {
        while let byte = current {
            switch byte {
            case UInt8(ascii: " "), UInt8(ascii: "\t"): index += 1
            case UInt8(ascii: "\n"): index += 1; line += 1
            case UInt8(ascii: "\r") where peek(1) == UInt8(ascii: "\n"): index += 2; line += 1
            case UInt8(ascii: "#"): try skipComment()
            default: return
            }
        }
    }

    private mutating func key() throws -> [String] {
        var parts: [String] = []
        while true {
            skipBlank()
            switch current {
            case UInt8(ascii: "\"")?:
                guard peek(1) != UInt8(ascii: "\"") || peek(2) != UInt8(ascii: "\"") else { throw fail("Multi-line key") }
                parts.append(try basicString())
            case UInt8(ascii: "'")?:
                guard peek(1) != UInt8(ascii: "'") || peek(2) != UInt8(ascii: "'") else { throw fail("Multi-line key") }
                parts.append(try literalString())
            default:
                let start = index
                while let byte = current, Self.isBareKey(byte) { index += 1 }
                guard index > start else { throw fail("Expected a key") }
                parts.append(String(decoding: bytes[start..<index], as: UTF8.self))
            }
            skipBlank()
            guard current == UInt8(ascii: ".") else { return parts }
            index += 1
        }
    }

    private static func isBareKey(_ byte: UInt8) -> Bool {
        (byte >= 0x41 && byte <= 0x5A) || (byte >= 0x61 && byte <= 0x7A) || (byte >= 0x30 && byte <= 0x39)
            || byte == UInt8(ascii: "_") || byte == UInt8(ascii: "-")
    }

    private mutating func value() throws -> TOMLValue {
        switch current {
        case UInt8(ascii: "\"")?:
            if peek(1) == UInt8(ascii: "\""), peek(2) == UInt8(ascii: "\"") { return .string(try multilineBasicString()) }
            return .string(try basicString())
        case UInt8(ascii: "'")?:
            if peek(1) == UInt8(ascii: "'"), peek(2) == UInt8(ascii: "'") { return .string(try multilineLiteralString()) }
            return .string(try literalString())
        case UInt8(ascii: "[")?:
            index += 1
            var items: [TOMLValue] = []
            while true {
                try skipArraySpace()
                if current == UInt8(ascii: "]") { index += 1; return .array(items) }
                items.append(try value())
                try skipArraySpace()
                if current == UInt8(ascii: ",") { index += 1; continue }
                guard current == UInt8(ascii: "]") else { throw fail("Expected , or ] in array") }
                index += 1
                return .array(items)
            }
        case UInt8(ascii: "{")?:
            index += 1
            var table: [String: TOMLValue] = [:]
            skipBlank()
            if current == UInt8(ascii: "}") { index += 1; return .table(table) }
            while true {
                let path = try key()
                skipBlank()
                guard current == UInt8(ascii: "=") else { throw fail("Expected = in inline table") }
                index += 1
                skipBlank()
                let item = try value()
                try Self.update(&table, path: path, line: line) { slot in
                    guard slot == nil else { throw TOMLError(line: 0, message: "Duplicate key") }
                    slot = item
                }
                skipBlank()
                if current == UInt8(ascii: ",") { index += 1; skipBlank(); continue }
                guard current == UInt8(ascii: "}") else { throw fail("Expected , or } in inline table") }
                index += 1
                return .table(table)
            }
        default:
            let start = index
            while let byte = current, Self.isScalar(byte) { index += 1 }
            // A date and time may be separated by one space: 1979-05-27 07:32:00Z.
            if current == UInt8(ascii: " "), index - start == 10, let next = peek(1), next >= 0x30, next <= 0x39 {
                index += 1
                while let byte = current, Self.isScalar(byte) { index += 1 }
            }
            let token = String(decoding: bytes[start..<index], as: UTF8.self)
            switch token {
            case "true": return .bool(true)
            case "false": return .bool(false)
            case "": throw fail("Expected a value")
            default:
                guard token.wholeMatch(of: /[+-]?(inf|nan)|[+-]?[0-9][0-9A-Za-z_+\-.: ]*|0[xob][0-9A-Fa-f_]+/) != nil
                else { throw fail("Unknown value") }
                return .other
            }
        }
    }

    private static func isScalar(_ byte: UInt8) -> Bool {
        isBareKey(byte) || byte == UInt8(ascii: "+") || byte == UInt8(ascii: ".") || byte == UInt8(ascii: ":")
    }

    private mutating func basicString() throws -> String {
        index += 1
        var out: [UInt8] = []
        while true {
            guard let byte = current else { throw fail("Unterminated string") }
            switch byte {
            case UInt8(ascii: "\""):
                index += 1
                return String(decoding: out, as: UTF8.self)
            case UInt8(ascii: "\\"):
                try escape(into: &out)
            case UInt8(ascii: "\n"), UInt8(ascii: "\r"):
                throw fail("Newline in string")
            default:
                out.append(byte); index += 1
            }
        }
    }

    private mutating func literalString() throws -> String {
        index += 1
        let start = index
        while let byte = current, byte != UInt8(ascii: "'") {
            if byte == UInt8(ascii: "\n") || byte == UInt8(ascii: "\r") { throw fail("Newline in string") }
            index += 1
        }
        guard current != nil else { throw fail("Unterminated string") }
        defer { index += 1 }
        return String(decoding: bytes[start..<index], as: UTF8.self)
    }

    private mutating func multilineBasicString() throws -> String {
        index += 3
        skipLeadingNewline()
        var out: [UInt8] = []
        while true {
            guard let byte = current else { throw fail("Unterminated string") }
            if byte == UInt8(ascii: "\""), peek(1) == UInt8(ascii: "\""), peek(2) == UInt8(ascii: "\"") {
                // Up to two quotes may sit right before the closing delimiter.
                var extra = 0
                while extra < 2, peek(3 + extra) == UInt8(ascii: "\"") { extra += 1 }
                out += Array(repeating: UInt8(ascii: "\""), count: extra)
                index += 3 + extra
                return String(decoding: out, as: UTF8.self)
            }
            if byte == UInt8(ascii: "\\") {
                // A backslash at the end of a line trims the newline and the whitespace after it.
                var probe = index + 1
                while probe < bytes.count, bytes[probe] == UInt8(ascii: " ") || bytes[probe] == UInt8(ascii: "\t") { probe += 1 }
                if probe < bytes.count, bytes[probe] == UInt8(ascii: "\n") || bytes[probe] == UInt8(ascii: "\r") {
                    index = probe
                    while let next = current, [UInt8(ascii: " "), UInt8(ascii: "\t"), UInt8(ascii: "\n"), UInt8(ascii: "\r")].contains(next) {
                        if next == UInt8(ascii: "\n") { line += 1 }
                        index += 1
                    }
                    continue
                }
                try escape(into: &out)
                continue
            }
            if byte == UInt8(ascii: "\n") { line += 1 }
            out.append(byte); index += 1
        }
    }

    private mutating func multilineLiteralString() throws -> String {
        index += 3
        skipLeadingNewline()
        var out: [UInt8] = []
        while true {
            guard let byte = current else { throw fail("Unterminated string") }
            if byte == UInt8(ascii: "'"), peek(1) == UInt8(ascii: "'"), peek(2) == UInt8(ascii: "'") {
                var extra = 0
                while extra < 2, peek(3 + extra) == UInt8(ascii: "'") { extra += 1 }
                out += Array(repeating: UInt8(ascii: "'"), count: extra)
                index += 3 + extra
                return String(decoding: out, as: UTF8.self)
            }
            if byte == UInt8(ascii: "\n") { line += 1 }
            out.append(byte); index += 1
        }
    }

    private mutating func skipLeadingNewline() {
        if current == UInt8(ascii: "\n") { index += 1; line += 1 }
        else if current == UInt8(ascii: "\r"), peek(1) == UInt8(ascii: "\n") { index += 2; line += 1 }
    }

    private mutating func escape(into out: inout [UInt8]) throws {
        index += 1
        guard let byte = current else { throw fail("Unterminated escape") }
        index += 1
        let simple: [UInt8: UInt8] = [
            UInt8(ascii: "b"): 0x08, UInt8(ascii: "t"): 0x09, UInt8(ascii: "n"): 0x0A, UInt8(ascii: "f"): 0x0C,
            UInt8(ascii: "r"): 0x0D, UInt8(ascii: "e"): 0x1B, UInt8(ascii: "\""): 0x22, UInt8(ascii: "\\"): 0x5C
        ]
        if let mapped = simple[byte] { out.append(mapped); return }
        let digits = byte == UInt8(ascii: "u") ? 4 : byte == UInt8(ascii: "U") ? 8 : byte == UInt8(ascii: "x") ? 2 : 0
        guard digits > 0, index + digits <= bytes.count,
              let code = UInt32(String(decoding: bytes[index..<index + digits], as: UTF8.self), radix: 16),
              let scalar = Unicode.Scalar(code)
        else { throw fail("Invalid escape") }
        index += digits
        out += Array(String(Character(scalar)).utf8)
    }
}
