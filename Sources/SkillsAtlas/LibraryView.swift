import AppKit
import AtlasCore
import SwiftUI

private enum LibraryFilter: Hashable {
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

struct LibraryView: View {
    let model: LibraryModel
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var filter: LibraryFilter? = .home
    @State private var search = ""
    @FocusState private var searchFocused: Bool
    @FocusState private var sidebarFocused: Bool
    @State private var focusSearchOnOpen = false
    @State private var skillToReveal: String?
    @AppStorage("showLibraryTools") private var showLibraryTools = false
    @State private var showIssues = false
    @State private var showICloud = false
    @State private var directorySearch = DirectorySearch()
    @AppStorage("librarySort") private var sortOrder = LibrarySort.name.rawValue
    @State private var renamingProject: ProjectStatus?
    @State private var projectName = ""
    @State private var detailWidth: CGFloat = 985
    @Namespace private var sidebarSelection

    private var currentFilter: LibraryFilter { filter ?? .home }

    private var visibleSkills: [Skill] {
        guard currentFilter.showsSkills else { return [] }
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        return model.skills.filter { skill in
            currentFilter.contains(skill, favourites: model.favourites) && (query.isEmpty || skill.locations.contains { location in
                [location.manifest.name, location.manifest.description, location.id, location.origin ?? "",
                 location.author?.name ?? ""]
                    .contains { $0.localizedStandardContains(query) }
            })
        }
    }

