import Foundation

/// An agent that can load skills. Built-in agents are static constants; people can add their own in
/// Settings. The raw value is stable and stored in receipts, so never rename one.
public struct Agent: RawRepresentable, Hashable, Codable, Identifiable, Sendable, Comparable {
    public let rawValue: String
    public var id: String { rawValue }

    /// Returns nil for an identifier the registry doesn't know.
    public init?(rawValue: String) {
        guard AgentRegistry.shared.definition(rawValue) != nil else { return nil }
        self.rawValue = rawValue
    }

    init(_ id: String) { rawValue = id }

    public static let codex = Agent("codex")
    public static let claude = Agent("claude")
    public static let cursor = Agent("cursor")
    public static let gemini = Agent("gemini")
    public static let openCode = Agent("openCode")
    public static let copilot = Agent("copilot")
    public static let devin = Agent("windsurf")
    public static let cline = Agent("cline")
    public static let roo = Agent("roo")
    public static let continueDev = Agent("continue")
    public static let amp = Agent("amp")
    public static let kiro = Agent("kiro")
    public static let factory = Agent("factory")
    public static let goose = Agent("goose")
    public static let trae = Agent("trae")
    public static let qwen = Agent("qwen")
    public static let augment = Agent("augment")
    public static let antigravity = Agent("antigravity")
    public static let pi = Agent("pi")
    public static let openHands = Agent("openHands")
    public static let zed = Agent("zed")

    /// Every agent Atlas knows, built-in first, in a stable order.
    public static var allCases: [Agent] { AgentRegistry.shared.all.map(\.agent) }

    public var definition: AgentDefinition? { AgentRegistry.shared.definition(rawValue) }
    public var name: String { definition?.name ?? rawValue }
    public var icon: String { definition?.symbol ?? "puzzlepiece.extension" }

    public static func < (lhs: Agent, rhs: Agent) -> Bool {
        let order = AgentRegistry.shared.order
        return (order[lhs.rawValue] ?? .max, lhs.rawValue) < (order[rhs.rawValue] ?? .max, rhs.rawValue)
    }
}

/// Where a skills folder lives.
public enum RootLocation: Hashable, Sendable, Codable {
    /// Relative to the home folder.
    case home(String)
    /// `$key/path` when the variable holds an absolute path, else `~/fallback/path`.
    case environment(String, fallback: String, path: String)
    /// An absolute path, used for custom folders.
    case absolute(String)
}

/// How an agent reads one skills folder.
public struct RootRule: Hashable, Sendable, Codable {
    public var location: RootLocation
    /// How many folder levels below the root the agent looks for `SKILL.md`. 1 means `<name>/SKILL.md`.
    public var depth: Int
    /// Whether a `SKILL.md` directly in the root counts (Gemini CLI).
    public var readsRootManifest = false
    public var scope: SkillScope?
    /// Invocation prefix, such as `anthropic-skills` for Claude's account-synced skills.
    public var namespace: String?
    /// Child folders of the root that belong to another rule.
    public var excludedFolders: Set<String> = []

    public init(_ location: RootLocation, depth: Int = 1, readsRootManifest: Bool = false, scope: SkillScope? = nil,
                namespace: String? = nil, excludedFolders: Set<String> = []) {
        self.location = location
        self.depth = depth
        self.readsRootManifest = readsRootManifest
        self.scope = scope
        self.namespace = namespace
        self.excludedFolders = excludedFolders
    }

    static func home(_ path: String, depth: Int = 1) -> RootRule { RootRule(.home(path), depth: depth) }
}

/// Where Atlas can find evidence that an agent used a skill.
public enum ActivitySource: String, Hashable, Sendable, Codable {
    case claudeTranscripts, geminiSessions, codexRollouts, openCodeDatabase, copilotSessions, qwenTranscripts
}

/// Everything Atlas knows about one agent. Facts come from each agent's documentation and source;
/// see docs/research/agent-directories.md. Depths are conservative: where a vendor doesn't document
/// recursion, only `<name>/SKILL.md` counts.
public struct AgentDefinition: Identifiable, Hashable, Sendable, Codable {
    public enum Support: String, Hashable, Sendable, Codable {
        /// Documented by the vendor and checked against their docs or source.
        case verified
        /// Supported in source but not documented, or documented only partly.
        case experimental
        /// Added by the person in Settings.
        case custom
    }

