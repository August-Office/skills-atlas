import Foundation

/// A pasted Skills CLI install command, such as `npx skills@latest add emilkowalski/skills`.
///
/// Atlas only reads the command. It never runs `npx` or any other program: the source is listed
/// and reviewed like any other GitHub or git link, and the selected skills and agents become the
/// review's starting choices.
///
/// Accepted runners: `npx`, `pnpx`, `bunx`, `pnpm dlx`, `yarn dlx`, `bun x`, or a bare `skills`.
/// Accepted sources follow the CLI: `owner/repo`, `owner/repo/path`, `github:owner/repo`,
/// `owner/repo@skill`, `owner/repo@v1.2.3` or `@<commit>` (a pin), `owner/repo#ref`,
/// GitHub URLs, websites with a discovery index, and other git URLs. Local paths are not accepted;
/// choose the folder instead.
public struct SkillsCLICommand: Hashable, Sendable {
    public let source: SourceAddress
    /// Skill names from `--skill`/`-s` or `owner/repo@skill`. Empty, or `*`, means every skill.
    public let skills: [String]
    /// Agents from `--agent`/`-a` that Atlas manages.
    public let agents: [Agent]
    /// `--agent` names Atlas doesn't manage, shown so nothing is dropped silently.
    public let unknownAgents: [String]
    /// `-g`/`--global`: the CLI installs to personal folders instead of the current project.
    public let global: Bool

    public var selectsAllSkills: Bool { skills.isEmpty || skills.contains("*") }

    public enum ParseError: LocalizedError, Equatable {
        case notAnAddCommand
        case shellSyntax
        case missingSource
        case localPath
        case unsupportedSource(String)
        case missingValue(String)

        public var errorDescription: String? {
            switch self {
            case .notAnAddCommand: "Paste a Skills CLI command such as npx skills add owner/repo."
            case .shellSyntax: "Paste only the skills add command, without other shell commands."
            case .missingSource: "This command doesn’t name a source. Add one, for example npx skills add owner/repo."
            case .localPath: "Atlas can’t read a local path from a command. Use Choose Folder… instead."
            case .unsupportedSource(let source): "Atlas can’t read “\(source)”. Use a GitHub repository, a website or a git URL."
            case .missingValue(let option): "\(option) needs a value."
            }
        }
    }

    /// True when the text looks like a command rather than a link, so callers can route it here.
    public static func looksLikeCommand(_ text: String) -> Bool {
        let first = text.trimmingCharacters(in: .whitespacesAndNewlines)
            .drop { $0 == "$" || $0 == ">" || $0 == " " }
            .split(separator: " ", maxSplits: 1).first.map(String.init)?.lowercased() ?? ""
        return ["npx", "pnpx", "bunx", "pnpm", "yarn", "bun", "skills"].contains(first) || first.hasPrefix("skills@")
    }

    public init(_ text: String) throws(ParseError) {
        var line = text.trimmingCharacters(in: .whitespacesAndNewlines)
        // A copied terminal prompt.
        while let first = line.first, first == "$" || first == ">" { line = String(line.dropFirst()).trimmingCharacters(in: .whitespaces) }
        let words = try Self.words(line)
        var index = 0

        func next() -> String? { index < words.count ? words[index] : nil }

        // Runner and its own flags (`npx -y`, `npx --yes`, `pnpm dlx`, `bun x`).
        switch next()?.lowercased() {
        case "npx", "pnpx", "bunx":
            index += 1
        case "pnpm", "yarn":
            index += 1
            guard next()?.lowercased() == "dlx" else { throw .notAnAddCommand }
            index += 1
        case "bun":
            index += 1
            guard next()?.lowercased() == "x" else { throw .notAnAddCommand }
            index += 1
        default:
            break
        }
        while let word = next(), word.hasPrefix("-") { index += 1 }
        guard let package = next()?.lowercased(), package == "skills" || package.hasPrefix("skills@") else { throw .notAnAddCommand }
        index += 1
        guard next()?.lowercased() == "add" else {
            throw .notAnAddCommand
        }
        index += 1

        var sourceText: String?
        var skills: [String] = []
        var agentNames: [String] = []
        var global = false

        /// Values after a variadic option, up to the next option.
        func values(for option: String) throws(ParseError) -> [String] {
            var found: [String] = []
            while let word = next(), !word.hasPrefix("-") || word == "-" {
                found.append(word)
                index += 1
            }
            guard !found.isEmpty else { throw .missingValue(option) }
            return found
        }

        while let word = next() {
            index += 1
            if let equals = word.firstIndex(of: "="), word.hasPrefix("--") {
                let name = String(word[..<equals]), value = String(word[word.index(after: equals)...])
                switch name {
                case "--skill": skills.append(value)
                case "--agent": agentNames.append(value)
                default: break
                }
                continue
            }
            switch word {
            case "-s", "--skill": skills += try values(for: word)
            case "-a", "--agent": agentNames += try values(for: word)
            case "-g", "--global": global = true
            case "--rename": _ = try values(for: word)
            default:
                if word.hasPrefix("-") { continue } // -y, --yes, --all, --copy, --list and future flags
                if sourceText == nil { sourceText = word } // Later positionals are ignored, like the CLI.
            }
        }

        guard let sourceText, !sourceText.isEmpty else { throw .missingSource }
        let (source, pinnedSkill) = try Self.source(sourceText)
        if let pinnedSkill { skills.insert(pinnedSkill, at: 0) }
        self.source = source
        var seen = Set<String>()
        self.skills = skills.filter { seen.insert($0).inserted }
        var agents: [Agent] = [], unknown: [String] = []
        for name in agentNames {
            if let agent = Self.agentNames[name.lowercased()] {
                if !agents.contains(agent) { agents.append(agent) }
            } else if !unknown.contains(name) {
                unknown.append(name)
            }
        }
        self.agents = agents
        self.unknownAgents = unknown
        self.global = global
    }

