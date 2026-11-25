import AppKit
import AtlasCore
import SwiftUI

struct LibraryView: View {
    let model: LibraryModel
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) var reduceMotion
    @State var filter: LibraryFilter? = .home
    @State var search = ""
    /// All Skills narrowed to skills installed or first seen in the last two weeks.
    @State var recentOnly = false
    /// Something Home should do when it next shows: consumed and cleared by Home.
    @State var homeRequest: HomeRequest?
    @FocusState private var searchFocused: Bool
    @FocusState var sidebarFocused: Bool
    @State private var focusSearchOnOpen = false
    @State private var skillToReveal: String?
    @AppStorage("showLibraryTools") var showLibraryTools = false
    @AppStorage("showProjects") var showProjects = true
    @AppStorage("showAgents") var showAgents = true
    @State private var showIssues = false
    @State private var showICloud = false
    @State var directorySearch = DirectorySearch()
    @AppStorage("librarySort") private var sortOrder = LibrarySort.name.rawValue
    @State var renamingProject: ProjectStatus?
    @State private var projectName = ""
    @State private var detailWidth: CGFloat = 985
    @Namespace var sidebarSelection

    var currentFilter: LibraryFilter { filter ?? .home }

    private var visibleSkills: [Skill] {
        guard currentFilter.showsSkills else { return [] }
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        return model.skills.filter { skill in
            currentFilter.contains(skill, favourites: model.favourites)
                && (currentFilter != .all || !recentOnly || skill.isRecentlyAdded)
                && (query.isEmpty || skill.locations.contains { location in
                [location.manifest.name, location.manifest.description, location.id, location.origin ?? "",
                 location.author?.name ?? ""]
                    .contains { $0.localizedStandardContains(query) }
            })
        }
    }

    var body: some View {
        @Bindable var model = model
        let skills = visibleSortedSkills
        let selection = skills.first { $0.id == model.selectedSkillID }

        navigation(skills, selection: selection)
        .font(AtlasFont.body)
        .toolbar { libraryToolbar }
        .task { await model.refresh() }
        .task(id: model.hasLoaded) {
            // Daily skill update check, when the person turned it on. Looks once an hour; checks once a day.
            guard model.hasLoaded else { return }
            while !Task.isCancelled {
                await UpdatesStore.shared.checkIfDue(model)
                try? await Task.sleep(for: .seconds(60 * 60))
            }
        }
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
            // A section never hides the row that's selected, wherever the selection came from.
            if Self.toolFilters.contains(currentFilter) { showLibraryTools = true }
            if case .project = currentFilter { showProjects = true }
            if currentFilter.isAgent { showAgents = true }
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
        .onChange(of: model.revealSkillID, initial: true) { _, id in
            if let id {
                openLibrary(skillID: id)
                model.revealSkillID = nil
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
            sidebar.navigationSplitViewColumnWidth(min: 260, ideal: 290, max: 320)
        } detail: {
            // The sidebar and the toolbar are one surface, the window's chrome. Pages sit on it as a
            // rounded panel, so the eye reads one frame and one working area, like a chat app.
            detail(skills, selection: selection)
                .foregroundStyle(AtlasColor.ink)
                .tint(AtlasColor.ink)
                .background(AtlasColor.canvas)
                .clipShape(Self.panelShape)
                .overlay(Self.panelShape.strokeBorder(AtlasColor.ring).allowsHitTesting(false))
                .shadow(color: .black.opacity(0.04), radius: 2, y: 1)
                .padding(.trailing, Self.panelInset)
                .padding(.bottom, Self.panelInset)
                .background(AtlasColor.chrome)
                .toolbarBackground(AtlasColor.chrome, for: .windowToolbar)
                .toolbarBackground(.visible, for: .windowToolbar)
        }
        .navigationSplitViewStyle(.balanced)
    }

    @ViewBuilder
    private func detail(_ skills: [Skill], selection: Skill?) -> some View {
            switch currentFilter {
            case .home:
                HomeDashboard(model: model, search: directorySearch, request: $homeRequest,
                              browseLibrary: { openLibrary() },
                              openSkill: { openLibrary(skillID: $0) },
                              searchLibrary: { query in
                                  openLibrary()
                                  search = query
                              },
                              openICloud: { showICloud = true })
            case .activity:
                ActivityView(model: model, openSkill: { openLibrary(skillID: $0) })
            case .updates:
                UpdatesView(model: model, openSkill: { openLibrary(skillID: $0) })
            case .health:
                HealthView(model: model, openSkill: { openLibrary(skillID: $0) })
            default:
                if skills.isEmpty && !model.loading {
                    // Nothing to choose, so no inspector beside it: the empty state takes the page.
                    libraryList(skills)
                } else {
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
    }

    private static let panelShape = RoundedRectangle(cornerRadius: 12, style: .continuous)
    private static let panelInset: CGFloat = 8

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
                filter = .home
                homeRequest = .showResults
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
        recentOnly = false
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
                // Both states share one fixed frame, so swapping the icon for the spinner never
                // shifts the toolbar's other buttons.
                ZStack {
                    Image(systemName: "arrow.clockwise").opacity(model.showsLoading ? 0 : 1)
                    if model.showsLoading { ProgressView().controlSize(.small) }
                }
                .frame(width: 20, height: 20)
                .accessibilityLabel(model.showsLoading ? "Refreshing library" : "Refresh Library")
            }
            .help("Look for changes in your skill folders")
            // Follows the visible state: dimming for every brief background scan flickered too.
            // A press during a scan just queues another one.
            .disabled(model.showsLoading)

            Button { showICloud.toggle() } label: {
                Label("iCloud Sync", systemImage: iCloudIcon)
            }
            .help("Share skills across your Macs")
            .popover(isPresented: $showICloud) { ICloudSyncPopover(model: model) }
        }

        ToolbarItem(placement: .primaryAction) {
            Menu {
                Button("From a Folder…") { model.chooseImport() }
                Button("From a ZIP File…") {
                    filter = .home
                    homeRequest = .showSources
                    Task { await SourceBrowser.shared.choose(zip: true) }
                }
                Button("From a Link or Skills CLI Command…") {
                    filter = .home
                    homeRequest = .showSources
                    SourceBrowser.shared.focusPending = true
                }
                Divider()
                Button("Find on Skills.sh") {
                    filter = .home
                    homeRequest = .searchSkillsSh
                }
            } label: {
                Label("Install Skill", systemImage: "plus")
                    .labelStyle(.titleAndIcon)
            }
            .menuStyle(.button)
            .menuIndicator(.hidden)
            .buttonStyle(AtlasButtonStyle(prominent: true))
            .fixedSize()
            .help("Install a skill from a folder, ZIP file, link or Skills CLI command")
        }
    }

    private var iCloudIcon: String {
        if model.iCloudError != nil || model.iCloudReport?.issues.isEmpty == false {
            return "exclamationmark.icloud"
        }
        return model.iCloudEnabled ? "checkmark.icloud" : "icloud"
    }


    private var currentAgent: Agent? {
        if case .agent(let agent) = currentFilter { agent } else { nil }
    }

    var visibleSortedSkills: [Skill] {
        LibrarySort(rawValue: sortOrder)?.sorted(visibleSkills) ?? visibleSkills
    }

    /// The agent set shared by the most skills in the list.
    static func usualAgents(in skills: [Skill]) -> [Agent] {
        var counts: [[Agent]: Int] = [:]
        for skill in skills {
            let found = Set(skill.locations.filter { $0.scope != .cache }.flatMap(\.agents))
            counts[Agent.allCases.filter(found.contains), default: 0] += 1
        }
        return counts.max { $0.value < $1.value }?.key ?? []
    }

    private func isHighlighted(_ id: String) -> Bool {
        model.multiSelection.count > 1 ? model.multiSelection.contains(id) : model.selectedSkillID == id
    }

    func selectAllSkills() {
        guard currentFilter.showsSkills else { return }
        let ids = visibleSortedSkills.map(\.id)
        if ids.count > 1 { model.multiSelection = Set(ids) } else { model.selectedSkillID = ids.first }
    }

    /// Delete key and the bulk panel's button. One selected skill keeps the per-copy sheet.
    func reviewBulkRemoval(_ skills: [Skill]) {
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


    private var listTitle: some View {
        Text(title(for: currentFilter)).atlasHeading()
            .lineLimit(1)
            .fixedSize()
            .accessibilityAddTraits(.isHeader)
    }

    @ViewBuilder
    private var recentSwitch: some View {
        if currentFilter == .all {
            AtlasSegmentedControl(title: "Show", options: [false, true], selection: $recentOnly,
                                  label: { $0 ? "Recent" : "All" },
                                  help: { $0 ? "Skills installed or first seen in the last two weeks" : "Every skill on this Mac" })
        }
    }

    private func libraryList(_ skills: [Skill]) -> some View {
        @Bindable var model = model

        return VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 12) {
                // Title and the All / Recently Added switch share a line when the list is wide enough.
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: AtlasSpace.s) {
                        listTitle
                        Spacer(minLength: AtlasSpace.s)
                        recentSwitch
                    }
                    VStack(alignment: .leading, spacing: 12) {
                        listTitle
                        recentSwitch
                    }
                }
                if currentFilter == .cache {
                    PluginCacheSummary(model: model)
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
            .padding(AtlasSpace.l)

            AtlasDivider()
            if currentFilter == .cache && !model.hasLoadedPluginCache {
                AtlasProgress("Scanning plugin cache…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if !model.hasLoaded && model.loading {
                AtlasProgress("Scanning this Mac…")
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
                                Button("Install from a Folder…") { model.chooseImport() }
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
                    let usualAgents = Self.usualAgents(in: skills)
                    List(skills, selection: selection) { skill in
                        // The highlight is a row input: the table doesn't redraw row backgrounds when
                        // selection is set from code (⌘A from the sidebar), only when the row changes.
                        HighlightedSkillRow(skill: skill, highlighted: model.multiSelection.count > 1 && model.multiSelection.contains(skill.id),
                                            usualAgents: usualAgents)
                            .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16))
                            // A rounded pill inset from the edges, like the sidebar, instead of a full-width slab.
                            .listRowBackground(
                                ZStack {
                                    AtlasColor.canvas
                                    if isHighlighted(skill.id) {
                                        SkillRowSelection.shape.fill(AtlasColor.selected)
                                            .padding(.horizontal, 8)
                                            .padding(.vertical, 2)
                                    }
                                }
                            )
                            // Spacing and the avatar column separate rows; lines between them only added noise.
                            .listRowSeparator(.hidden)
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
                if model.showsLoading {
                    AtlasProgress("Scanning")
                } else if let summary = model.removalSummary {
                    Label(summary, systemImage: "checkmark.circle")
                } else {
                    Text("\(skills.count) \(skills.count == 1 ? "skill" : "skills")")
                }

                Spacer()
                if !model.issues.isEmpty {
                    Button { showIssues.toggle() } label: {
                        Label("Scan Issues", systemImage: "exclamationmark.triangle")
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
                        .padding(AtlasSpace.l)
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
        case .all where recentOnly: "Skills installed or first seen in the last two weeks appear here."
        case .variants: "All copies of each skill match, including their supporting files."
        case .cache: "Codex hasn’t cached any plugin skills on this Mac."
        case .agent(let agent): "Install a skill for \(agent.name) or add a project in the sidebar."
        case .project: "This project has no skill folders yet. Install a skill and choose this project."
        default: "Install a skill from a folder, or find one on Home."
        }
    }

    private var emptyLibraryTitle: String {
        switch currentFilter {
        case .all where recentOnly: "Nothing New"
        case .home, .activity, .updates, .health, .all: "No Skills Yet"
        case .favourites: "No Favourites"
        case .variants: "No Different Versions"
        case .cache: "No Cached Skills"
        case .agent(let agent): "No Skills for \(agent.name)"
        case .project: "No Project Skills"
        }
    }
}