    public var id: String { agent.rawValue }
    public let agent: Agent
    public var name: String
    public var symbol: String
    public var support: Support
    public var globalRoots: [RootRule]
    /// Paths relative to a project folder.
    public var projectRoots: [RootRule]
    /// Where Atlas installs a personal copy for this agent.
    public var personalInstall: RootLocation
    /// Relative to the project folder.
    public var projectInstall: String
    /// Paths whose existence means the agent is installed: config folders and app bundles.
    public var detection: [RootLocation]
    public var activity: ActivitySource?
    public var documentation: URL?

    public init(agent: Agent, name: String, symbol: String, support: Support, globalRoots: [RootRule],
                projectRoots: [RootRule], personalInstall: RootLocation, projectInstall: String,
                detection: [RootLocation], activity: ActivitySource? = nil, documentation: URL? = nil) {
        self.agent = agent
        self.name = name
        self.symbol = symbol
        self.support = support
        self.globalRoots = globalRoots
        self.projectRoots = projectRoots
        self.personalInstall = personalInstall
        self.projectInstall = projectInstall
        self.detection = detection
        self.activity = activity
        self.documentation = documentation
    }
}

/// Built-in definitions plus any custom agents from Settings.
public final class AgentRegistry: @unchecked Sendable {
    public static let shared = AgentRegistry()

    private let lock = NSLock()
    private var custom: [AgentDefinition] = []
    private var directories: [CustomDirectory] = []
    private var positions = Dictionary(uniqueKeysWithValues: builtIn.enumerated().map { ($1.id, $0) })

    /// Use `.shared` in the app. Tests make their own so settings don't leak between them.
    public init() {}

    var customDirectories: [CustomDirectory] { lock.withLock { directories } }
    func setCustomDirectories(_ value: [CustomDirectory]) { lock.withLock { directories = value } }

    public var all: [AgentDefinition] { lock.withLock { Self.builtIn + custom } }
    var order: [String: Int] {
        lock.withLock { positions }
    }

    public func definition(_ id: String) -> AgentDefinition? {
        lock.withLock {
            guard let index = positions[id] else { return nil }
            let count = Self.builtIn.count
            return index < count ? Self.builtIn[index] : custom[index - count]
        }
    }

    /// Replaces the custom agents. Identifiers that clash with built-in agents are ignored.
    public func setCustomAgents(_ definitions: [AgentDefinition]) {
        let reserved = Set(Self.builtIn.map(\.id))
        var seen = Set<String>()
        let accepted = definitions.filter { !reserved.contains($0.id) && seen.insert($0.id).inserted }
        let positions = Dictionary(uniqueKeysWithValues: (Self.builtIn + accepted).enumerated().map { ($1.id, $0) })
        lock.withLock {
            custom = accepted
            self.positions = positions
        }
    }

    public var customAgents: [AgentDefinition] { lock.withLock { custom } }

    /// Makes a valid identifier for a custom agent from its name.
    public static func customIdentifier(for name: String) -> String {
        let slug = name.lowercased().map { $0.isLetter || $0.isNumber ? $0 : "-" }
        return "custom-" + String(slug).split(separator: "-").joined(separator: "-")
    }

    private static func docs(_ string: String) -> URL? { URL(string: string) }
    private static func app(_ name: String) -> RootLocation { .absolute("/Applications/\(name).app") }

