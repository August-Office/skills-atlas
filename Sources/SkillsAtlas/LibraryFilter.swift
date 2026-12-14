import AtlasCore
import Foundation

/// What the sidebar shows: a page such as Home, or a filtered list of skills.
/// Home includes Discover; Recently Added is a switch inside All Skills.
enum LibraryFilter: Hashable {
    case home, activity, recentChanges, updates, health, all, favourites, variants, cache, agent(Agent), project(UUID)

    var showsSkills: Bool { ![.home, .activity, .recentChanges, .updates, .health].contains(self) }

    var isAgent: Bool {
        if case .agent = self { true } else { false }
    }

    var isProject: Bool {
        if case .project = self { true } else { false }
    }

    /// Lists scoped to one agent or project, where row actions act on that scope's copies.
    var isScoped: Bool { isAgent || isProject }

    /// The copies the list is showing for a row action.
    func includesLocation(_ location: SkillLocation) -> Bool {
        switch self {
        case .agent(let agent): location.scope != .cache && location.agents.contains(agent)
        case .project: location.scope == .project
        case .cache: location.scope == .cache
        default: true
        }
    }

    var title: String {
        switch self {
        case .home: "Home"
        case .activity: "Activity"
        case .recentChanges: "History"
        case .updates: "Updates"
        case .health: "Health"
        case .all: "All Skills"
        case .favourites: "Favourites"
        case .variants: "Compare Copies"
        case .cache: "Plugin Cache"
        case .agent(let agent): agent.name
        case .project: "Project"
        }
    }

    var icon: String {
        switch self {
        case .home: "house"
        case .activity: "chart.bar"
        case .recentChanges: "clock.arrow.circlepath"
        case .updates: "arrow.down.circle"
        case .health: "stethoscope"
        case .all: "square.grid.2x2"
        case .favourites: "star"
        case .variants: "square.on.square"
        case .cache: "shippingbox"
        case .agent(let agent): agent.icon
        case .project: "folder"
        }
    }

    /// What a sidebar row is for, on hover. Agents and projects have their own.
    var help: String {
        switch self {
        case .home: "What needs you, and where you left off"
        case .all: "Every skill on this Mac"
        case .favourites: "Skills you’ve starred"
        case .updates: "See which skills have a newer version"
        case .activity: "See which skills your agents use"
        case .recentChanges: "What Atlas changed, and how to undo it"
        case .health: "Problems in your skills, and how to fix them"
        case .variants: "Review different versions and copies Atlas couldn’t compare"
        case .cache: "Plugin skills Codex keeps, including old versions"
        case .agent, .project: ""
        }
    }

    func contains(_ skill: Skill, favourites: Set<String> = []) -> Bool {
        switch self {
        case .home, .activity, .recentChanges, .updates, .health: false
        case .all: !skill.isCacheOnly
        case .favourites: favourites.contains(skill.id)
        case .variants: skill.needsCopyReview && !skill.isCacheOnly
        case .cache, .agent, .project: skill.locations.contains(where: includesLocation)
        }
    }
}

enum LibrarySort: String, CaseIterable, Identifiable {
    case name, recentlyAdded, lastModified

    var id: Self { self }

    var title: String {
        switch self {
        case .name: "Name"
        case .recentlyAdded: "Recently Added"
        case .lastModified: "Last Modified"
        }
    }

    func sorted(_ skills: [Skill]) -> [Skill] {
        switch self {
        case .name: skills
        case .recentlyAdded:
            skills.sorted { ($0.addedDate ?? .distantPast) > ($1.addedDate ?? .distantPast) }
        case .lastModified:
            skills.sorted { ($0.lastModified ?? .distantPast) > ($1.lastModified ?? .distantPast) }
        }
    }
}

extension Skill {
    /// When the skill arrived on this Mac: Atlas's install date, else the folder's creation date.
    /// "First seen" isn't used because it's today for everything on a fresh history.
    var addedDate: Date? {
        latestInstall ?? activeLocations.compactMap { $0.installedAt ?? $0.folderCreatedAt }.max()
    }

    /// Installed or first seen in the last two weeks: what All Skills shows under Recently Added.
    var isRecentlyAdded: Bool {
        !isCacheOnly && (addedDate ?? .distantPast) > AtlasClock.now.addingTimeInterval(-14 * 86_400)
    }
}
