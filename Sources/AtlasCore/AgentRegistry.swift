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
    /// Grok Build, called Cursor until 30 November 2026. The ID stays, because saved settings use it.
    public static let cursor = Agent("cursor")
    public static let gemini = Agent("gemini")
    public static let openCode = Agent("openCode")
    public static let copilot = Agent("copilot")
    /// Called Windsurf until June 2026. The ID stays, for the same reason.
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
    /// Grok Build's terminal app. It keeps its own folders, so it's a separate agent from the desktop app.
    public static let grokCLI = Agent("grok")
    public static let openClaw = Agent("openclaw")
    public static let warp = Agent("warp")
    public static let crush = Agent("crush")
    public static let kilo = Agent("kilo")
    public static let junie = Agent("junie")

    /// Every agent Atlas knows, built-in first, in a stable order.
    public static var allCases: [Agent] { AgentRegistry.shared.all.map(\.agent) }

    public var definition: AgentDefinition? { AgentRegistry.shared.definition(rawValue) }
    public var name: String { definition?.name ?? rawValue }
    public var icon: String { definition?.symbol ?? "puzzlepiece.extension" }
    /// Name of the bundled logo art, without the `-light` or `-dark` suffix.
    public var logo: String { definition?.logo ?? rawValue }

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
    /// Whether the agent also reads the same folder in each parent of the working folder, up to the
    /// repository root. Atlas records this but doesn't scan parent folders yet: a project only
    /// shows the skills inside its own folder.
    public var walksParents = false

    public init(_ location: RootLocation, depth: Int = 1, readsRootManifest: Bool = false, scope: SkillScope? = nil,
                namespace: String? = nil, excludedFolders: Set<String> = [], walksParents: Bool = false) {
        self.location = location
        self.depth = depth
        self.readsRootManifest = readsRootManifest
        self.scope = scope
        self.namespace = namespace
        self.excludedFolders = excludedFolders
        self.walksParents = walksParents
    }

    static func home(_ path: String, depth: Int = 1, walksParents: Bool = false) -> RootRule {
        RootRule(.home(path), depth: depth, walksParents: walksParents)
    }
}

/// How Atlas can tell an agent is on this Mac. Any one match counts.
public struct AgentDetection: Hashable, Sendable, Codable {
    /// Config folders and app bundles. Folders are resolved like roots; apps use an absolute path.
    public var paths: [RootLocation]
    /// Bundle identifiers that Launch Services can find, wherever the app is installed.
    public var bundleIDs: [String]
    /// Command-line tools to look for on the search path.
    public var commands: [String]

    public init(paths: [RootLocation] = [], bundleIDs: [String] = [], commands: [String] = []) {
        self.paths = paths
        self.bundleIDs = bundleIDs
        self.commands = commands
    }
}

/// Where an agent keeps skills that come from plugins or extensions, and where it records whether
/// each plugin is switched on.
public struct PluginSource: Hashable, Sendable, Codable {
    public enum Layout: String, CaseIterable, Hashable, Sendable, Codable {
        /// `plugins/installed_plugins.json` lists install paths; skills are in each plugin's `skills` folder.
        case claudeInstalledPlugins
        /// `extensions/<name>/skills`, with linked extensions resolved through their install record.
        case geminiExtensions
        /// `plugins/cache/<marketplace>/<plugin>/<version>/skills`.
        case codexCache
    }

    public enum EnabledState: String, Hashable, Sendable, Codable {
        /// `enabledPlugins` in the user, project and local settings files.
        case claudeSettings
        /// `extension-enablement.json` plus the `skills.disabled` list in settings.
        case geminiEnablement
        /// `[plugins."name@marketplace"]` and `[[skills.config]]` in `config.toml`.
        case codexConfig
    }

    public var layout: Layout
    public var enabledState: EnabledState