    static let builtIn: [AgentDefinition] = [
        AgentDefinition(
            agent: .codex, name: "Codex", symbol: "terminal", support: .verified,
            globalRoots: [
                .home(".agents/skills", depth: 6),
                RootRule(.environment("CODEX_HOME", fallback: ".codex", path: "skills"), depth: 6),
                RootRule(.environment("CODEX_HOME", fallback: ".codex", path: "skills/.system"), depth: 1, scope: .builtIn)
            ],
            projectRoots: [.home(".agents/skills", depth: 6), .home(".codex/skills", depth: 6)],
            personalInstall: .home(".agents/skills"), projectInstall: ".agents/skills",
            detection: [.environment("CODEX_HOME", fallback: ".codex", path: ""), app("Codex")],
            activity: .codexRollouts, documentation: docs("https://learn.chatgpt.com/docs/build-skills")
        ),
        AgentDefinition(
            agent: .claude, name: "Claude Code", symbol: "asterisk", support: .verified,
            globalRoots: [
                RootRule(.environment("CLAUDE_CONFIG_DIR", fallback: ".claude", path: "skills"), excludedFolders: ["synced"]),
                RootRule(.environment("CLAUDE_CONFIG_DIR", fallback: ".claude", path: "skills/synced"),
                         scope: .account, namespace: "anthropic-skills")
            ],
            projectRoots: [RootRule(.home(".claude/skills"), excludedFolders: ["synced"])],
            personalInstall: .environment("CLAUDE_CONFIG_DIR", fallback: ".claude", path: "skills"),
            projectInstall: ".claude/skills",
            detection: [.environment("CLAUDE_CONFIG_DIR", fallback: ".claude", path: ""), .home(".claude.json"), app("Claude")],
            activity: .claudeTranscripts, documentation: docs("https://code.claude.com/docs/en/skills")
        ),
        AgentDefinition(
            agent: .cursor, name: "Cursor", symbol: "cursorarrow", support: .verified,
            globalRoots: [
                .home(".cursor/skills", depth: 8), .home(".agents/skills", depth: 8),
                RootRule(.environment("CLAUDE_CONFIG_DIR", fallback: ".claude", path: "skills"), depth: 8, excludedFolders: ["synced"]),
                RootRule(.environment("CODEX_HOME", fallback: ".codex", path: "skills"), depth: 8)
            ],
            projectRoots: [
                .home(".cursor/skills", depth: 8), .home(".agents/skills", depth: 8),
                RootRule(.home(".claude/skills"), depth: 8, excludedFolders: ["synced"]), .home(".codex/skills", depth: 8)
            ],
            personalInstall: .home(".cursor/skills"), projectInstall: ".cursor/skills",
            detection: [.home(".cursor"), app("Cursor")],
            documentation: docs("https://cursor.com/docs/context/skills")
        ),
        AgentDefinition(
            agent: .gemini, name: "Gemini CLI", symbol: "sparkle", support: .verified,
            globalRoots: [
                RootRule(.environment("GEMINI_CLI_HOME", fallback: "", path: ".gemini/skills"), readsRootManifest: true),
                RootRule(.home(".agents/skills"), readsRootManifest: true)
            ],
            projectRoots: [RootRule(.home(".gemini/skills"), readsRootManifest: true), RootRule(.home(".agents/skills"), readsRootManifest: true)],
            personalInstall: .environment("GEMINI_CLI_HOME", fallback: "", path: ".gemini/skills"), projectInstall: ".gemini/skills",
            detection: [.environment("GEMINI_CLI_HOME", fallback: "", path: ".gemini")],
            activity: .geminiSessions, documentation: docs("https://geminicli.com/docs/cli/skills/")
        ),
        AgentDefinition(
            agent: .openCode, name: "OpenCode", symbol: "chevron.left.forwardslash.chevron.right", support: .verified,
            globalRoots: [
                RootRule(.environment("XDG_CONFIG_HOME", fallback: ".config", path: "opencode/skills"), depth: 6),
                RootRule(.environment("CLAUDE_CONFIG_DIR", fallback: ".claude", path: "skills"), depth: 6, excludedFolders: ["synced"]),
                .home(".agents/skills", depth: 6)
            ],
            projectRoots: [.home(".opencode/skills", depth: 6), RootRule(.home(".claude/skills"), depth: 6, excludedFolders: ["synced"]),
                           .home(".agents/skills", depth: 6)],
            personalInstall: .environment("XDG_CONFIG_HOME", fallback: ".config", path: "opencode/skills"),
            projectInstall: ".opencode/skills",
            detection: [.environment("XDG_CONFIG_HOME", fallback: ".config", path: "opencode")],
            activity: .openCodeDatabase, documentation: docs("https://opencode.ai/docs/skills/")
        ),
        AgentDefinition(
            agent: .copilot, name: "GitHub Copilot", symbol: "person.2.wave.2", support: .verified,
            globalRoots: [RootRule(.environment("COPILOT_HOME", fallback: ".copilot", path: "skills")), .home(".agents/skills"),
                          RootRule(.home(".claude/skills"), excludedFolders: ["synced"])],
            projectRoots: [.home(".github/skills"), .home(".agents/skills"), RootRule(.home(".claude/skills"), excludedFolders: ["synced"])],
            personalInstall: .environment("COPILOT_HOME", fallback: ".copilot", path: "skills"), projectInstall: ".github/skills",
            detection: [.environment("COPILOT_HOME", fallback: ".copilot", path: "")],
            activity: .copilotSessions,
            documentation: docs("https://docs.github.com/en/copilot/concepts/agents/about-agent-skills")
        ),
        AgentDefinition(
            agent: .devin, name: "Windsurf (Devin)", symbol: "wind", support: .verified,
            globalRoots: [.home(".config/devin/skills", depth: 8), .home(".agents/skills", depth: 8), .home(".codeium/windsurf/skills", depth: 8)],
            projectRoots: [.home(".devin/skills", depth: 8), .home(".agents/skills", depth: 8), .home(".windsurf/skills", depth: 8)],
            personalInstall: .home(".config/devin/skills"), projectInstall: ".devin/skills",
            detection: [.home(".codeium/windsurf"), .home(".config/devin"), app("Devin"), app("Windsurf")],
            documentation: docs("https://docs.devin.ai")
        ),
        AgentDefinition(
            agent: .cline, name: "Cline", symbol: "text.bubble", support: .experimental,
            globalRoots: [.home(".cline/skills"), .home(".agents/skills")],
            projectRoots: [.home(".clinerules/skills"), .home(".cline/skills"), RootRule(.home(".claude/skills"), excludedFolders: ["synced"]),
                           .home(".agents/skills")],
            personalInstall: .home(".cline/skills"), projectInstall: ".cline/skills",
            detection: [.home(".cline")], documentation: docs("https://docs.cline.bot/features/skills")
        ),
        AgentDefinition(
            agent: .roo, name: "Roo Code", symbol: "hare", support: .verified,
            globalRoots: [.home(".roo/skills"), .home(".agents/skills")],
            projectRoots: [.home(".roo/skills"), .home(".agents/skills")],
            personalInstall: .home(".roo/skills"), projectInstall: ".roo/skills",
            detection: [.home(".roo")], documentation: docs("https://roocodeinc.github.io/Roo-Code/features/skills")
        ),
        AgentDefinition(
            agent: .continueDev, name: "Continue", symbol: "arrow.right.circle", support: .experimental,
            globalRoots: [RootRule(.environment("CONTINUE_GLOBAL_DIR", fallback: ".continue", path: "skills"))],
            projectRoots: [.home(".continue/skills"), RootRule(.home(".claude/skills"), excludedFolders: ["synced"])],
            personalInstall: .environment("CONTINUE_GLOBAL_DIR", fallback: ".continue", path: "skills"), projectInstall: ".continue/skills",
            detection: [.environment("CONTINUE_GLOBAL_DIR", fallback: ".continue", path: "")]
        ),
        AgentDefinition(
            agent: .amp, name: "Amp", symbol: "bolt", support: .verified,
            globalRoots: [.home(".config/agents/skills", depth: 5), .home(".agents/skills", depth: 5), .home(".config/amp/skills", depth: 5),
                          RootRule(.home(".claude/skills"), depth: 5, excludedFolders: ["synced"])],
            projectRoots: [.home(".agents/skills", depth: 5), RootRule(.home(".claude/skills"), depth: 5, excludedFolders: ["synced"])],
            personalInstall: .home(".config/amp/skills"), projectInstall: ".agents/skills",
            detection: [.home(".config/amp")], documentation: docs("https://ampcode.com/docs/customize/skills")
        ),
        AgentDefinition(
            agent: .kiro, name: "Kiro", symbol: "k.circle", support: .verified,
            globalRoots: [.home(".kiro/skills")], projectRoots: [.home(".kiro/skills")],
            personalInstall: .home(".kiro/skills"), projectInstall: ".kiro/skills",
            detection: [.home(".kiro"), app("Kiro")], documentation: docs("https://kiro.dev/docs/skills/")
        ),
        AgentDefinition(
            agent: .factory, name: "Factory Droid", symbol: "gearshape.2", support: .verified,
            globalRoots: [.home(".factory/skills"), .home(".agents/skills"), .home(".agent/skills")],
            projectRoots: [.home(".factory/skills"), .home(".agents/skills"), .home(".agent/skills")],
            personalInstall: .home(".factory/skills"), projectInstall: ".factory/skills",
            detection: [.home(".factory")], documentation: docs("https://docs.factory.ai/cli/configuration/skills")
        ),
        AgentDefinition(
            agent: .goose, name: "Goose", symbol: "bird", support: .verified,
            globalRoots: [.home(".agents/skills"), .home(".config/goose/skills"), RootRule(.home(".claude/skills"), excludedFolders: ["synced"]),
                          .home(".config/agents/skills")],
            projectRoots: [.home(".agents/skills"), .home(".goose/skills"), RootRule(.home(".claude/skills"), excludedFolders: ["synced"])],
            personalInstall: .home(".config/goose/skills"), projectInstall: ".goose/skills",
            detection: [.home(".config/goose"), app("Goose")]
        ),
        AgentDefinition(
            agent: .trae, name: "Trae", symbol: "t.circle", support: .verified,
            globalRoots: [.home(".trae/skills")], projectRoots: [.home(".trae/skills")],
            personalInstall: .home(".trae/skills"), projectInstall: ".trae/skills",
            detection: [.home(".trae"), app("Trae")], documentation: docs("https://docs.trae.ai/ide/skills")
        ),
        AgentDefinition(
            agent: .qwen, name: "Qwen Code", symbol: "q.circle", support: .verified,
            globalRoots: [.home(".qwen/skills"), .home(".agents/skills")], projectRoots: [.home(".qwen/skills"), .home(".agents/skills")],
            personalInstall: .home(".qwen/skills"), projectInstall: ".qwen/skills",
            detection: [.home(".qwen")], activity: .qwenTranscripts,
            documentation: docs("https://qwenlm.github.io/qwen-code-docs/en/users/features/skills/")
        ),
        AgentDefinition(
            agent: .augment, name: "Augment", symbol: "plus.forwardslash.minus", support: .verified,
            globalRoots: [.home(".augment/skills"), RootRule(.home(".claude/skills"), excludedFolders: ["synced"]), .home(".agents/skills")],
            projectRoots: [.home(".augment/skills"), RootRule(.home(".claude/skills"), excludedFolders: ["synced"]), .home(".agents/skills")],
            personalInstall: .home(".augment/skills"), projectInstall: ".augment/skills",
            detection: [.home(".augment")], documentation: docs("https://docs.augmentcode.com/cli/skills")
        ),
        AgentDefinition(
            agent: .antigravity, name: "Antigravity", symbol: "arrow.up.circle", support: .verified,
            globalRoots: [.home(".gemini/config/skills"), .home(".gemini/antigravity-cli/skills"), .home(".gemini/antigravity/skills")],
            projectRoots: [.home(".agents/skills"), .home(".agent/skills")],
            personalInstall: .home(".gemini/config/skills"), projectInstall: ".agents/skills",
            detection: [.home(".gemini/antigravity"), .home(".gemini/antigravity-cli"), app("Antigravity")],
            documentation: docs("https://antigravity.google/docs/skills")
        ),
        AgentDefinition(
            agent: .pi, name: "Pi", symbol: "p.circle", support: .verified,
            globalRoots: [RootRule(.environment("PI_CODING_AGENT_DIR", fallback: ".pi/agent", path: "skills"), depth: 8),
                          .home(".agents/skills", depth: 8)],
            projectRoots: [.home(".pi/skills", depth: 8), .home(".agents/skills", depth: 8)],
            personalInstall: .environment("PI_CODING_AGENT_DIR", fallback: ".pi/agent", path: "skills"), projectInstall: ".pi/skills",
            detection: [.environment("PI_CODING_AGENT_DIR", fallback: ".pi/agent", path: "")]
        ),
        AgentDefinition(
            agent: .openHands, name: "OpenHands", symbol: "hand.raised", support: .verified,
            globalRoots: [.home(".agents/skills"), .home(".openhands/skills")],
            projectRoots: [.home(".agents/skills"), .home(".openhands/skills")],
            personalInstall: .home(".openhands/skills"), projectInstall: ".openhands/skills",
            detection: [.home(".openhands")], documentation: docs("https://docs.openhands.dev/overview/skills")
        ),
        AgentDefinition(
            agent: .zed, name: "Zed", symbol: "z.circle", support: .verified,
            globalRoots: [.home(".agents/skills")], projectRoots: [.home(".agents/skills")],
            personalInstall: .home(".agents/skills"), projectInstall: ".agents/skills",
            detection: [.home(".config/zed"), app("Zed")], documentation: docs("https://zed.dev/docs/ai/skills")
        )
    ]
}
