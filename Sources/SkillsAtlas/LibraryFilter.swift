import AtlasCore
import Foundation

/// What the sidebar shows: a page such as Home, or a filtered list of skills.
enum LibraryFilter: Hashable {
    case home, discover, activity, updates, health, all, favourites, recent, variants, cache, agent(Agent), project(UUID)

    var showsSkills: Bool { ![.home, .discover, .activity, .updates, .health].contains(self) }

    var isAgent: Bool {
        if case .agent = self { true } else { false }
    }

    var title: String {
        switch self {
        case .home: "Home"
        case .discover: "Discover"
        case .activity: "Activity"
        case .updates: "Updates"
        case .health: "Health"
        case .all: "All skills"
        case .favourites: "Favourites"
        case .recent: "Recently added"
        case .variants: "Multiple versions"
        case .cache: "Plugin cache"
        case .agent(let agent): agent.name
        case .project: "Project"
        }
    }

    var icon: String {
        switch self {
        case .home: "house"
        case .discover: "globe"
        case .activity: "chart.bar"
        case .updates: "arrow.down.circle"
        case .health: "stethoscope"
        case .all: "square.grid.2x2"
        case .favourites: "star"
        case .recent: "clock"
        case .variants: "square.on.square"
        case .cache: "shippingbox"
        case .agent(let agent): agent.icon
        case .project: "folder"
        }
    }

    func contains(_ skill: Skill, favourites: Set<String> = []) -> Bool {
        switch self {
        case .home, .discover, .activity, .updates, .health: false
        case .all: !skill.isCacheOnly
        case .favourites: favourites.contains(skill.id)
        case .recent: !skill.isCacheOnly && (skill.addedDate ?? .distantPast) > Date().addingTimeInterval(-14 * 86_400)
        case .variants: skill.hasDifferentPackages && !skill.isCacheOnly
        case .cache: skill.locations.contains { $0.scope == .cache }
        case .agent(let agent): skill.locations.contains { $0.scope != .cache && $0.agents.contains(agent) }
        case .project: skill.locations.contains { $0.scope == .project }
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
}