    var body: some View {
        @Bindable var model = model
        let skills = LibrarySort(rawValue: sortOrder)?.sorted(visibleSkills) ?? visibleSkills
        let selection = skills.first { $0.id == model.selectedSkillID }

        navigation(skills, selection: selection)
        .font(AtlasFont.body)
        .toolbar { libraryToolbar }
        .task { await model.refresh() }
        .task(id: model.iCloudEnabled) {
            guard model.iCloudEnabled else { return }
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(30)) }
                catch { return }
                await model.syncICloud()
            }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { Task { await model.syncICloud() } }
        }
        .task(id: currentFilter) {
            model.multiSelection = []
            if Self.toolFilters.contains(currentFilter) { showLibraryTools = true }
            if currentFilter == .cache { await model.loadPluginCache() }
        }
        .onChange(of: skills.map(\.id), initial: true) { previousIDs, ids in
            // Removed skills leave the selection; one left over goes back to single selection.
            model.multiSelection.formIntersection(ids)
            if model.multiSelection.count == 1 { model.selectedSkillID = model.multiSelection.first; model.multiSelection = [] }
            guard currentFilter.showsSkills else { return }
            if let selected = model.selectedSkillID, ids.contains(selected) { return }
            let next: String?
            if let selected = model.selectedSkillID, let index = previousIDs.firstIndex(of: selected),
               !ids.isEmpty, !model.skills.contains(where: { $0.id == selected }) {
                next = ids[min(index, ids.count - 1)]
            } else {
                next = ids.first
            }
            // Changing the List selection while the table is reloading is reentrant. Wait a turn.
            DispatchQueue.main.async { model.selectedSkillID = next }
        }
        .task(id: selection?.id) {
            // Count a skill as opened only once someone stays on it, not when it's auto-selected.
            guard let id = selection?.id else { return }
            do { try await Task.sleep(for: .seconds(1.5)) } catch { return }
            model.recordOpening(id)
        }
        .onChange(of: model.installedSkillID) { _, id in
            if let id {
                openLibrary(skillID: id)
                model.installedSkillID = nil
            }
        }
        .sheet(isPresented: $model.reviewingPluginCache) { PluginCacheReviewSheet(model: model) }
        .sheet(item: $model.importing) { ImportSheet(request: $0, model: model) }
        .sheet(item: $model.removing) { RemoveSkillSheet(request: $0, model: model) }
        .sheet(item: $model.bulkRemoval) { BulkRemoveSheet(request: $0, model: model) }
        .sheet(item: $model.editing) { SkillEditorView(request: $0, model: model) }
        .sheet(isPresented: $model.creatingSkill) { NewSkillSheet(model: model) }
        .sheet(item: $model.planRequest) { PlanReviewSheet(request: $0, model: model) }
        .sheet(isPresented: $model.showingCollections, onDismiss: model.runAfterSheet) { CollectionsView(model: model) }
        .sheet(isPresented: $model.showingMatrix) { AvailabilityMatrixView(model: model) }
        .sheet(item: $model.portabilitySheet, onDismiss: model.runAfterSheet) { PortabilitySheetView(sheet: $0, model: model) }
        .alert("Rename Project", isPresented: Binding(get: { renamingProject != nil }, set: { if !$0 { renamingProject = nil } })) {
            TextField("Name", text: $projectName)
            Button("Rename") {
                if let status = renamingProject { Task { await model.renameProject(status.id, to: projectName) } }
            }
            Button("Cancel", role: .cancel) {}
        }
        .onChange(of: renamingProject?.id) { _, _ in projectName = renamingProject?.project.name ?? "" }
        .task(id: model.removalSummary) {
            guard model.removalSummary != nil else { return }
            do { try await Task.sleep(for: .seconds(6)) }
            catch { return }
            model.removalSummary = nil
        }
        .alert("Skills Atlas", isPresented: Binding(
            get: { model.notification != nil },
            set: { if !$0 { model.notification = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(model.notification ?? "")
        }
        #if DEBUG
        .task { await runSnapshots() }
        #endif
    }

    private func navigation(_ skills: [Skill], selection: Skill?) -> some View {
        NavigationSplitView {
            sidebar.navigationSplitViewColumnWidth(min: 175, ideal: 195, max: 220)
        } detail: {
            detail(skills, selection: selection)
                .foregroundStyle(AtlasColor.ink)
                .tint(AtlasColor.ink)
        }
        .navigationSplitViewStyle(.balanced)
    }

    @ViewBuilder
    private func detail(_ skills: [Skill], selection: Skill?) -> some View {
            switch currentFilter {
            case .home:
                HomeDashboard(model: model, browseLibrary: { openLibrary() }, discover: { filter = .discover },
                              openSkill: { openLibrary(skillID: $0) }, openICloud: { showICloud = true })
            case .discover:
                DirectoryView(search: directorySearch, model: model, openLibrarySkill: { openLibrary(skillID: $0) })
            case .activity:
                ActivityView(model: model, openSkill: { openLibrary(skillID: $0) })
            case .updates:
                UpdatesView(model: model, openSkill: { openLibrary(skillID: $0) })
            case .health:
                HealthView(model: model, openSkill: { openLibrary(skillID: $0) })
            default:
                // An HStack with a computed list width, not HSplitView: when the window shrank, the
                // split view kept the list at its width and pushed the inspector and sidebar off-screen.
                HStack(spacing: 0) {
                    libraryList(skills)
                        .frame(width: Self.listWidth(for: detailWidth))
                    Rectangle().fill(AtlasColor.border).frame(width: 1)
                        .accessibilityHidden(true)
                    Group {
                        let chosen = skills.filter { model.multiSelection.contains($0.id) }
                        if chosen.count > 1 {
                            BulkSelectionView(count: chosen.count, agent: currentAgent,
                                              remove: { reviewBulkRemoval(skills) },
                                              clear: { model.multiSelection = [] })
                        } else {
                            inspector(selection)
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { detailWidth = $0 }
            }
    }

    /// The list takes about 40% of the detail column, between 245 and 360 pt. Past 360 pt it
    /// stops helping and only takes room from the inspector.
    private static func listWidth(for detailWidth: CGFloat) -> CGFloat {
        min(360, max(245, (detailWidth * 0.4).rounded()))
    }

    @ViewBuilder
    private func inspector(_ selection: Skill?) -> some View {
        if let selection {
            SkillInspector(skill: selection, model: model, openDirectorySkill: { skill in
                directorySearch.show(skill)
                filter = .discover
            })
            .id(selection.id)
        } else {
            ContentUnavailableView("Choose a Skill", systemImage: "doc.text.magnifyingglass",
                                   description: Text("Select a skill to read its instructions and see where it lives."))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(AtlasColor.canvas)
        }
    }

    private func openLibrary(skillID: String? = nil) {
        filter = .all
        search = ""
        if let skillID {
            model.selectedSkillID = skillID
            skillToReveal = skillID
        }
    }

    private func findInLibrary() {
        if !currentFilter.showsSkills {
            focusSearchOnOpen = true
            openLibrary()
        } else {
            searchFocused = true
        }
    }

    @ToolbarContentBuilder
    private var libraryToolbar: some ToolbarContent {
        ToolbarItemGroup {
            Button(action: findInLibrary) {
                Label("Find in Library", systemImage: "magnifyingglass")
            }
            .keyboardShortcut("f", modifiers: .command)
            .help("Search skills in the library (⌘F)")

            Button { Task { await model.refresh() } } label: {
                if model.loading {
                    ProgressView().controlSize(.small).accessibilityLabel("Refreshing library")
                } else {
                    Label("Refresh Library", systemImage: "arrow.clockwise")
                }
            }
            .help("Look for changes in your skill folders")
            .disabled(model.loading)

            Button { showICloud.toggle() } label: {
                Label("iCloud Sync", systemImage: iCloudIcon)
            }
            .help("Share skills across your Macs")
            .popover(isPresented: $showICloud) { iCloudSettings }
        }

        ToolbarItem(placement: .primaryAction) {
            Button { model.chooseImport() } label: {
                Label("Install Skill", systemImage: "plus")
                    .labelStyle(.titleAndIcon)
            }
            .buttonStyle(AtlasButtonStyle(prominent: true))
            .help("Install from a folder with a SKILL.md file")
        }
    }

    private var iCloudIcon: String {
        if model.iCloudError != nil || model.iCloudReport?.issues.isEmpty == false {
            return "exclamationmark.icloud"
        }
        return model.iCloudEnabled ? "checkmark.icloud" : "icloud"
    }

    private var iCloudSettings: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("iCloud Sync", systemImage: "icloud")
                .font(AtlasFont.section)
                .accessibilityAddTraits(.isHeader)
            Text(model.iCloudEnabled
                 ? "Use Add to iCloud in a skill’s location menu. Atlas syncs changes while it’s open."
                 : "Share personal skills across Macs on the same Apple Account. Turn on sync to install shared copies here.")
                .foregroundStyle(AtlasColor.muted)
                .fixedSize(horizontal: false, vertical: true)

            if model.iCloudWorking {
                ProgressView("Checking iCloud Drive…").controlSize(.small)
            } else if let error = model.iCloudError {
                Label(error, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(AtlasColor.muted)
                    .copyable(error)
            } else if let report = model.iCloudReport {
                Text("\(report.count) \(report.count == 1 ? "shared copy" : "shared copies") in iCloud Drive")
                    .font(AtlasFont.label)
                if report.downloading > 0 {
                    Text("Waiting for \(report.downloading) \(report.downloading == 1 ? "download" : "downloads") from iCloud.")
                        .foregroundStyle(AtlasColor.muted)
                }
                if !report.issues.isEmpty {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 8) {
                            ForEach(report.issues, id: \.self) { issue in
                                Label(issue, systemImage: "exclamationmark.triangle")
                                    .copyable(issue)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(maxHeight: 150)
                }
                if !report.removedCopies.isEmpty {
                    AtlasDivider()
                    Text("Removed from This Mac").font(AtlasFont.section)
                    ScrollView {
                        VStack(alignment: .leading, spacing: 8) {
                            ForEach(report.removedCopies) { copy in
                                HStack {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(copy.name).lineLimit(1)
                                        AgentLabel(agent: copy.agent)
                                            .font(AtlasFont.caption)
                                            .foregroundStyle(AtlasColor.muted)
                                    }
                                    Spacer()
                                    Button("Restore") { Task { await model.updateICloud(.restore(copy)) } }
                                        .buttonStyle(AtlasButtonStyle())
                                        .accessibilityLabel("Restore \(copy.name) for \(copy.agent.name)")
                                }
                            }
                        }
                    }
                    .frame(maxHeight: min(144, CGFloat(report.removedCopies.count) * 40))
                }
            }

            HStack {
                if model.iCloudEnabled {
                    Button("Turn Off") { Task { await model.disableICloud() } }
                        .buttonStyle(AtlasButtonStyle())
                    Spacer()
                    Button("Sync Now") { Task { await model.syncICloud() } }
                        .buttonStyle(AtlasButtonStyle(prominent: true))
                } else {
                    Spacer()
                    Button("Turn On") { Task { await model.enableICloud() } }
                        .buttonStyle(AtlasButtonStyle(prominent: true))
                }
            }
            .disabled(model.iCloudWorking)
        }
        .font(AtlasFont.body)
        .foregroundStyle(AtlasColor.ink)
        .padding(16)
        .frame(width: 340)
        .background(AtlasColor.canvas)
    }

    private static let mainFilters: [LibraryFilter] = [.home, .all, .discover, .favourites, .recent]
    private static let toolFilters: [LibraryFilter] = [.updates, .activity, .health, .variants, .cache]

    private var agentFilters: [LibraryFilter] {
        var agents = model.relevantAgents
        if case .agent(let selected) = currentFilter, !agents.contains(selected) { agents.append(selected) }
        return agents.map { .agent($0) }
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Custom rows instead of List(selection:): the system sidebar highlight changes with window
            // activation (accent, graphite, black) and our ink text can't follow it in every state.
            // The top safe area is ignored and replaced by a fixed inset. Letting SwiftUI apply the
            // safe area put the rows on screen about 60 pt below where their click areas were.
            ScrollView {
                sidebarRows.padding(.top, Self.sidebarTopClearance)
            }
            .frame(maxHeight: .infinity, alignment: .top)
            .ignoresSafeArea(.container, edges: .top)
        }
        .background(AtlasColor.inset)
    }

    /// Clears the traffic lights and the unified toolbar, which sit over the top of the sidebar.
    private static let sidebarTopClearance: CGFloat = 52

    private var sidebarRows: some View {
        VStack(alignment: .leading, spacing: 2) {
            sidebarHeading("Library").padding(.top, 6)
            ForEach(Self.mainFilters, id: \.self) { filterRow($0) }

            // A heading like the others, not a DisclosureGroup: its indent and row spacing made the
            // tool rows look like a different list and truncated their titles.
            Button {
                withAnimation(reduceMotion ? nil : .snappy(duration: 0.2)) { showLibraryTools.toggle() }
            } label: {
                HStack(spacing: 4) {
                    Text("Library Tools")
                    Spacer(minLength: 4)
                    Image(systemName: "chevron.right")
                        .font(AtlasIcon.disclosure)
                        .rotationEffect(.degrees(showLibraryTools ? 90 : 0))
                        .accessibilityHidden(true)
                }
                .font(AtlasFont.caption)
                .foregroundStyle(AtlasColor.muted)
                .padding(.horizontal, AtlasSpace.s)
                .padding(.bottom, AtlasSpace.xs)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(.top, AtlasSpace.l)
            .accessibilityAddTraits(.isHeader)
            .accessibilityValue(showLibraryTools ? "Expanded" : "Collapsed")
            if showLibraryTools {
                ForEach(Self.toolFilters, id: \.self) { filterRow($0) }
            }

            sidebarHeading("Projects").padding(.top, AtlasSpace.l)
            ForEach(model.projects) { status in projectRow(status) }
            // Same row and icon column as the filters, so its plus lines up with the icons above.
            Button { model.chooseProject() } label: {
                SidebarRow(title: "Add Project…", icon: "plus", agent: nil, count: nil, selected: false, muted: true)
            }
            .buttonStyle(SidebarButtonStyle(selected: false, focused: false, namespace: sidebarSelection))

            sidebarHeading("Agents").padding(.top, AtlasSpace.l)
            ForEach(agentFilters, id: \.self) { filterRow($0) }
            if model.agentStatuses.contains(where: { !$0.isDetected }) {
                SettingsLink {
                    Text("More Agents…").font(AtlasFont.caption).foregroundStyle(AtlasColor.muted)
                }
                .buttonStyle(.plain)
                .padding(.horizontal, 8)
                .padding(.top, 2)
                .help("See all supported agents in Settings")
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        // The selection pill slides between rows, like the inspector tabs and segmented controls.
        .animation(reduceMotion ? nil : AtlasMotion.selection, value: currentFilter)
        .focusable()
        .focused($sidebarFocused)
        .focusEffectDisabled()
        // Click an agent, press ⌘A, then Delete: the list doesn't need focus first.
        .onCommand(#selector(NSResponder.selectAll(_:))) { selectAllSkills() }
        .onDeleteCommand { reviewBulkRemoval(visibleSortedSkills) }
        .onMoveCommand { direction in
            let projects = model.projects.filter { $0.availability.isAvailable }.map { LibraryFilter.project($0.id) }
            let rows = Self.mainFilters + (showLibraryTools ? Self.toolFilters : []) + projects + agentFilters
            guard let index = rows.firstIndex(of: currentFilter) else {
                // A tool can stay open after its sidebar group is collapsed.
                if direction == .up, let previous = Self.mainFilters.last { select(previous) }
                if direction == .down, let next = (projects + agentFilters).first { select(next) }
                return
            }
            switch direction {
            case .up: select(rows[max(0, index - 1)])
            case .down: select(rows[min(rows.count - 1, index + 1)])
            default: break
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Sidebar")
    }

    private var currentAgent: Agent? {
        if case .agent(let agent) = currentFilter { agent } else { nil }
    }

    private var visibleSortedSkills: [Skill] {
        LibrarySort(rawValue: sortOrder)?.sorted(visibleSkills) ?? visibleSkills
    }

    private func isHighlighted(_ id: String) -> Bool {
        model.multiSelection.count > 1 ? model.multiSelection.contains(id) : model.selectedSkillID == id
    }

    private func selectAllSkills() {
        guard currentFilter.showsSkills else { return }
        let ids = visibleSortedSkills.map(\.id)
        if ids.count > 1 { model.multiSelection = Set(ids) } else { model.selectedSkillID = ids.first }
    }

    /// Delete key and the bulk panel's button. One selected skill keeps the per-copy sheet.
    private func reviewBulkRemoval(_ skills: [Skill]) {
        guard currentFilter.showsSkills, currentFilter != .cache else { return }
        let chosen = skills.filter { model.multiSelection.contains($0.id) }
        if chosen.count > 1 {
            var projectOnly = false
            if case .project = currentFilter { projectOnly = true }
            model.bulkRemoval = BulkRemovalRequest(skills: chosen, agent: currentAgent, projectOnly: projectOnly)
        } else if let skill = skills.first(where: { $0.id == model.selectedSkillID }),
                  skill.locations.contains(where: \.canRemove) {
            if let agent = currentAgent {
                // Even for one skill, the Delete key in an agent view only offers that agent's copies.
                model.bulkRemoval = BulkRemovalRequest(skills: [skill], agent: agent, projectOnly: false)
            } else {
                model.reviewRemoval(of: skill)
            }
        }
    }

    private func select(_ value: LibraryFilter) {
        if case .project(let id) = value {
            guard model.projects.first(where: { $0.id == id })?.availability.isAvailable == true else { return }
            model.activateProject(id)
        }
        filter = value
    }

    private func title(for value: LibraryFilter) -> String {
        if case .project(let id) = value { return model.projects.first { $0.id == id }?.project.name ?? "Project" }
        return value.title
    }

    private func projectRow(_ status: ProjectStatus) -> some View {
        let value = LibraryFilter.project(status.id)
        let selected = currentFilter == value
        let available = status.availability.isAvailable
        return Button { select(value) } label: {
            SidebarRow(
                title: status.project.name,
                icon: available ? "folder" : "exclamationmark.triangle",
                agent: nil,
                count: selected && model.hasLoaded ? model.skills.count { value.contains($0) } : nil,
                selected: selected
            )
            .opacity(available ? 1 : 0.6)
        }
        .buttonStyle(SidebarButtonStyle(selected: selected, focused: selected && sidebarFocused, namespace: sidebarSelection))
        .help(available ? status.project.path : status.availability.message)
        .contextMenu {
            Button("Reveal in Finder") { NSWorkspace.shared.activateFileViewerSelecting([status.project.url]) }
                .disabled(!available)
            Button("Rename…") { renamingProject = status }
            ForEach(status.availability.recoveryActions, id: \.self) { action in
                switch action {
                case .useMovedLocation(let url):
                    Button("Use \((url.path as NSString).abbreviatingWithTildeInPath)") { Task { await model.recover(status, action) } }
                case .locate:
                    Button("Locate Folder…") { Task { await model.recover(status, action) } }
                case .connectVolume, .remove:
                    EmptyView()
                }
            }
            Divider()
            Button("Compare Skills Across Projects…") { model.showingMatrix = true }
            Button("Write Lockfile…") { model.writeLockfile(for: status.project) }.disabled(!available)
            Button("Verify Lockfile") { model.verifyLockfile(for: status.project) }.disabled(!available)
            Divider()
            Button("Remove from Atlas", role: .destructive) { Task { await model.removeProject(status.id) } }
        }
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func sidebarHeading(_ title: String) -> some View {
        Text(title)
            .font(AtlasFont.caption)
            .foregroundStyle(AtlasColor.muted)
            .padding(.horizontal, AtlasSpace.s)
            .padding(.bottom, AtlasSpace.xs)
            .accessibilityAddTraits(.isHeader)
    }

    private func sidebarCount(for filter: LibraryFilter) -> Int? {
        guard filter.showsSkills, model.hasLoaded else { return nil }
        if case .agent(let agent) = filter { return model.skillCountsByAgent[agent, default: 0] }
        if filter == .cache && !model.hasLoadedPluginCache { return nil }
        return model.skills.count { filter.contains($0, favourites: model.favourites) }
    }

    private func filterRow(_ value: LibraryFilter) -> some View {
        let selected = currentFilter == value
        return Button { select(value) } label: {
            SidebarRow(
                title: value.title,
                icon: value.icon,
                agent: { if case .agent(let agent) = value { agent } else { nil } }(),
                count: sidebarCount(for: value),
                selected: selected
            )
        }
        .buttonStyle(SidebarButtonStyle(selected: selected, focused: selected && sidebarFocused, namespace: sidebarSelection))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func libraryList(_ skills: [Skill]) -> some View {
        @Bindable var model = model

        return VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 12) {
                Text(title(for: currentFilter)).atlasHeading()
                    .accessibilityAddTraits(.isHeader)
                if currentFilter == .cache {
                    Text("Codex keeps plugin versions here. Review the cache to see which older versions you can remove.")
                        .font(AtlasFont.caption)
                        .foregroundStyle(AtlasColor.muted)
                    Button("Review Cache…") { model.reviewingPluginCache = true }
                        .buttonStyle(AtlasButtonStyle())
                }
                HStack(spacing: 8) {
                    AtlasSearchField(prompt: "Search skills", accessibilityTitle: "Search skills",
                                     text: $search, focus: $searchFocused)
                    Menu {
                        Picker("Sort By", selection: $sortOrder) {
                            ForEach(LibrarySort.allCases) { Text($0.title).tag($0.rawValue) }
                        }
                        .pickerStyle(.inline)
                    } label: {
                        Label("Sort", systemImage: "arrow.up.arrow.down")
                            .labelStyle(.iconOnly)
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                    .help("Sort skills")
                }
                    .onAppear {
                        if focusSearchOnOpen {
                            searchFocused = true
                            focusSearchOnOpen = false
                        }
                    }
            }
            .padding(16)

            AtlasDivider()
            if currentFilter == .cache && !model.hasLoadedPluginCache {
                ProgressView("Scanning plugin cache…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if !model.hasLoaded && model.loading {
                ProgressView("Scanning this Mac…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if skills.isEmpty {
                Group {
                    if search.isEmpty {
                        ContentUnavailableView {
                            Label(emptyLibraryTitle, systemImage: currentFilter.icon)
                        } description: {
                            Text(emptyLibraryDetail)
                        } actions: {
                            if currentFilter == .all || currentFilter.isAgent {
                                Button("Install Skill…") { model.chooseImport() }
                                    .buttonStyle(AtlasButtonStyle())
                            }
                        }
                    } else {
                        ContentUnavailableView {
                            Label("No Results for “\(search)”", systemImage: "magnifyingglass")
                        } description: {
                            Text(currentFilter == .all ? "Check the spelling or try a shorter search."
                                 : "Nothing in \(currentFilter.title) matches. Try All Skills.")
                        } actions: {
                            HStack {
                                Button("Clear Search") { search = ""; searchFocused = true }
                                if currentFilter != .all {
                                    Button("Search All Skills") {
                                        let query = search
                                        filter = .all
                                        search = query
                                    }
                                }
                            }
                            .buttonStyle(AtlasButtonStyle())
                        }
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollViewReader { proxy in
                    // Never hand the table an ID it doesn't contain: AppKit would clear it mid-update.
                    let selection = Binding<Set<String>>(
                        get: {
                            let visible = model.multiSelection.filter { id in skills.contains { $0.id == id } }
                            if visible.count > 1 { return visible }
                            return skills.contains { $0.id == model.selectedSkillID } ? [model.selectedSkillID!] : []
                        },
                        set: { ids in
                            if ids.count > 1 {
                                model.multiSelection = ids
                            } else {
                                model.multiSelection = []
                                model.selectedSkillID = ids.first
                            }
                        }
                    )
                    List(skills, selection: selection) { skill in
                        // The highlight is a row input: the table doesn't redraw row backgrounds when
                        // selection is set from code (⌘A from the sidebar), only when the row changes.
                        HighlightedSkillRow(skill: skill, highlighted: model.multiSelection.count > 1 && model.multiSelection.contains(skill.id))
                            .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16))
                            .listRowBackground(isHighlighted(skill.id) ? AtlasColor.selected : AtlasColor.canvas)
                            .listRowSeparatorTint(AtlasColor.border)
                            .tag(skill.id)
                            .id(skill.id)
                            .contextMenu {
                                Button(model.favourites.contains(skill.id) ? "Remove from Favourites" : "Add to Favourites") {
                                    model.toggleFavourite(skill.id)
                                }
                                Button("Edit Instructions…") { model.edit(skill.locations[0]) }
                                Divider()
                                Button("Install Copy…") { model.reviewImport(folder: skill.locations[0].folder) }
                                Button("Copy to Project…") { model.portabilitySheet = .copyToProject(skill) }
                                Button("Add to Collection…") { model.portabilitySheet = .addToCollection(skill) }
                                Button("Export Skill…") { model.portabilitySheet = .exportSkill(skill) }
                                Button("Reveal in Finder") {
                                    NSWorkspace.shared.activateFileViewerSelecting(skill.locations.map(\.file))
                                }
                                Button("Copy Name") {
                                    NSPasteboard.general.clearContents()
                                    NSPasteboard.general.setString(skill.manifest.name, forType: .string)
                                }
                                if skill.locations.contains(where: \.canRemove) {
                                    Divider()
                                    Button(role: .destructive) {
                                        model.reviewRemoval(of: skill)
                                    } label: {
                                        Label("Remove Copies…", systemImage: "trash")
                                    }
                                }
                            }
                    }
                    .listStyle(.plain)
                    .scrollContentBackground(.hidden)
                    .onDeleteCommand { reviewBulkRemoval(skills) }
                    // Each filter is a different dataset. A fresh table avoids diffing 62 → 233 rows while
                    // the selected row disappears, which made AppKit update selection mid-reload.
                    .id(currentFilter)
                    .onChange(of: skillToReveal, initial: true) { _, id in
                        guard let id else { return }
                        if skills.contains(where: { $0.id == id }) { proxy.scrollTo(id) }
                        skillToReveal = nil
                    }
                }
            }
            AtlasDivider()
            HStack {
                if model.loading {
                    ProgressView().controlSize(.small)
                    Text("Scanning…")
                } else if let summary = model.removalSummary {
                    Label(summary, systemImage: "checkmark.circle")
                } else {
                    Text("\(skills.count) \(skills.count == 1 ? "skill" : "skills")")
                }

                Spacer()
                if !model.issues.isEmpty {
                    Button { showIssues.toggle() } label: {
                        Label("Scan issues", systemImage: "exclamationmark.triangle")
                            .labelStyle(.iconOnly)
                    }
                    .buttonStyle(.borderless)
                    .popover(isPresented: $showIssues) {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("Scan Issues").font(AtlasFont.section)
                            ScrollView {
                                ForEach(model.issues) { issue in
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(issue.title).font(AtlasFont.label)
                                        if let path = issue.path {
                                            Text((path as NSString).abbreviatingWithTildeInPath)
                                                .font(AtlasFont.mono)
                                                .foregroundStyle(AtlasColor.muted)
                                        }
                                        Text(issue.message)
                                    }
                                    .copyable([issue.title, issue.path, issue.message].compactMap { $0 }.joined(separator: "\n"))
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(.bottom, 6)
                                }
                            }
                        }
                        .padding(16)
                        .frame(width: 380, height: 220, alignment: .topLeading)
                    }
                }
            }
            .font(AtlasFont.caption)
            .foregroundStyle(AtlasColor.muted)
            .padding(.horizontal, AtlasSpace.l)
            .padding(.vertical, AtlasSpace.s)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(AtlasColor.canvas)
    }

    private var emptyLibraryDetail: String {
        switch currentFilter {
        case .favourites: "Choose Add to Favourites on a skill to keep it here."
        case .recent: "Skills installed or first seen in the last two weeks appear here."
        case .variants: "All copies of each skill match, including their supporting files."
        case .cache: "Codex hasn’t cached any plugin skills on this Mac."
        case .agent(let agent): "Install a skill for \(agent.name) or add a project in the sidebar."
        case .project: "This project has no skill folders yet. Install a skill and choose this project."
        default: "Install a skill from a folder, or find one in Discover."
        }
    }

    private var emptyLibraryTitle: String {
        switch currentFilter {
        case .home, .discover, .activity, .updates, .health: "No Skills Yet"
        case .all: "No Skills Yet"
        case .favourites: "No Favourites"
        case .recent: "Nothing New"
        case .variants: "No Different Versions"
        case .cache: "No Cached Skills"
        case .agent(let agent): "No Skills for \(agent.name)"
        case .project: "No Project Skills"
        }
    }
}

private struct SkillRow: View {
    let skill: Skill

    private var agents: [Agent] {
        let found = Set(skill.locations.filter { $0.scope != .cache }.flatMap(\.agents))
        return Agent.allCases.filter(found.contains)
    }

    var body: some View {
        let agents = self.agents
        let readers = agents.map(\.name).joined(separator: ", ")
        VStack(alignment: .leading, spacing: AtlasSpace.xs) {
            HStack(spacing: 6) {
                Text(skill.displayName)
                    .font(AtlasFont.rowTitle)
                    .lineLimit(1)
                    .help(skill.displayName)
                if skill.hasDifferentInstructions {
                    Image(systemName: "square.on.square")
                        .font(AtlasFont.metadata)
                        .foregroundStyle(AtlasColor.muted)
                        .accessibilityLabel("Multiple instruction versions")
                        .help("Copies of this skill have different instructions")
                }
                Spacer(minLength: 4)
                AgentStrip(agents: agents)
                    .foregroundStyle(AtlasColor.muted)
                    .help("\(skill.locations.count) \(skill.locations.count == 1 ? "copy" : "copies") · \(readers)")
            }
            if let author = skill.author {
                Text(author.byline)
                    .font(AtlasFont.caption)
                    .foregroundStyle(AtlasColor.muted)
                    .lineLimit(1)
                    .help(author.help)
            }
            Text(skill.manifest.description.isEmpty ? "No description" : skill.manifest.description)
                .font(AtlasFont.caption)
                .foregroundStyle(AtlasColor.muted)
                .lineLimit(2)
        }
        .foregroundStyle(AtlasColor.ink)
        .padding(.vertical, 10)
        .accessibilityElement(children: .combine)
        .accessibilityValue("\(skill.locations.count) \(skill.locations.count == 1 ? "copy" : "copies"), \(readers)")
    }
}

/// Compact row of agent logos. Shows which agents can load a skill without reading labels.
private struct HighlightedSkillRow: View {
    let skill: Skill
    let highlighted: Bool

    var body: some View {
        SkillRow(skill: skill)
            // Reaches past the row insets to fill the whole row, like the list's own highlight.
            .background {
                if highlighted { Rectangle().fill(AtlasColor.selected).padding(.horizontal, -16) }
            }
    }
}

struct AgentStrip: View {
    let agents: [Agent]
    /// Logos before the rest collapse into "+N". The full list is in the row's help and accessibility value.
    var limit = 4

    var body: some View {
        HStack(spacing: AtlasSpace.xs) {
            if agents.isEmpty {
                Image(systemName: "shippingbox").font(AtlasFont.caption).foregroundStyle(AtlasColor.muted)
            }
            ForEach(agents.prefix(limit)) { AgentLogo(agent: $0) }
            if agents.count > limit {
                Text("+\(agents.count - limit)")
                    .font(AtlasFont.metadata)
                    .monospacedDigit()
                    .help(agents.dropFirst(limit).map(\.name).formatted(.list(type: .and)))
            }
        }
        .fixedSize()
        .accessibilityHidden(true)
    }
}

struct PackageIcon: View {
    let size: CGFloat

    var body: some View {
        // Glyph and corner scale with the tile, so a small tile isn't crowded by a fixed 22 pt glyph.
        let shape = RoundedRectangle(cornerRadius: (size * 0.23).rounded())
        Image(systemName: "shippingbox")
            .font(.system(size: (size * 0.46).rounded(), weight: .regular))
            .foregroundStyle(AtlasColor.ink)
            .frame(width: size, height: size)
            .background(AtlasColor.inset, in: shape)
            .overlay(shape.strokeBorder(AtlasColor.border))
            .accessibilityHidden(true)
    }
}

#if DEBUG
extension LibraryView {
    /// Portability sheets at both window widths, light and dark. Plans are computed, never run.
    /// Set `ATLAS_SNAPSHOT_PROJECT` to a fixture project folder for the lockfile and copy sheets.
    fileprivate func runPortabilitySnapshots() async {
        let fixture = SnapshotFixture.project
        filter = .all
        let sample = model.skills.filter { !$0.isCacheOnly }
        model.selectedSkillID = sample.first?.id
        let collection = SkillCollection(name: "Web Project Starter",
                                         items: sample.prefix(5).compactMap { $0.activeLocations.first.map(SkillCollection.Item.init) })
        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            NSApp.appearance = NSAppearance(named: appearance)
            let mode = appearance == .aqua ? "light" : "dark"
            for width in [920.0, 1180] {
                SnapshotCapture.prepareWindow(width: width, height: 770)
                func show(_ name: String, wait: Double = 1.2, open: () -> Void, close: () -> Void) async {
                    open()
                    await SnapshotCapture.settle(wait)
                    SnapshotCapture.capture("portability-\(mode)-\(Int(width))-\(name)")
                    close()
                    await SnapshotCapture.settle(0.6)
                }
                await show("matrix", wait: 4, open: { model.showingMatrix = true }, close: { model.showingMatrix = false })
                await show("collections", open: { model.showingCollections = true }, close: { model.showingCollections = false })
                await show("plan", wait: 2, open: { model.planRequest = .collection(collection) }, close: { model.planRequest = nil })
                if let skill = sample.first {
                    await show("export", open: { model.portabilitySheet = .exportSkill(skill) }, close: { model.portabilitySheet = nil })
                    await show("collect", open: { model.portabilitySheet = .addToCollection(skill) }, close: { model.portabilitySheet = nil })
                    await show("copy", open: { model.portabilitySheet = .copyToProject(skill) }, close: { model.portabilitySheet = nil })
                }
                if let fixture {
                    let lockfile = await model.library.generateLockfile(project: fixture.url)
                    let existing = try? await model.library.readLockfile(project: fixture.url)
                    await show("lockfile", open: { model.portabilitySheet = .writeLockfile(fixture, lockfile, existing: existing ?? nil) },
                               close: { model.portabilitySheet = nil })
                    if let report = try? await model.library.verifyLockfile(project: fixture.url) {
                        await show("verify", open: { model.portabilitySheet = .lockfileReport(fixture, report, hasLockfile: existing != nil) },
                                   close: { model.portabilitySheet = nil })
                    }
                }
            }
        }
    }
}

extension LibraryView {
    /// Walks every screen and writes PNGs when `ATLAS_SNAPSHOTS` is set. Quits when done.
    /// Health, the Security tab and the install review, at the narrowest and a wide window, light and dark.
    private func runHealthSnapshots() async {
        // The Library actor runs reviews one at a time anyway.
        var reviews: [(Skill, SecurityReview?)] = []
        for skill in model.skills where !skill.isCacheOnly {
            reviews.append((skill, try? await model.library.securityReview(folder: skill.locations[0].folder)))
        }
        let flagged = reviews.max { ($0.1?.highestSeverity?.rawValue ?? -1) < ($1.1?.highestSeverity?.rawValue ?? -1) }?.0
        let clean = reviews.first { $0.1?.findings.isEmpty == true }?.0
        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            NSApp.appearance = NSAppearance(named: appearance)
            let mode = appearance == .aqua ? "light" : "dark"
            for width in [920.0, 1180] {
                SnapshotCapture.prepareWindow(width: width, height: 760)
                filter = .health
                await SnapshotCapture.settle(width == 920 && mode == "light" ? 8 : 1.5)
                SnapshotCapture.capture("health-\(mode)-\(Int(width))")
                filter = .all
                for (name, skill) in [("flagged", flagged), ("clean", clean)] {
                    guard let skill else { continue }
                    model.selectedSkillID = skill.id
                    model.inspectorTab = .security
                    await SnapshotCapture.settle(1.5)
                    SnapshotCapture.capture("security-\(name)-\(mode)-\(Int(width))")
                }
                model.inspectorTab = .overview
            }
            // ATLAS_SNAPSHOT_REVIEW points at a fixture package, to show critical findings in the sheet.
            let reviewFolder = ProcessInfo.processInfo.environment["ATLAS_SNAPSHOT_REVIEW"]
                .map { URL(fileURLWithPath: $0, isDirectory: true) } ?? flagged?.locations[0].folder
            if let reviewFolder {
                model.reviewImport(folder: reviewFolder)
                await SnapshotCapture.settle(2)
                SnapshotCapture.capture("install-review-\(mode)")
                model.importing = nil
                await SnapshotCapture.settle(0.6)
            }
        }
        SnapshotCapture.prepareWindow()
    }

    fileprivate func runSnapshots() async {
        guard SnapshotCapture.folder != nil else { return }
        let only = ProcessInfo.processInfo.environment["ATLAS_SNAPSHOT_ONLY"]
        if only == "promo" {
            // No programmatic resize: on a fresh window it can leave the sidebar undrawn.
            SnapshotCapture.prepareWindow(resize: false)
            while !model.hasLoaded { await SnapshotCapture.settle(0.2) }
            await runPromoSnapshots()
            NSApp.terminate(nil)
            return
        }
        SnapshotCapture.prepareWindow()
        while !model.hasLoaded { await SnapshotCapture.settle(0.2) }
        if only == "health" {
            await runHealthSnapshots()
            NSApp.terminate(nil)
            return
        }
        if only == "command", let command = ProcessInfo.processInfo.environment["ATLAS_SNAPSHOT_COMMAND"] {
            // Pastes a Skills CLI command into Discover. Lists the source over the network once.
            filter = .discover
            SourceBrowser.shared.address = command
            await SourceBrowser.shared.listAddress()
            await SnapshotCapture.settle(1.5)
            SnapshotCapture.capture("command-discover")
            NSApp.terminate(nil)
            return
        }
        if only == "cache-review" {
            model.reviewingPluginCache = true
            await SnapshotCapture.settle(1.5)
            SnapshotCapture.capture("cache-review")
            model.reviewingPluginCache = false
            await SnapshotCapture.settle()
            NSApp.terminate(nil)
            return
        }
        if only == "bulk" {
            // Shows the selection panel and the review sheet. Never presses Move to Trash.
            filter = .agent(.codex)
            await SnapshotCapture.settle(1)
            selectAllSkills()
            await SnapshotCapture.settle(0.8)
            SnapshotCapture.capture("bulk-selection")
            reviewBulkRemoval(visibleSortedSkills)
            await SnapshotCapture.settle(1.2)
            SnapshotCapture.capture("bulk-sheet")
            model.bulkRemoval = nil
            await SnapshotCapture.settle(0.6)
            NSApp.terminate(nil)
            return
        }
        if only == "sidebar" {
            // A short window with every sidebar group open, so the sidebar has to scroll.
            showLibraryTools = true
            filter = .agent(.claude)
            for height in [560.0, 760] {
                SnapshotCapture.prepareWindow(width: 920, height: height)
                await SnapshotCapture.settle(1)
                SnapshotCapture.capture("sidebar-\(Int(height))")
                SnapshotCapture.scrollLeadingScrollView(toBottom: true)
                await SnapshotCapture.settle(1)
                SnapshotCapture.capture("sidebar-\(Int(height))-scrolled")
                SnapshotCapture.scrollLeadingScrollView(toBottom: false)
                // The row under the pointer must be the one that gets selected.
                await SnapshotCapture.settle(0.5)
                SnapshotCapture.click(x: 100, yFromTop: 165)
                await SnapshotCapture.settle(1)
                SnapshotCapture.capture("sidebar-\(Int(height))-clicked-discover")
                filter = .agent(.claude)
            }
            SnapshotCapture.prepareWindow(width: 920, height: 600)
            filter = .discover
            await SnapshotCapture.settle(1)
            SnapshotCapture.capture("sidebar-discover-920")
            NSApp.terminate(nil)
            return
        }
        if only == "narrow" {
            filter = .all
            model.selectedSkillID = model.skills.first?.id
            for width in [920.0, 1000] {
                SnapshotCapture.prepareWindow(width: width, height: 600)
                for tab in [InspectorTab.overview, .files] {
                    model.inspectorTab = tab
                    await SnapshotCapture.settle(0.8)
                    SnapshotCapture.capture("narrow-\(Int(width))-\(tab.rawValue)")
                }
            }
            // Full-width pages at the narrowest window, with activity scanned so its tables show.
            await model.scanActivity()
            UserDefaults.standard.set(true, forKey: "showHomeActivity")
            SnapshotCapture.prepareWindow(width: 920, height: 700)
            for page in [LibraryFilter.home, .discover, .activity, .updates, .health] {
                filter = page
                await SnapshotCapture.settle(page == .health ? 4 : 1)
                SnapshotCapture.capture("narrow-920-\(page.title.lowercased())")
            }
            NSApp.terminate(nil)
            return
        }
        if only == "portability" {
            await runPortabilitySnapshots()
            NSApp.terminate(nil)
            return
        }
        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            NSApp.appearance = NSAppearance(named: appearance)
            let mode = appearance == .aqua ? "light" : "dark"
            func shot(_ name: String, wait: Double = 0.7) async {
                await SnapshotCapture.settle(wait)
                SnapshotCapture.capture("\(mode)-\(name)")
            }
            filter = .home
            await shot("01-home")
            if mode == "dark", only == "light" { continue }
            filter = .discover
            await shot("02-discover")
            if mode == "light" {
                filter = .activity
                await model.scanActivity()
                await shot("05-activity", wait: 1.5)
                // Home reads the same activity as the Activity screen.
                let showedActivity = UserDefaults.standard.bool(forKey: "showHomeActivity")
                UserDefaults.standard.set(true, forKey: "showHomeActivity")
                filter = .home
                await shot("05-home-activity", wait: 1.2)
                UserDefaults.standard.set(showedActivity, forKey: "showHomeActivity")
                filter = .health
                await shot("06-health", wait: 6)
                filter = .updates
                await shot("07-updates", wait: 1.5)
                // Opt-in: one GitHub tree request for the first repository, then one review download.
                if ProcessInfo.processInfo.environment["ATLAS_SNAPSHOT_NETWORK"] == "1" {
                    let updates = UpdatesStore.shared
                    await updates.checkFirstRepositoryForSnapshot()
                    await shot("07-updates-checked", wait: 1)
                    if let status = updates.candidates.compactMap({ updates.statuses[$0.id] }).first(where: { $0.state == .updateAvailable || $0.state == .upToDate }),
                       let plan = try? await updates.plan(status) {
                        updates.reviewing = plan
                        await shot("07-updates-review", wait: 1.5)
                        updates.reviewing = nil
                        await SnapshotCapture.settle(0.6)
                    }
                }
                filter = .all
                model.showingMatrix = true
                await shot("08-matrix", wait: 3)
                model.showingMatrix = false
                await SnapshotCapture.settle(0.6)
                model.showingCollections = true
                await shot("09-collections", wait: 1.5)
                model.showingCollections = false
                await SnapshotCapture.settle(0.6)
            }
            if mode == "light" {
                directorySearch.query = "design"
                directorySearch.submit()
                await shot("03-discover-results", wait: 5)
                directorySearch.query = ""
            }
            filter = .all
            let sample = model.skills.filter { !$0.isCacheOnly }
                .max { $0.locations.count < $1.locations.count }
            model.selectedSkillID = sample?.id
            for (index, tab) in InspectorTab.allCases.enumerated() {
                model.inspectorTab = tab
                await shot("1\(index)-all-\(tab.rawValue.lowercased())")
            }
            model.inspectorTab = .overview
            filter = .variants
            await shot("20-variants")
            let savedProject = model.project
            if let fixture = ProcessInfo.processInfo.environment["ATLAS_SNAPSHOT_PROJECT"] {
                model.updateProject(URL(fileURLWithPath: fixture, isDirectory: true))
                await SnapshotCapture.settle(2)
            }
            if let variant = model.skills.first(where: \.hasDifferentInstructions) {
                filter = .all
                model.selectedSkillID = variant.id
                await shot("14-variant-overview")
                let previous = UserDefaults.standard.string(forKey: InstructionView.modeKey)
                UserDefaults.standard.set(InstructionView.Mode.compare.rawValue, forKey: InstructionView.modeKey)
                model.inspectorTab = .instructions
                await shot("15-variant-compare", wait: 1.2)
                UserDefaults.standard.set(InstructionView.Mode.formatted.rawValue, forKey: InstructionView.modeKey)
                await shot("16-variant-formatted")
                UserDefaults.standard.set(previous, forKey: InstructionView.modeKey)
                model.inspectorTab = .overview
            }
            if model.project != savedProject {
                model.updateProject(savedProject)
                await SnapshotCapture.settle(2)
            }
            filter = .agent(.claude)
            await shot("21-agent-claude")
            search = "zzzz-no-match"
            await shot("22-search-empty")
            search = ""
            await shot("24-agent-claude-cleared")
            if mode == "light" {
                filter = .cache
                await shot("23-cache", wait: 3)
                filter = .all
                if let sample {
                    model.reviewImport(folder: sample.locations[0].folder)
                    await shot("30-install-sheet", wait: 1.2)
                    let savedAgents = UserDefaults.standard.string(forKey: "installAgents")
                    UserDefaults.standard.set(Agent.allCases.map(\.rawValue).joined(separator: ","), forKey: "installAgents")
                    await shot("32-install-all-agents", wait: 1.2)
                    UserDefaults.standard.set(savedAgents, forKey: "installAgents")
                    model.importing = nil
                    await SnapshotCapture.settle(0.6)
                    model.reviewRemoval(of: sample)
                    await shot("31-remove-sheet", wait: 1)
                    model.removing = nil
                    await SnapshotCapture.settle(0.6)
                }
                SnapshotCapture.prepareWindow(width: 900, height: 600)
                filter = .home
                await shot("40-narrow-home")
                filter = .all
                await shot("41-narrow-all")
                SnapshotCapture.prepareWindow(width: 920, height: 640)
                filter = .updates
                await shot("42-narrow-updates")
                filter = .discover
                if let sample {
                    await SourceBrowser.shared.list(LocalFolderSource(folder: sample.locations[0].folder.deletingLastPathComponent()))
                }
                await shot("43-narrow-discover-source", wait: 1.2)
                filter = .all
                model.selectedSkillID = sample?.id
                model.inspectorTab = .versions
                await shot("44-narrow-versions")
                model.inspectorTab = .overview
                SnapshotCapture.prepareWindow()
            }
        }
        NSApp.terminate(nil)
    }

    /// Curated screens for the landing page video, in both appearances. Run against a demo home.
    private func runPromoSnapshots() async {
        await model.scanActivity()
        let all: [Skill] = model.skills
        func named(_ wanted: String) -> Skill? {
            for skill in all where skill.manifest.name == wanted { return skill }
            return nil
        }
        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            NSApp.appearance = NSAppearance(named: appearance)
            let mode = appearance == .aqua ? "light" : "dark"
            func shot(_ name: String, wait: Double = 1) async {
                await SnapshotCapture.settle(wait)
                SnapshotCapture.capture("\(mode)-\(name)")
            }
            filter = .home
            await shot("p01-home", wait: 1.5)
            filter = .all
            model.selectedSkillID = named("code-review")?.id
            model.inspectorTab = .overview
            await shot("p02-overview")
            let previous = UserDefaults.standard.string(forKey: InstructionView.modeKey)
            UserDefaults.standard.set(InstructionView.Mode.compare.rawValue, forKey: InstructionView.modeKey)
            model.inspectorTab = .instructions
            await shot("p03-compare", wait: 1.2)
            UserDefaults.standard.set(previous, forKey: InstructionView.modeKey)
            model.selectedSkillID = named("deploy-check")?.id
            model.inspectorTab = .security
            await shot("p04-security", wait: 2)
            model.selectedSkillID = named("frontend-design")?.id
            model.inspectorTab = .activity
            await shot("p05-skill-activity", wait: 1.5)
            model.inspectorTab = .overview
            filter = .activity
            await shot("p06-activity", wait: 1.5)
            filter = .health
            await shot("p07-health", wait: 5)
            filter = .agent(.claude)
            model.selectedSkillID = named("figma-handoff")?.id
            await shot("p08-agent")
            filter = .all
            model.showingMatrix = true
            await shot("p09-matrix", wait: 3)
            model.showingMatrix = false
            await SnapshotCapture.settle(0.6)
            if let skill = named("deploy-check") {
                model.reviewImport(folder: skill.locations[0].folder)
                await shot("p10-install", wait: 2.5)
                model.importing = nil
                await SnapshotCapture.settle(0.6)
            }
            filter = .discover
            directorySearch.query = "design"
            directorySearch.submit()
            await shot("p11-discover", wait: 5)
            directorySearch.query = ""
        }
    }
}
#endif

private struct SidebarRow: View {
    let title: String
    let icon: String
    let agent: Agent?
    let count: Int?
    let selected: Bool
    var muted = false

    var body: some View {
        HStack(spacing: AtlasSpace.s) {
            Group {
                if let agent {
                    AgentLogo(agent: agent)
                } else {
                    Image(systemName: icon)
                        .foregroundStyle(selected ? AtlasColor.ink : AtlasColor.muted)
                }
            }
            .frame(width: 18, height: 16)
            // One weight for every state: swapping to semibold on selection made titles jump wider.
            // The pill and the icon turning ink carry the selection.
            Text(title)
                .font(AtlasFont.body)
                .lineLimit(1)
            Spacer(minLength: 3)
            if let count {
                Text(count, format: .number)
                    .font(AtlasFont.metadata)
                    .monospacedDigit()
                    .foregroundStyle(AtlasColor.muted)
                    .contentTransition(.numericText())
            }
        }
        .foregroundStyle(muted ? AtlasColor.muted : AtlasColor.ink)
    }
}

/// Selection is a neutral fill that reads against ink text in light and dark, active or not.
private struct SidebarButtonStyle: ButtonStyle {
    let selected: Bool
    let focused: Bool
    let namespace: Namespace.ID

    func makeBody(configuration: Configuration) -> some View {
        Row(configuration: configuration, selected: selected, focused: focused, namespace: namespace)
    }

    private struct Row: View {
        @State private var hovered = false
        let configuration: Configuration
        let selected: Bool
        let focused: Bool
        let namespace: Namespace.ID

        var body: some View {
            let shape = RoundedRectangle(cornerRadius: 7)
            configuration.label
                .padding(.horizontal, AtlasSpace.s)
                .frame(maxWidth: .infinity, minHeight: 30, alignment: .leading)
                .background {
                    // Hover and press sit under the selection pill, which is shared across rows.
                    shape.fill(hoverFill).animation(AtlasMotion.hover(hovered), value: hovered)
                    if selected {
                        shape.fill(AtlasColor.selected)
                            .matchedGeometryEffect(id: "sidebarSelection", in: namespace)
                    }
                }
                .overlay(shape.strokeBorder(focused ? AtlasColor.focus : .clear))
                .contentShape(shape)
                .onHover { hovered = $0 }
        }

        private var hoverFill: Color {
            if selected { return .clear }
            if configuration.isPressed { return AtlasColor.selected }
            return hovered ? AtlasColor.fill : .clear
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