    /// Skills CLI `--agent` names for the agents Atlas manages.
    static let agentNames: [String: Agent] = [
        "claude-code": .claude, "codex": .codex, "cursor": .cursor, "gemini-cli": .gemini,
        "opencode": .openCode, "github-copilot": .copilot, "windsurf": .devin, "devin": .devin,
        "cline": .cline, "roo": .roo, "continue": .continueDev, "amp": .amp, "kiro-cli": .kiro,
        "droid": .factory, "goose": .goose, "trae": .trae, "trae-cn": .trae, "qwen-code": .qwen,
        "augment": .augment, "antigravity": .antigravity, "antigravity-cli": .antigravity, "pi": .pi,
        "openhands": .openHands, "zed": .zed, "grok": .grokCLI, "openclaw": .openClaw, "warp": .warp,
        "crush": .crush, "kilo": .kilo, "junie": .junie,
    ]

    /// Reads the source the way the CLI does, returning a skill named with `@` when there is one.
    static func source(_ text: String) throws(ParseError) -> (SourceAddress, String?) {
        if text.hasPrefix(".") || text.hasPrefix("/") || text.hasPrefix("~") { throw .localPath }
        var text = text
        if text.lowercased().hasPrefix("github:") { text.removeFirst("github:".count) }

        // `#ref` and `#ref@skill` fragments.
        var ref: String?, skill: String?
        if let hash = text.firstIndex(of: "#") {
            let fragment = String(text[text.index(after: hash)...])
            text = String(text[..<hash])
            if let at = fragment.firstIndex(of: "@") {
                ref = String(fragment[..<at]).removingPercentEncoding
                skill = String(fragment[fragment.index(after: at)...]).removingPercentEncoding
            } else {
                ref = fragment.removingPercentEncoding
            }
            if ref?.isEmpty == true { ref = nil }
            if skill?.isEmpty == true { skill = nil }
        }

        let lower = text.lowercased()
        if lower.hasPrefix("https://") || lower.hasPrefix("http://") || lower.hasPrefix("github.com/") || lower.hasPrefix("www.github.com/") {
            if let reference = GitHubReference(text) {
                return (.github(Self.pinned(reference, ref: ref)), skill)
            }
            if lower.contains("github.com/") { throw .unsupportedSource(text) }
            return (WellKnownSource.matches(text) ? .website(text) : .git(text), skill)
        }
        if lower.hasPrefix("git@") || lower.hasPrefix("ssh://") || lower.hasPrefix("gitlab:") {
            if lower.hasPrefix("gitlab:") { return (.git("https://gitlab.com/" + text.dropFirst("gitlab:".count)), skill) }
            return (.git(text), skill)
        }

        // A bare site such as example.com. Shorthand always has a "/", and its owner has no dot.
        if WellKnownSource.matches(text) { return (.website(text), skill) }

        // Shorthand: owner/repo, owner/repo/path, owner/repo@skill or @pin.
        guard let match = text.wholeMatch(of: /([^\/@]+)\/([^\/@]+)(?:\/([^@]+)|@(.+))?/) else { throw .unsupportedSource(text) }
        var path = match.3.map(String.init) ?? ""
        if let at = match.4.map(String.init) {
            if Self.isVersionPin(at) { ref = ref ?? at } else { skill = skill ?? at }
        }
        if path.hasSuffix("/SKILL.md") || path == "SKILL.md" { path = String(path.dropLast("SKILL.md".count)) }
        guard let reference = GitHubReference(owner: String(match.1), repo: String(match.2), ref: ref, path: path) else {
            throw .unsupportedSource(text)
        }
        return (.github(reference), skill)
    }

    private static func pinned(_ reference: GitHubReference, ref: String?) -> GitHubReference {
        guard let ref, reference.ref == nil else { return reference }
        return GitHubReference(owner: reference.owner, repo: reference.repo, ref: ref, path: reference.path) ?? reference
    }

    /// `v1.2.3`, `1.2`, prerelease or build metadata, or a full commit SHA. `v2` stays a skill name.
    static func isVersionPin(_ value: String) -> Bool {
        value.wholeMatch(of: /v?\d+(?:\.\d+)+(?:-[0-9A-Za-z.-]+)?(?:\+[0-9A-Za-z.-]+)?/) != nil
            || value.wholeMatch(of: /[0-9a-fA-F]{40}/) != nil
    }

    /// Splits a command line into words with single quotes, double quotes and backslash escapes.
    /// Anything that would run a second command, redirect or substitute is refused.
    static func words(_ line: String) throws(ParseError) -> [String] {
        var words: [String] = [], current = "", inWord = false
        var quote: Character?
        var escaped = false
        for character in line {
            if escaped {
                current.append(character); escaped = false; inWord = true
                continue
            }
            if let open = quote {
                if character == open { quote = nil }
                else if character == "\\" && open == "\"" { escaped = true }
                else if open == "\"" && (character == "$" || character == "`") { throw .shellSyntax }
                else { current.append(character) }
                continue
            }
            switch character {
            case "\\": escaped = true
            case "'", "\"": quote = character; inWord = true
            case " ", "\t": if inWord { words.append(current); current = ""; inWord = false }
            case ";", "&", "|", "<", ">", "`", "$", "(", ")", "\n", "\r": throw .shellSyntax
            default: current.append(character); inWord = true
            }
        }
        if quote != nil || escaped { throw .shellSyntax }
        if inWord { words.append(current) }
        return words
    }
}