    public static let claudeInstalledPlugins = PluginSource(layout: .claudeInstalledPlugins, enabledState: .claudeSettings)
    public static let geminiExtensions = PluginSource(layout: .geminiExtensions, enabledState: .geminiEnablement)
    public static let codexCache = PluginSource(layout: .codexCache, enabledState: .codexConfig)
}

/// What Atlas can say about an agent on this Mac.
public enum AgentState: String, Hashable, Sendable, Codable {
    /// Found on this Mac and its skills folder exists.
    case configured
    /// Found on this Mac, with no skills folder yet.
    case installed
    /// Atlas reads its folders, but the agent wasn't found here.
    case supported
    /// An agent the person added in Settings, and none of its folders exist.
    case notDetected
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
    /// What shows the agent is installed: config folders, app bundles and command-line tools.
    public var detection: AgentDetection
    public var activity: ActivitySource?
    public var documentation: URL?
    /// Who makes the agent and what kind of tool it is, for the sidebar's second line. Atlas can't see
    /// which model an agent runs, so this names the maker rather than a model.
    public var maker: String?
    /// Name of the bundled logo art, without the `-light` or `-dark` suffix. The symbol is the fallback.
    public var logo: String
    /// Where plugin or extension skills live and how their enabled state is read.
    public var plugins: [PluginSource]

