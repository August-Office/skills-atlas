import Foundation

/// The app or agent that put a copy on this Mac, as far as records and managed folders show.
///
/// This answers "who installed it", which isn't "who can read it" (`SkillLocation.agents`) or
/// "who published it" (`provenance`). Atlas never guesses from the folder a personal copy sits in:
/// any tool can write there, so a copy without a record has no installer.
public enum SkillInstaller: Hashable, Identifiable, Sendable {
    /// Built in, synced, or brought by one of the agent's plugins or extensions.
    case agent(Agent)
    case atlas
    case skillsCLI
    /// GitHub CLI's `gh skill install`, from the record it writes into SKILL.md.
    case githubCLI
    case iCloud

    public var id: String {
        switch self {
        case .agent(let agent): "agent:" + agent.rawValue
        case .atlas: "atlas"
        case .skillsCLI: "skillsCLI"
        case .githubCLI: "githubCLI"
        case .iCloud: "iCloud"
        }
    }

    public var name: String {
        switch self {
        case .agent(let agent): agent.name
        case .atlas: "Skills Atlas"
        case .skillsCLI: "Skills CLI"
        case .githubCLI: "GitHub CLI"
        case .iCloud: "iCloud"
        }
    }

    /// Agents first, in the registry's order, then the other installers.
    var rank: Int {
        switch self {
        case .agent(let agent): AgentRegistry.shared.order[agent.rawValue] ?? 500
        case .skillsCLI: 1_000
        case .githubCLI: 1_001
        case .atlas: 1_002
        case .iCloud: 1_003
        }
    }
}

extension SkillInstaller: Comparable {
    public static func < (lhs: Self, rhs: Self) -> Bool {
        lhs.rank == rhs.rank ? lhs.id < rhs.id : lhs.rank < rhs.rank
    }
}

extension SkillInstallAttribution {
    public var installer: SkillInstaller {
        switch self {
        case .atlas, .atlasManaged: .atlas
        case .skillsCLI: .skillsCLI
        case .githubCLI: .githubCLI
        case .iCloud: .iCloud
        case .plugin(let agent), .cache(let agent), .builtIn(let agent), .account(let agent): .agent(agent)
        }
    }
}

extension SkillLocation {
    public var installer: SkillInstaller? { attribution?.installer }
}

extension Skill {
    /// Who installed the skill's active copies, each once, agents first. Empty when nothing on this
    /// Mac records it.
    public var installers: [SkillInstaller] { Set(activeLocations.compactMap(\.installer)).sorted() }
}
