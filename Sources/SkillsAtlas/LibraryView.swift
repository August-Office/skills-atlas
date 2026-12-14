import AppKit
import AtlasCore
import KeyboardShortcuts
import SwiftUI

struct LibraryView: View {
    let model: LibraryModel
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.atlasReduceMotion) var reduceMotion
    @State var filter: LibraryFilter? = .home
    /// All Skills narrowed to skills installed or first seen in the last two weeks.
    @State var recentOnly = false
    /// The list narrowed to one installer, on the page where that was chosen.
    @State var installedBy = InstallerSelection()
    /// Something Home should do when it next shows: consumed and cleared by Home.
    @State var homeRequest: HomeRequest?
    @FocusState var sidebarFocused: Bool
    /// The skill list has the keyboard, so Backspace reaches it.
    @FocusState private var listFocused: Bool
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
    /// Whether the sidebar is showing, so the divider cover only draws while there is a divider.
    @State private var columnVisibility = NavigationSplitViewVisibility.automatic
    /// The sidebar column's measured width: the split view's divider sits at its trailing edge.
    @State private var sidebarWidth: CGFloat = 290
    @Namespace var sidebarSelection
    @State var cache = SkillListCache()

    #if DEBUG
    @Environment(\.openSettings) var openSnapshotSettings
    #endif

    var currentFilter: LibraryFilter { filter ?? .home }

    /// The list for the current filter, query and sort. Cached, so a render that changes none of
    /// them doesn't filter and sort the catalog again.
    var visible: VisibleSkills {
        cache.visible(model: model, filter: currentFilter, search: "", recentOnly: recentOnly,
                      installedBy: installedBy[currentFilter], sort: LibrarySort(rawValue: sortOrder) ?? .name)
    }

    var body: some View {
        @Bindable var model = model
        let visible = self.visible

        navigation(visible)
        .modifier(QuickFindBackdrop(presented: QuickFind.shared.state.isPresented))
        .font(AtlasFont.body)
        .toolbar { libraryToolbar }
        .welcomeTour(model) {
            filter = .home
            homeRequest = .searchSkillsSh
        }
        .task { await model.refresh() }
        .onReceive(NotificationCenter.default.publisher(for: RiskySkillNotifications.openSkillNotification)) { note in
            guard let skillID = note.userInfo?["skillID"] as? String else { return }
            let locationID = note.userInfo?["locationID"] as? String
            openLibrary(skillID: skillID, tab: .security, locationID: locationID)
        }
        .task(id: model.hasLoaded) {
            // Daily skill update check, when the person turned it on. Looks once an hour; checks once a day.
            guard model.hasLoaded else { return }
            while !Task.isCancelled {
                await UpdatesStore.shared.checkIfDue(model)
                try? await Task.sleep(for: .seconds(60 * 60))
            }
        }
        .task(id: model.iCloudEnabled) {
            // Watches the iCloud folder and keeps a fallback timer while sync is on; see LibraryModel.
            guard model.iCloudEnabled else { return }
            await model.keepICloudInStep()
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { Task { await model.syncICloud() } }
        }
        .task(id: currentFilter) {
            model.multiSelection = []
            installedBy.leave(for: currentFilter)
            // A section never hides the row that's selected, wherever the selection came from.
            if Self.toolFilters.contains(currentFilter) { showLibraryTools = true }
            if case .project = currentFilter { showProjects = true }
            if currentFilter.isAgent { showAgents = true }
            if currentFilter == .variants { model.inspectorTab = .overview }
            if currentFilter == .cache { await model.loadPluginCache() }
        }
        .onChange(of: visible.ids, initial: true) { previousIDs, ids in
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
        .onChange(of: model.revealFilter, initial: true) { _, value in
            if let value {
                filter = value
                model.revealFilter = nil
            }
        }
        .sheet(isPresented: $model.reviewingPluginCache) { PluginCacheReviewSheet(model: model) }
        .sheet(item: $model.importing) { ImportSheet(request: $0, model: model) }
        .sheet(item: $model.removing) { RemoveSkillSheet(request: $0, model: model) }
        .sheet(item: $model.bulkRemoval) { BulkRemoveSheet(request: $0, model: model) }
        .sheet(item: $model.editing) { SkillEditorView(request: $0, model: model) }
        .sheet(isPresented: $model.creatingSkill, onDismiss: model.runAfterSheet) { NewSkillSheet(model: model) }
        .sheet(item: $model.planRequest) { PlanReviewSheet(request: $0, model: model) }
        .sheet(isPresented: $model.showingCollections, onDismiss: model.runAfterSheet) { CollectionsView(model: model) }
        .sheet(isPresented: $model.showingMatrix) { AvailabilityMatrixView(model: model) }
        .sheet(isPresented: $model.tidyingUp) { TidyUpSheet(model: model) }
        .sheet(isPresented: $model.resolvingICloudConflicts) { ICloudConflictSheet(model: model) }
        .sheet(isPresented: $model.choosingICloudSkills) { ICloudSkillsSheet(model: model) }
        .sheet(item: $model.whatsNew) { WhatsNewSheet(content: $0) }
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
        .task { await runPerf() }
        #endif
    }

    private func navigation(_ visible: VisibleSkills) -> some View {
        NavigationSplitView(columnVisibility: $columnVisibility) {
            sidebar
                // Measured inside the column-width modifier: outside it, the split view loses the
                // width and falls back to a narrow default.
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { sidebarWidth = $0 }
                .navigationSplitViewColumnWidth(min: 260, ideal: 290, max: 320)
        } detail: {
            // The sidebar and the toolbar are one surface, the window's chrome. Pages sit on it as a
            // rounded panel, so the eye reads one frame and one working area, like a chat app.
            detail(visible)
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
                // The toolbar's title names the screen the person is on, such as All Skills or Health.
                .navigationTitle(title(for: currentFilter))
        }
        .navigationSplitViewStyle(.balanced)
        // The split view's hairline sits in the gap between the columns, at the sidebar's trailing
        // edge. Paint over it in the chrome colour, so the sidebar reads as one
        // surface. It follows the sidebar's measured width, so it tracks a dragged divider.
        .overlay(alignment: .topLeading) {
            // Hidden with the sidebar: the strip would otherwise sit over the page's leading edge.
            if columnVisibility != .detailOnly {
                Rectangle().fill(AtlasColor.chrome).frame(width: 3).offset(x: sidebarWidth - 1.5)
                    .accessibilityHidden(true).allowsHitTesting(false)
            }
        }
    }

    @ViewBuilder
    private func detail(_ visible: VisibleSkills) -> some View {
        let skills = visible.skills
        switch currentFilter {
        case .home:
            HomeDashboard(model: model, search: directorySearch, request: $homeRequest,
                          openSkill: { openLibrary(skillID: $0) },
                          openTool: { filter = $0 })
        case .activity:
            ActivityView(model: model, openSkill: { openLibrary(skillID: $0) },
                         unusedSummary: model.unusedSkillsSummary)
        case .recentChanges:
            RecentChangesView(model: model)
        case .updates:
            UpdatesView(model: model, openSkill: { openLibrary(skillID: $0) })
        case .health:
            HealthView(model: model, openSkill: { openLibrary(skillID: $0, tab: $1, locationID: $2) },
                       openUpdates: { filter = .updates })
        default:
            if skills.isEmpty {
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
                    // Reads the selection itself, so choosing a skill redraws this pane and the rows
                    // involved, not the whole window.
                    LibraryInspectorPane(model: model, visible: visible, agent: currentAgent,
                                         remove: { reviewBulkRemoval(skills) },
                                         openDirectorySkill: { skill in
                                             directorySearch.show(skill)
                                             filter = .home
                                             homeRequest = .showResults
                                         })
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { detailWidth = $0 }
            }
        }
    }

    private static let panelShape = RoundedRectangle(cornerRadius: AtlasRadius.panel, style: .continuous)
    private static let panelInset: CGFloat = 8

    /// The list takes about 40% of the detail column, between 245 and 360 pt. Past 360 pt it
    /// stops helping and only takes room from the inspector.
    private static func listWidth(for detailWidth: CGFloat) -> CGFloat {
        min(360, max(245, (detailWidth * 0.4).rounded()))
    }

    private func openLibrary(skillID: String? = nil, tab: InspectorTab? = nil, locationID: String? = nil) {
        filter = .all
        recentOnly = false
        installedBy[.all] = .anyone
        if let skillID {
            model.selectedSkillID = skillID
            if let tab {
                model.inspectorTab = tab
                model.inspectorLocationID = locationID
            }
            skillToReveal = skillID
        }
    }

    /// The one search for the library: Quick Find, from the toolbar and ⌘F.
    private func openUniversalSearch() {
        QuickFind.shared.show()
    }

    @ToolbarContentBuilder
    private var libraryToolbar: some ToolbarContent {
        ToolbarItemGroup {
            Button(action: openUniversalSearch) {
                Label("Search", systemImage: "magnifyingglass")
            }
            .keyboardShortcut("f", modifiers: .command)
            .help("Search every skill on this Mac (\(KeyboardShortcuts.getShortcut(for: .quickFind)?.description ?? "⌘F"))")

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
        if model.iCloudNeedsAttention {
            return "exclamationmark.icloud"
        }
        return model.iCloudEnabled ? "checkmark.icloud" : "icloud"
    }

    private var currentAgent: Agent? {
        if case .agent(let agent) = currentFilter { agent } else { nil }
    }

    func selectAllSkills() {
        guard currentFilter.showsSkills else { return }
        let ids = visible.skills.map(\.id)
        if ids.count > 1 { model.multiSelection = Set(ids) } else { model.selectedSkillID = ids.first }
    }

    /// Delete key and the bulk panel's button. One selected skill keeps the per-copy sheet.
    func reviewBulkRemoval(_ skills: [Skill]) {
        guard currentFilter.showsSkills, currentFilter != .cache else { return }
        let ids = model.multiSelection
        let chosen = skills.filter { ids.isEmpty ? $0.id == model.selectedSkillID : ids.contains($0.id) }
        reviewRemoval(chosen)
    }

    private func reviewRemoval(_ chosen: [Skill]) {
        guard currentFilter != .cache, let first = chosen.first else { return }
        guard chosen.contains(where: { skill in
            skill.locations.contains { currentFilter.includesLocation($0) && $0.canRemove }
        }) else { NSSound.beep(); return }
        if chosen.count > 1 || currentFilter.isScoped {
            model.bulkRemoval = BulkRemovalRequest(skills: chosen, agent: currentAgent, projectOnly: currentFilter.isProject,
                                                    installed: Set(model.relevantAgents))
        } else {
            model.reviewRemoval(of: first)
        }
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
        let visible = self.visible
        let installer = installedBy[currentFilter]
        let options = visible.installerOptions
        let showScope = currentFilter == .all && (!skills.isEmpty || recentOnly || installer != .anyone)
        let showInstallerMenu = currentFilter == .all && (options.count > 1 || installer != .anyone)
        let ownFilter = currentAgent.map { InstallerFilter.by(.agent($0)) }
            .flatMap { own in options.contains { $0.filter == own } ? own : nil }
        // Narrowing to one skill leaves the header's controls where they were.
        let showSort = skills.count > 1 || (installer != .anyone && !skills.isEmpty)

        return VStack(alignment: .leading, spacing: 0) {
            if showScope || showSort || ownFilter != nil || currentFilter == .cache {
                VStack(alignment: .leading, spacing: AtlasSpace.m) {
                    if showScope || showSort || ownFilter != nil {
                        HStack(spacing: AtlasSpace.s) {
                            recentSwitch
                            if let ownFilter { ownSwitch(ownFilter).layoutPriority(1) }
                            Spacer(minLength: 0)
                            if showInstallerMenu { installerMenu(options) }
                            if showSort { sortMenu }
                        }
                    }
                    if currentFilter == .all && installer != .anyone {
                        InstallerFilterBar(filter: installer) { installedBy[.all] = .anyone }
                    }
                    if currentFilter == .cache { PluginCacheSummary(model: model) }
                }
                .padding(AtlasSpace.l)
                AtlasDivider()
            }
            if currentFilter == .cache && !model.hasLoadedPluginCache {
                AtlasProgress("Scanning plugin cache…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if currentFilter.isProject && !model.hasLoadedProject {
                AtlasProgress("Scanning project…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if !model.hasLoaded {
                AtlasProgress("Scanning this Mac…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if skills.isEmpty {
                ContentUnavailableView {
                    Label(emptyLibraryTitle, systemImage: currentFilter.icon)
                } description: {
                    Text(emptyLibraryDetail)
                } actions: {
                    emptyLibraryActions
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollViewReader { proxy in
                    // Never hand the table an ID it doesn't contain: AppKit would clear it mid-update.
                    let selection = Binding<Set<String>>(
                        get: {
                            let selected = model.multiSelection.intersection(visible.idSet)
                            if selected.count > 1 { return selected }
                            guard let id = model.selectedSkillID, visible.idSet.contains(id) else { return [] }
                            return [id]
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
                    let readers = model.relevantAgents
                    List(skills, selection: selection) { skill in
                        // The row reads the selection itself. A closure that read it would run again for
                        // every skill in the list each time the selection moved, not just the visible rows.
                        SkillListRow(skill: skill, filter: currentFilter, readers: readers, install: visible.installs[skill.id], model: model)
                            .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16))
                            // Spacing and the avatar column separate rows; lines between them only added noise.
                            .listRowSeparator(.hidden)
                            .contextMenu {
                                SkillRowMenu(skill: skill, model: model, filter: currentFilter,
                                            remove: { reviewRemoval([skill]) })
                            }
                    }
                    .listStyle(.plain)
                    .scrollContentBackground(.hidden)
                    // Backspace (Delete) with the list focused; ⌘⌫ works from anywhere in the window.
                    .onDeleteCommand { reviewBulkRemoval(skills) }
                    .focused($listFocused)
                    .background {
                        // Finder's Move to Trash shortcut. A plain Backspace shortcut here would take
                        // the key from text fields, so plain Backspace stays with the focused list.
                        Button("Move to Trash") { reviewBulkRemoval(skills) }
                            .keyboardShortcut(.delete, modifiers: .command)
                            .opacity(0)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
                    // The list takes the keyboard when the page opens, so Backspace deletes straight away.
                    .onAppear { listFocused = true }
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
                } else if model.multiSelection.count > 1 {
                    Text("\(model.multiSelection.count) of \(skills.count) selected")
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
        .onChange(of: options.map(\.filter), initial: true) { _, present in
            // A rescan can leave the page without anything from the chosen installer.
            let chosen = installedBy[currentFilter]
            if chosen != .anyone, !present.contains(chosen) { installedBy[currentFilter] = .anyone }
        }
    }

    /// "From Codex" on Codex's page: what Codex brought, out of everything it loads.
    private func ownSwitch(_ own: InstallerFilter) -> some View {
        // A long agent name doesn't fit beside the sort menu in the narrowest list. The title has it too.
        ViewThatFits(in: .horizontal) {
            ForEach(["From \(own.title)", "From Agent"], id: \.self) { label in
                AtlasSegmentedControl(title: "Show", options: [.anyone, own], selection: $installedBy[currentFilter],
                                      label: { $0 == own ? label : "All" },
                                      help: { $0 == own ? "What \(own.title) brought: built in, synced or from a plugin"
                                                        : "Everything \(own.title) loads, whoever installed it" })
            }
        }
    }

    private func installerMenu(_ options: [InstallerFilter.Option]) -> some View {
        let chosen = installedBy[.all]
        return ListHeaderMenu(title: "Installed By",
                              icon: "line.3.horizontal.decrease.circle" + (chosen == .anyone ? "" : ".fill"),
                              value: chosen.title, help: "Show skills by who installed them") {
            Picker("Installed By", selection: $installedBy[.all]) {
                Text(InstallerFilter.anyone.title).tag(InstallerFilter.anyone)
                ForEach(options, id: \.filter) { option in
                    Label {
                        Text("\(option.filter.title) (\(option.count))")
                    } icon: {
                        if case .by(let installer) = option.filter { InstallerMark.image(for: installer) }
                    }
                    .tag(option.filter)
                }
            }
            .pickerStyle(.inline)
        }
    }

    private var sortMenu: some View {
        ListHeaderMenu(title: "Sort Skills", icon: "arrow.up.arrow.down",
                       value: (LibrarySort(rawValue: sortOrder) ?? .name).title, help: "Sort skills") {
            Picker("Sort By", selection: $sortOrder) {
                ForEach(LibrarySort.allCases) { Text($0.title).tag($0.rawValue) }
            }
            .pickerStyle(.inline)
        }
    }

    @ViewBuilder
    private var emptyLibraryActions: some View {
        let hasSkills = cache.count(for: .all, model: model) > 0
        HStack {
            if hasSkills {
                Button("Show All Skills") { openLibrary() }
            }
            if (currentFilter == .all && !hasSkills) || currentFilter.isScoped {
                Button("Install From a Folder…") { model.chooseImport() }
            }
            if !hasSkills && !currentFilter.isScoped {
                Button("Find on Skills.sh") {
                    filter = .home
                    homeRequest = .searchSkillsSh
                }
            }
        }
        .buttonStyle(AtlasButtonStyle())
    }

    private var emptyLibraryDetail: String {
        switch currentFilter {
        case .all where installedBy[.all] != .anyone:
            if case .by(let installer) = installedBy[.all] {
                "Nothing new from \(installer.name) in the last two weeks."
            } else {
                "Every recent skill has an install record."
            }
        case .favourites: "Star a skill to keep it here."
        case .all where recentOnly: "New skills appear here for two weeks after installation."
        case .variants: "No differences or unchecked pairs were found in the scanned copies."
        case .cache: "Codex hasn’t cached any plugin skills on this Mac."
        case .agent(let agent): "Choose \(agent.name) when you install a skill."
        case .project: "Choose this project when you install a skill."
        default: "Find one on Skills.sh, or install a folder you already have."
        }
    }

    private var emptyLibraryTitle: String {
        switch currentFilter {
        case .all where installedBy[.all] != .anyone: "No Matching Skills"
        case .all where recentOnly: "No Recently Added Skills"
        case .home, .activity, .recentChanges, .updates, .health, .all: "No Skills Yet"
        case .favourites: "No Favourites Yet"
        case .variants: "No Copies to Review"
        case .cache: "No Cached Skills"
        case .agent(let agent): "No Skills for \(agent.name)"
        case .project: "No Project Skills"
        }
    }
}
