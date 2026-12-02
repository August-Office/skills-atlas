import AtlasCore
import Foundation

/// The skills the list shows for one filter, query and sort, with what the list derives from them.
/// Built once and shared, so a view that only needs to know "did the list change" compares a reference.
final class VisibleSkills: Sendable {
    let skills: [Skill]
    let ids: [String]
    let idSet: Set<String>
    /// The agent set most skills in the list share.
    let usualAgents: [Agent]
    /// Who installed each listed skill's copies on this page, by skill ID.
    let installs: [String: InstallSummary]
    /// The installers the page has, before narrowing to one of them.
    let installerOptions: [InstallerFilter.Option]

    /// `agentSets` holds each listed skill's agents, in any order.
    init(_ skills: [Skill], agentSets: [[Agent]], installs: [String: InstallSummary] = [:],
         installerOptions: [InstallerFilter.Option] = []) {
        self.skills = skills
        self.installs = installs
        self.installerOptions = installerOptions
        ids = skills.map(\.id)
        idSet = Set(ids)
        var counts: [[Agent]: Int] = [:]
        for agents in agentSets { counts[agents, default: 0] += 1 }
        usualAgents = counts.max { $0.value < $1.value }?.key ?? []
    }

    static let empty = VisibleSkills([], agentSets: [])

    /// The agents that load a skill, in the registry's order. Copies in the plugin cache don't count.
    static func agents(of skill: Skill, all: [Agent]) -> [Agent] {
        let found = Set(skill.locations.filter { $0.scope != .cache }.flatMap(\.agents))
        return all.filter(found.contains)
    }
}

/// Remembers the filtered and sorted list and the sidebar counts until something they depend on
/// changes: the catalog, the filter, the query, the sort or the favourites. Body evaluations that
/// change none of those (selection, hover, a sheet opening) reuse the last answer.
@MainActor
final class SkillListCache {
    private struct ListKey: Equatable {
        var version: Int
        var filter: LibraryFilter
        var query: String
        var recentOnly: Bool
        var installedBy: InstallerFilter
        var sort: LibrarySort
        var favourites: Set<String>
    }

    private struct CountKey: Equatable {
        var version: Int
        var favourites: Set<String>
    }

    private var listKey: ListKey?
    private var list = VisibleSkills.empty
    private var countKey: CountKey?
    private var counts: [LibraryFilter: Int] = [:]
    private var fields: [[String]] = []
    private var fieldsVersion = -1
    private var agentSetsList: [[Agent]] = []
    private var agentSetsVersion = -1
    private var libraryOnly: [Skill] = []
    private var libraryOnlyVersion = -1

    func visible(model: LibraryModel, filter: LibraryFilter, search: String, recentOnly: Bool,
                 installedBy: InstallerFilter = .anyone, sort: LibrarySort) -> VisibleSkills {
        guard filter.showsSkills, !filter.isProject || model.hasLoadedProject else { return .empty }
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        // Favourites only matter to the Favourites list, so other lists don't rebuild when one changes.
        let favourites = filter == .favourites ? model.favourites : []
        let key = ListKey(version: model.skillsVersion, filter: filter, query: query, recentOnly: recentOnly && filter == .all,
                          installedBy: installedBy, sort: sort, favourites: favourites)
        if key == listKey { return list }
        let searchable = query.isEmpty ? [] : searchFields(for: model)
        let agentSets = agentSets(for: model)
        var matches: [Skill] = []
        var matchedAgents: [[Agent]] = []
        var installs: [String: InstallSummary] = [:]
        var installerCounts: [InstallerFilter: Int] = [:]
        for (index, skill) in model.skills.enumerated() {
            guard filter.contains(skill, favourites: favourites),
                  query.isEmpty || searchable[index].contains(where: { $0.localizedStandardContains(query) })
            else { continue }
            let install = InstallSummary(filter.shownCopies(of: skill))
            let isIncluded = !key.recentOnly || skill.isRecentlyAdded
            // Recent leaves an installer in the menu even when none of its skills are recent.
            for option in install?.installers.map(InstallerFilter.by) ?? [.noRecord] {
                installerCounts[option, default: 0] += isIncluded ? 1 : 0
            }
            guard isIncluded, installedBy.includes(install) else { continue }
            matches.append(skill)
            matchedAgents.append(agentSets[index])
            installs[skill.id] = install
        }
        let installers = installerCounts.keys.compactMap { if case .by(let installer) = $0 { installer } else { nil } }.sorted()
        let options = (installers.map(InstallerFilter.by) + [.noRecord]).compactMap { option in
            installerCounts[option].map { InstallerFilter.Option(filter: option, count: $0) }
        }
        list = VisibleSkills(sort.sorted(matches), agentSets: matchedAgents, installs: installs, installerOptions: options)
        listKey = key
        return list
    }

    /// How many skills a filter holds. Counted once per catalog or favourites change, not once per render.
    func count(for filter: LibraryFilter, model: LibraryModel) -> Int {
        if filter.isProject && !model.hasLoadedProject { return 0 }
        let key = CountKey(version: model.skillsVersion, favourites: model.favourites)
        if key != countKey {
            countKey = key
            counts = [:]
        }
        if let known = counts[filter] { return known }
        let favourites = key.favourites
        let count = model.skills.count { filter.contains($0, favourites: favourites) }
        counts[filter] = count
        return count
    }

    /// The text a search looks through, one list per skill in catalog order: every copy's name,
    /// description, id, origin and author. Worked out once per catalog, not once per keystroke.
    private func searchFields(for model: LibraryModel) -> [[String]] {
        if fieldsVersion == model.skillsVersion, fields.count == model.skills.count { return fields }
        fields = model.skills.map { skill in
            skill.locations.flatMap { location in
                [location.manifest.name, location.manifest.description, location.id, location.origin ?? "",
                 location.author?.name ?? ""].filter { !$0.isEmpty }
            }
        }
        fieldsVersion = model.skillsVersion
        return fields
    }

    /// Each skill's agents, in catalog order. Worked out once per catalog.
    private func agentSets(for model: LibraryModel) -> [[Agent]] {
        if agentSetsVersion == model.skillsVersion, agentSetsList.count == model.skills.count { return agentSetsList }
        let all = Agent.allCases
        agentSetsList = model.skills.map { VisibleSkills.agents(of: $0, all: all) }
        agentSetsVersion = model.skillsVersion
        return agentSetsList
    }

    /// Every skill except those that exist only in the plugin cache, in catalog order.
    func libraryOnly(model: LibraryModel) -> [Skill] {
        if libraryOnlyVersion == model.skillsVersion { return libraryOnly }
        libraryOnly = model.skills.filter { !$0.isCacheOnly }
        libraryOnlyVersion = model.skillsVersion
        return libraryOnly
    }
}