    public init(agent: Agent, name: String, symbol: String, support: Support, globalRoots: [RootRule],
                projectRoots: [RootRule], personalInstall: RootLocation, projectInstall: String,
                detection: AgentDetection, activity: ActivitySource? = nil, documentation: URL? = nil,
                maker: String? = nil, logo: String? = nil, plugins: [PluginSource] = []) {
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
        self.maker = maker
        self.logo = logo ?? agent.rawValue
        self.plugins = plugins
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
            projectRoots: [.home(".agents/skills", depth: 6, walksParents: true), .home(".codex/skills", depth: 6)],
            personalInstall: .home(".agents/skills"), projectInstall: ".agents/skills",
            detection: AgentDetection(paths: [.environment("CODEX_HOME", fallback: ".codex", path: ""), app("Codex")], commands: ["codex"]),
            activity: .codexRollouts, documentation: docs("https://learn.chatgpt.com/docs/build-skills"),
            maker: "OpenAI · CLI", plugins: [.codexCache]
        ),
        AgentDefinition(
            agent: .claude, name: "Claude Code", symbol: "asterisk", support: .verified,
            globalRoots: [
                RootRule(.environment("CLAUDE_CONFIG_DIR", fallback: ".claude", path: "skills"), excludedFolders: ["synced"]),
                // `synced/<skill>` and `synced/<account-and-org-ids>/<skill>`; hidden folders such as `.staging` are skipped.
                RootRule(.environment("CLAUDE_CONFIG_DIR", fallback: ".claude", path: "skills/synced"), depth: 2,
                         scope: .account, namespace: "anthropic-skills")
            ],
            projectRoots: [RootRule(.home(".claude/skills"), excludedFolders: ["synced"], walksParents: true)],
            personalInstall: .environment("CLAUDE_CONFIG_DIR", fallback: ".claude", path: "skills"),
            projectInstall: ".claude/skills",
            detection: AgentDetection(paths: [.environment("CLAUDE_CONFIG_DIR", fallback: ".claude", path: ""), .home(".claude.json"), app("Claude")], commands: ["claude"]),
            activity: .claudeTranscripts, documentation: docs("https://code.claude.com/docs/en/skills"),
            maker: "Anthropic · CLI", plugins: [.claudeInstalledPlugins]
        ),
        AgentDefinition(
            agent: .cursor, name: "Grok Build", symbol: "cube", support: .verified,
            globalRoots: [
                .home(".cursor/skills", depth: 8), .home(".agents/skills", depth: 8),
                RootRule(.environment("CLAUDE_CONFIG_DIR", fallback: ".claude", path: "skills"), depth: 8, excludedFolders: ["synced"]),
                RootRule(.environment("CODEX_HOME", fallback: ".codex", path: "skills"), depth: 8),
                RootRule(.home(".cursor/skills-cursor"), depth: 1, scope: .builtIn)
            ],
            projectRoots: [
                .home(".cursor/skills", depth: 8), .home(".agents/skills", depth: 8),
                RootRule(.home(".claude/skills"), depth: 8, excludedFolders: ["synced"]), .home(".codex/skills", depth: 8)
            ],
            personalInstall: .home(".cursor/skills"), projectInstall: ".cursor/skills",
            detection: AgentDetection(paths: [.home(".cursor"), app("Grok Build"), app("Cursor")], bundleIDs: ["com.todesktop.230313mzl4w4u92"]),
            documentation: docs("https://docs.grok.com/build/agents-window/skills"),
            maker: "SpaceX · Editor"
        ),
        AgentDefinition(
            agent: .gemini, name: "Gemini CLI", symbol: "sparkle", support: .verified,
            globalRoots: [
                RootRule(.environment("GEMINI_CLI_HOME", fallback: "", path: ".gemini/skills"), readsRootManifest: true),
                RootRule(.home(".agents/skills"), readsRootManifest: true)
            ],
            projectRoots: [RootRule(.home(".gemini/skills"), readsRootManifest: true), RootRule(.home(".agents/skills"), readsRootManifest: true)],
            personalInstall: .environment("GEMINI_CLI_HOME", fallback: "", path: ".gemini/skills"), projectInstall: ".gemini/skills",
            detection: AgentDetection(paths: [.environment("GEMINI_CLI_HOME", fallback: "", path: ".gemini")], commands: ["gemini"]),
            activity: .geminiSessions, documentation: docs("https://geminicli.com/docs/cli/skills/"),
            maker: "Google · CLI", plugins: [.geminiExtensions]
        ),
        AgentDefinition(
            agent: .openCode, name: "OpenCode", symbol: "chevron.left.forwardslash.chevron.right", support: .verified,
            globalRoots: [
                RootRule(.environment("XDG_CONFIG_HOME", fallback: ".config", path: "opencode/skills"), depth: 6),
                RootRule(.environment("CLAUDE_CONFIG_DIR", fallback: ".claude", path: "skills"), depth: 6, excludedFolders: ["synced"]),
                .home(".agents/skills", depth: 6)
            ],
            projectRoots: [.home(".opencode/skills", depth: 6, walksParents: true),
                           RootRule(.home(".claude/skills"), depth: 6, excludedFolders: ["synced"], walksParents: true),
                           .home(".agents/skills", depth: 6, walksParents: true)],
            personalInstall: .environment("XDG_CONFIG_HOME", fallback: ".config", path: "opencode/skills"),
            projectInstall: ".opencode/skills",
            detection: AgentDetection(paths: [.environment("XDG_CONFIG_HOME", fallback: ".config", path: "opencode")], commands: ["opencode"]),
            activity: .openCodeDatabase, documentation: docs("https://opencode.ai/docs/skills/"),
            maker: "SST · CLI"
        ),
        AgentDefinition(
            agent: .copilot, name: "GitHub Copilot", symbol: "person.2.wave.2", support: .verified,
            globalRoots: [RootRule(.environment("COPILOT_HOME", fallback: ".copilot", path: "skills")), .home(".agents/skills"),
                          RootRule(.home(".claude/skills"), excludedFolders: ["synced"])],
            projectRoots: [.home(".github/skills", walksParents: true), .home(".agents/skills", walksParents: true),
                           RootRule(.home(".claude/skills"), excludedFolders: ["synced"], walksParents: true)],
            personalInstall: .environment("COPILOT_HOME", fallback: ".copilot", path: "skills"), projectInstall: ".github/skills",
            detection: AgentDetection(paths: [.environment("COPILOT_HOME", fallback: ".copilot", path: "")], commands: ["copilot"]),
            activity: .copilotSessions,
            documentation: docs("https://docs.github.com/en/copilot/concepts/agents/about-agent-skills"),
            maker: "GitHub · Editor"
        ),
        AgentDefinition(
            agent: .devin, name: "Devin", symbol: "circle.hexagongrid", support: .verified,
            globalRoots: [.home(".config/devin/skills", depth: 8), .home(".agents/skills", depth: 8), .home(".codeium/windsurf/skills", depth: 8)],
            projectRoots: [.home(".devin/skills", depth: 8), .home(".agents/skills", depth: 8), .home(".windsurf/skills", depth: 8)],
            personalInstall: .home(".config/devin/skills"), projectInstall: ".devin/skills",
            detection: AgentDetection(paths: [.home(".codeium/windsurf"), .home(".config/devin"), app("Devin"), app("Windsurf")], bundleIDs: ["com.exafunction.windsurf"], commands: ["devin"]),
            documentation: docs("https://docs.devin.ai"),
            maker: "Cognition · Editor"
        ),
        AgentDefinition(
            agent: .cline, name: "Cline", symbol: "text.bubble", support: .experimental,
            globalRoots: [.home(".cline/skills"), .home(".agents/skills")],
            projectRoots: [.home(".clinerules/skills"), .home(".cline/skills"), RootRule(.home(".claude/skills"), excludedFolders: ["synced"]),
                           .home(".agents/skills")],
            personalInstall: .home(".cline/skills"), projectInstall: ".cline/skills",
            detection: AgentDetection(paths: [.home(".cline")]), documentation: docs("https://docs.cline.bot/features/skills"),
            maker: "Cline · Extension"
        ),
        AgentDefinition(
            agent: .roo, name: "Roo Code", symbol: "hare", support: .verified,
            globalRoots: [.home(".roo/skills"), .home(".agents/skills")],
            projectRoots: [.home(".roo/skills"), .home(".agents/skills")],
            personalInstall: .home(".roo/skills"), projectInstall: ".roo/skills",
            detection: AgentDetection(paths: [.home(".roo")]), documentation: docs("https://roocodeinc.github.io/Roo-Code/features/skills"),
            maker: "Roo Code · Extension"
        ),
        AgentDefinition(
            agent: .continueDev, name: "Continue", symbol: "arrow.right.circle", support: .experimental,
            globalRoots: [RootRule(.environment("CONTINUE_GLOBAL_DIR", fallback: ".continue", path: "skills"))],
            projectRoots: [.home(".continue/skills"), RootRule(.home(".claude/skills"), excludedFolders: ["synced"])],
            personalInstall: .environment("CONTINUE_GLOBAL_DIR", fallback: ".continue", path: "skills"), projectInstall: ".continue/skills",
            detection: AgentDetection(paths: [.environment("CONTINUE_GLOBAL_DIR", fallback: ".continue", path: "")], commands: ["cn"]),
            maker: "Continue · Extension"
        ),
        AgentDefinition(
            agent: .amp, name: "Amp", symbol: "bolt", support: .verified,
            globalRoots: [.home(".config/agents/skills", depth: 5), .home(".agents/skills", depth: 5), .home(".config/amp/skills", depth: 5),
                          RootRule(.home(".claude/skills"), depth: 5, excludedFolders: ["synced"])],
            projectRoots: [.home(".agents/skills", depth: 5, walksParents: true),
                           RootRule(.home(".claude/skills"), depth: 5, excludedFolders: ["synced"], walksParents: true)],
            personalInstall: .home(".config/amp/skills"), projectInstall: ".agents/skills",
            detection: AgentDetection(paths: [.home(".config/amp")], commands: ["amp"]), documentation: docs("https://ampcode.com/docs/customize/skills"),
            maker: "Amp · CLI"
        ),
        AgentDefinition(
            agent: .kiro, name: "Kiro", symbol: "k.circle", support: .verified,
            globalRoots: [.home(".kiro/skills")], projectRoots: [.home(".kiro/skills")],
            personalInstall: .home(".kiro/skills"), projectInstall: ".kiro/skills",
            detection: AgentDetection(paths: [.home(".kiro"), app("Kiro")], commands: ["kiro-cli"]), documentation: docs("https://kiro.dev/docs/skills/"),
            maker: "Amazon · Editor"
        ),
        AgentDefinition(
            agent: .factory, name: "Factory Droid", symbol: "gearshape.2", support: .verified,
            globalRoots: [.home(".factory/skills"), .home(".agents/skills"), .home(".agent/skills")],
            projectRoots: [.home(".factory/skills"), .home(".agents/skills"), .home(".agent/skills")],
            personalInstall: .home(".factory/skills"), projectInstall: ".factory/skills",
            detection: AgentDetection(paths: [.home(".factory")], commands: ["droid"]), documentation: docs("https://docs.factory.ai/cli/configuration/skills"),
            maker: "Factory · CLI"
        ),
        AgentDefinition(
            agent: .goose, name: "Goose", symbol: "bird", support: .verified,
            globalRoots: [.home(".agents/skills"), .home(".config/goose/skills"), RootRule(.home(".claude/skills"), excludedFolders: ["synced"]),
                          .home(".config/agents/skills")],
            projectRoots: [.home(".agents/skills"), .home(".goose/skills"), RootRule(.home(".claude/skills"), excludedFolders: ["synced"])],
            personalInstall: .home(".config/goose/skills"), projectInstall: ".goose/skills",
            detection: AgentDetection(paths: [.home(".config/goose"), app("Goose")], commands: ["goose"]),
            maker: "Block · App"
        ),
        AgentDefinition(
            agent: .trae, name: "Trae", symbol: "t.circle", support: .verified,
            globalRoots: [.home(".trae/skills")], projectRoots: [.home(".trae/skills")],
            personalInstall: .home(".trae/skills"), projectInstall: ".trae/skills",
            detection: AgentDetection(paths: [.home(".trae"), app("Trae")]), documentation: docs("https://docs.trae.ai/ide/skills"),
            maker: "ByteDance · Editor"
        ),
        AgentDefinition(
            agent: .qwen, name: "Qwen Code", symbol: "q.circle", support: .verified,
            globalRoots: [.home(".qwen/skills"), .home(".agents/skills")], projectRoots: [.home(".qwen/skills"), .home(".agents/skills")],
            personalInstall: .home(".qwen/skills"), projectInstall: ".qwen/skills",
            detection: AgentDetection(paths: [.home(".qwen")], commands: ["qwen"]), activity: .qwenTranscripts,
            documentation: docs("https://qwenlm.github.io/qwen-code-docs/en/users/features/skills/"),
            maker: "Alibaba · CLI"
        ),
        AgentDefinition(
            agent: .augment, name: "Augment", symbol: "plus.forwardslash.minus", support: .verified,
            globalRoots: [.home(".augment/skills"), RootRule(.home(".claude/skills"), excludedFolders: ["synced"]), .home(".agents/skills")],
            projectRoots: [.home(".augment/skills", walksParents: true),
                           RootRule(.home(".claude/skills"), excludedFolders: ["synced"], walksParents: true),
                           .home(".agents/skills", walksParents: true)],
            personalInstall: .home(".augment/skills"), projectInstall: ".augment/skills",
            detection: AgentDetection(paths: [.home(".augment")], commands: ["auggie"]), documentation: docs("https://docs.augmentcode.com/cli/skills"),
            maker: "Augment · Extension"
        ),
        AgentDefinition(
            agent: .antigravity, name: "Antigravity", symbol: "arrow.up.circle", support: .verified,
            globalRoots: [.home(".gemini/config/skills"), .home(".gemini/antigravity-cli/skills"), .home(".gemini/skills"),
                          .home(".gemini/antigravity/skills")],
            projectRoots: [.home(".agents/skills", walksParents: true), .home(".agent/skills")],
            personalInstall: .home(".gemini/config/skills"), projectInstall: ".agents/skills",
            detection: AgentDetection(paths: [.home(".gemini/antigravity"), .home(".gemini/antigravity-cli"), app("Antigravity")], commands: ["agy"]),
            documentation: docs("https://antigravity.google/docs/skills"),
            maker: "Google · Editor"
        ),
        AgentDefinition(
            agent: .pi, name: "Pi", symbol: "p.circle", support: .verified,
            globalRoots: [RootRule(.environment("PI_CODING_AGENT_DIR", fallback: ".pi/agent", path: "skills"), depth: 8),
                          .home(".agents/skills", depth: 8)],
            projectRoots: [.home(".pi/skills", depth: 8), .home(".agents/skills", depth: 8, walksParents: true)],
            personalInstall: .environment("PI_CODING_AGENT_DIR", fallback: ".pi/agent", path: "skills"), projectInstall: ".pi/skills",
            detection: AgentDetection(paths: [.environment("PI_CODING_AGENT_DIR", fallback: ".pi/agent", path: "")], commands: ["pi"])
        ),
        AgentDefinition(
            agent: .openHands, name: "OpenHands", symbol: "hand.raised", support: .verified,
            globalRoots: [.home(".agents/skills"), .home(".openhands/skills")],
            projectRoots: [.home(".agents/skills"), .home(".openhands/skills")],
            personalInstall: .home(".openhands/skills"), projectInstall: ".openhands/skills",
            detection: AgentDetection(paths: [.home(".openhands")], commands: ["openhands"]), documentation: docs("https://docs.openhands.dev/overview/skills"),
            maker: "All Hands · CLI"
        ),
        AgentDefinition(
            agent: .zed, name: "Zed", symbol: "z.circle", support: .verified,
            globalRoots: [.home(".agents/skills")], projectRoots: [.home(".agents/skills")],
            personalInstall: .home(".agents/skills"), projectInstall: ".agents/skills",
            detection: AgentDetection(paths: [.home(".config/zed"), app("Zed")]), documentation: docs("https://zed.dev/docs/ai/skills"),
            maker: "Zed · Editor"
        ),
        AgentDefinition(
            agent: .grokCLI, name: "Grok Build CLI", symbol: "terminal", support: .verified,
            globalRoots: [
                RootRule(.environment("GROK_HOME", fallback: ".grok", path: "skills"), depth: 6),
                .home(".agents/skills", depth: 6),
                RootRule(.home(".claude/skills"), depth: 6, excludedFolders: ["synced"]),
                .home(".cursor/skills", depth: 6),
                RootRule(.environment("GROK_HOME", fallback: ".grok", path: "bundled/skills"), depth: 6, scope: .builtIn)
            ],
            projectRoots: [.home(".grok/skills", depth: 6, walksParents: true), .home(".agents/skills", depth: 6, walksParents: true),
                           RootRule(.home(".claude/skills"), depth: 6, excludedFolders: ["synced"], walksParents: true),
                           .home(".cursor/skills", depth: 6, walksParents: true)],
            personalInstall: .environment("GROK_HOME", fallback: ".grok", path: "skills"), projectInstall: ".grok/skills",
            detection: AgentDetection(paths: [.environment("GROK_HOME", fallback: ".grok", path: "")], commands: ["grok"]),
            documentation: docs("https://docs.grok.com/build/agents-window/skills"),
            maker: "SpaceX · CLI"
        ),
        AgentDefinition(
            agent: .openClaw, name: "OpenClaw", symbol: "pawprint", support: .verified,
            globalRoots: [RootRule(.environment("OPENCLAW_STATE_DIR", fallback: ".openclaw", path: "skills"), depth: 6),
                          .home(".agents/skills", depth: 6)],
            // Its workspace `skills` folder is left out: any project can have a folder by that name.
            projectRoots: [.home(".agents/skills", depth: 6)],
            personalInstall: .environment("OPENCLAW_STATE_DIR", fallback: ".openclaw", path: "skills"), projectInstall: ".agents/skills",
            detection: AgentDetection(paths: [.environment("OPENCLAW_STATE_DIR", fallback: ".openclaw", path: ""), app("OpenClaw")],
                                      bundleIDs: ["ai.openclaw.mac"], commands: ["openclaw"]),
            documentation: docs("https://docs.openclaw.ai/tools/skills"),
            maker: "OpenClaw · App"
        ),
        AgentDefinition(
            agent: .warp, name: "Warp", symbol: "rectangle.split.2x1", support: .verified,
            globalRoots: [.home(".agents/skills"), .home(".warp/skills"), RootRule(.home(".claude/skills"), excludedFolders: ["synced"]),
                          .home(".codex/skills"), .home(".cursor/skills"), .home(".gemini/skills"), .home(".copilot/skills"),
                          .home(".factory/skills"), .home(".github/skills"), .home(".opencode/skills")],
            projectRoots: [.home(".agents/skills", walksParents: true), .home(".warp/skills", walksParents: true),
                           RootRule(.home(".claude/skills"), excludedFolders: ["synced"], walksParents: true),
                           .home(".codex/skills", walksParents: true), .home(".cursor/skills", walksParents: true),
                           .home(".gemini/skills", walksParents: true), .home(".copilot/skills", walksParents: true),
                           .home(".factory/skills", walksParents: true), .home(".github/skills", walksParents: true),
                           .home(".opencode/skills", walksParents: true)],
            personalInstall: .home(".warp/skills"), projectInstall: ".warp/skills",
            detection: AgentDetection(paths: [.home(".warp"), app("Warp")], bundleIDs: ["dev.warp.Warp-Stable"]),
            documentation: docs("https://docs.warp.dev/agents/capabilities/skills/"),
            maker: "Warp · Terminal"
        ),
        AgentDefinition(
            agent: .crush, name: "Crush", symbol: "heart", support: .verified,
            globalRoots: [RootRule(.environment("XDG_CONFIG_HOME", fallback: ".config", path: "crush/skills")),
                          RootRule(.environment("XDG_CONFIG_HOME", fallback: ".config", path: "agents/skills")),
                          .home(".agents/skills"), RootRule(.home(".claude/skills"), excludedFolders: ["synced"])],
            projectRoots: [.home(".agents/skills"), .home(".crush/skills"), RootRule(.home(".claude/skills"), excludedFolders: ["synced"]),
                           .home(".cursor/skills")],
            personalInstall: .environment("XDG_CONFIG_HOME", fallback: ".config", path: "crush/skills"), projectInstall: ".crush/skills",
            detection: AgentDetection(paths: [.environment("XDG_CONFIG_HOME", fallback: ".config", path: "crush")], commands: ["crush"]),
            documentation: docs("https://github.com/charmbracelet/crush#agent-skills"),
            maker: "Charm · CLI"
        ),
        AgentDefinition(
            agent: .kilo, name: "Kilo Code", symbol: "k.square", support: .verified,
            globalRoots: [.home(".kilo/skills"), .home(".agents/skills")], projectRoots: [.home(".kilo/skills"), .home(".agents/skills")],
            personalInstall: .home(".kilo/skills"), projectInstall: ".kilo/skills",
            detection: AgentDetection(paths: [.home(".kilo"), .home(".kilocode")], commands: ["kilo"]),
            documentation: docs("https://kilo.ai/docs/customize/skills"),
            maker: "Kilo · Extension"
        ),
        AgentDefinition(
            agent: .junie, name: "Junie", symbol: "j.circle", support: .verified,
            globalRoots: [.home(".junie/skills"), .home(".agents/skills")], projectRoots: [.home(".junie/skills"), .home(".agents/skills")],
            personalInstall: .home(".junie/skills"), projectInstall: ".junie/skills",
            detection: AgentDetection(paths: [.home(".junie")], commands: ["junie"]),
            documentation: docs("https://junie.jetbrains.com/docs/agent-skills.html"),
            maker: "JetBrains · Extension"
        )
    ]
}
