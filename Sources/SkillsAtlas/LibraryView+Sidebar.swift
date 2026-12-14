import AppKit
import AtlasCore
import SwiftUI

extension LibraryView {
    private static let mainFilters: [LibraryFilter] = [.home, .all, .favourites]
    static let toolFilters: [LibraryFilter] = [.updates, .activity, .recentChanges, .health, .variants, .cache]

    private var agentFilters: [LibraryFilter] {
        var agents = model.relevantAgents
        if case .agent(let selected) = currentFilter, !agents.contains(selected) { agents.append(selected) }
        return agents.map { .agent($0) }
    }

    var sidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Custom rows instead of List(selection:): the system sidebar highlight changes with window
            // activation (accent, graphite, black) and our ink text can't follow it in every state.
            // The top safe area is ignored and replaced by a fixed inset. Letting SwiftUI apply the
            // safe area put the rows on screen about 60 pt below where their click areas were.
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    sidebarBrand
                    sidebarRows
                }
                .padding(.top, Self.sidebarTopClearance)
            }
            .frame(maxHeight: .infinity, alignment: .top)
            .ignoresSafeArea(.container, edges: .top)
        }
        .background(AtlasColor.chrome)
    }

    /// Clears the traffic lights and the unified toolbar, which sit over the top of the sidebar.
    private static let sidebarTopClearance: CGFloat = 52

    /// The app's mark and name at the top of the sidebar. The window's title moved to the toolbar,
    /// where it names the screen instead.
    private var sidebarBrand: some View {
        HStack(spacing: AtlasSpace.s) {
            Image(nsImage: MenuBarOrb.image(alert: false, points: 18))
                .foregroundStyle(AtlasColor.ink)
                .accessibilityHidden(true)
            Text("Skills Atlas")
                .font(AtlasFont.section)
                .lineLimit(1)
                .accessibilityAddTraits(.isHeader)
        }
        // The rows' 10 pt inset plus their 8 pt icon inset, so the mark lines up with the row icons.
        .padding(.horizontal, 10 + AtlasSpace.s)
        .padding(.bottom, AtlasSpace.l)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var sidebarRows: some View {
        VStack(alignment: .leading, spacing: 2) {
            sidebarHeading("Library").padding(.top, 6)
            ForEach(Self.mainFilters, id: \.self) { filterRow($0) }

            sectionHeading("Library Tools", isExpanded: $showLibraryTools,
                           count: model.healthAttentionCount, countTint: AtlasColor.warning)
            if showLibraryTools {
                ForEach(Self.toolFilters, id: \.self) { filterRow($0) }
            }

            sectionHeading("Projects", isExpanded: $showProjects, count: model.projects.count)
            if showProjects {
                ForEach(model.projects) { status in projectRow(status) }
                if !model.projects.isEmpty {
                    Button { model.showingMatrix = true } label: {
                        SidebarRow(title: "Compare Projects…", icon: "square.grid.3x3", agent: nil, count: nil, selected: false, muted: true)
                    }
                    .buttonStyle(SidebarButtonStyle(selected: false, focused: false, namespace: sidebarSelection))
                }
                // Same row and icon column as the filters, so its plus lines up with the icons above.
                Button { model.chooseProject() } label: {
                    SidebarRow(title: "Add Project…", icon: "plus", agent: nil, count: nil, selected: false, muted: true)
                }
                .buttonStyle(SidebarButtonStyle(selected: false, focused: false, namespace: sidebarSelection))
            }

            sectionHeading("Agents", isExpanded: $showAgents, count: agentFilters.count)
            if showAgents {
                ForEach(agentFilters, id: \.self) { filterRow($0) }
                if !model.hiddenAgents.isEmpty {
                    SettingsLink {
                        Text("More Agents…").font(AtlasFont.caption).foregroundStyle(AtlasColor.muted)
                    }
                    .buttonStyle(.plain)
                    .padding(.horizontal, AtlasSpace.s)
                    .padding(.top, 2)
                    .help("\(model.hiddenAgents.count) more supported agents weren’t found on this Mac. See them in Settings.")
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        // No slide between rows: this is navigation, often by arrow keys, and it should feel instant.
        .focusable()
        .focused($sidebarFocused)
        .focusEffectDisabled()
        // Click an agent, press ⌘A, then Delete: the list doesn't need focus first.
        .onCommand(#selector(NSResponder.selectAll(_:))) { selectAllSkills() }
        .onDeleteCommand { reviewBulkRemoval(visible.skills) }
        .onMoveCommand { direction in
            let projects = model.projects.filter { $0.availability.isAvailable }.map { LibraryFilter.project($0.id) }
            let rows = Self.mainFilters + (showLibraryTools ? Self.toolFilters : [])
                + (showProjects ? projects : []) + (showAgents ? agentFilters : [])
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

    private func select(_ value: LibraryFilter) {
        if case .project(let id) = value {
            guard model.projects.first(where: { $0.id == id })?.availability.isAvailable == true else { return }
            model.activateProject(id)
        }
        filter = value
    }

    func title(for value: LibraryFilter) -> String {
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
                count: selected && model.hasLoadedProject ? cache.count(for: value, model: model) : nil,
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
                    Button("Use \(abbreviatedPath(url))") { Task { await model.recover(status, action) } }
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
            Button("Add Atlas Check Workflow…") { model.addCheckWorkflow(for: status.project) }.disabled(!available)
            Divider()
            Button("Remove From Atlas", role: .destructive) { Task { await model.removeProject(status.id) } }
        }
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    /// A collapsible section heading: the whole line toggles, and a chevron shows the state. When
    /// collapsed it shows how many rows it hides, so a closed section still says what's inside.
    private func sectionHeading(_ title: String, isExpanded: Binding<Bool>, count: Int? = nil,
                                countTint: Color? = nil) -> some View {
        Button {
            withAnimation(reduceMotion ? nil : AtlasMotion.disclosure) { isExpanded.wrappedValue.toggle() }
        } label: {
            HStack(spacing: 4) {
                Text(title)
                Spacer(minLength: 4)
                if !isExpanded.wrappedValue, let count, count > 0 {
                    Text(count, format: .number)
                        .font(AtlasFont.metadata)
                        .monospacedDigit()
                        .foregroundStyle(countTint ?? AtlasColor.muted)
                        .transition(.opacity)
                }
                Image(systemName: "chevron.right")
                    .font(AtlasIcon.disclosure)
                    .accessibilityHidden(true)
                    .rotationEffect(.degrees(isExpanded.wrappedValue ? 90 : 0))
            }
            .font(AtlasFont.caption)
            .foregroundStyle(AtlasColor.muted)
            .padding(.horizontal, AtlasSpace.s)
            .padding(.bottom, AtlasSpace.xs)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.top, AtlasSpace.l)
        .help(isExpanded.wrappedValue ? "Hide \(title)" : "Show \(title)")
        .accessibilityAddTraits(.isHeader)
        .accessibilityValue(isExpanded.wrappedValue ? "Expanded" : "Collapsed")
    }

    private func sidebarHeading(_ title: String) -> some View {
        Text(title)
            .font(AtlasFont.caption)
            .foregroundStyle(AtlasColor.muted)
            .padding(.horizontal, AtlasSpace.s)
            .padding(.bottom, AtlasSpace.xs)
            .accessibilityAddTraits(.isHeader)
    }

    private func agentHelp(_ agent: Agent) -> String {
        let count = model.skillCountsByAgent[agent, default: 0]
        let skills = count == 0 ? "No skills yet" : "\(count) \(count == 1 ? "skill" : "skills")"
        let state = model.agentState(agent)
        return ([agent.name, agent.maker, state?.title, skills].compactMap { $0 }.joined(separator: " · "))
            + (state.map { "\n\($0.explanation)" } ?? "")
    }

    /// The row's second line: the agent's state, then who makes it.
    private func agentSubtitle(_ agent: Agent) -> String? {
        // An agent found on this Mac reads its skills whether or not it has a folder of its own, so
        // only an agent that wasn't found earns a state label.
        let state = model.agentState(agent).flatMap { [.configured, .installed].contains($0) ? nil : $0.title }
        return [state, agent.maker].compactMap { $0 }.joined(separator: " · ")
    }

    private func sidebarCount(for filter: LibraryFilter) -> Int? {
        if filter == .updates { return model.outdatedSkillIDs.isEmpty ? nil : model.outdatedSkillIDs.count }
        // Critical and warning findings only. Nothing shows when the library is clean.
        if filter == .health { return model.healthAttentionCount > 0 ? model.healthAttentionCount : nil }
        guard filter.showsSkills, model.hasLoaded else { return nil }
        if case .agent(let agent) = filter { return model.skillCountsByAgent[agent, default: 0] }
        if filter == .cache && !model.hasLoadedPluginCache { return nil }
        return cache.count(for: filter, model: model)
    }

    /// The cache holds copies the library doesn't install, so its count reads as background
    /// information. It stays muted and fades further, so it doesn't outshout All Skills.
    private static let quietCountOpacity = 0.6

    private func filterRow(_ value: LibraryFilter) -> some View {
        let selected = currentFilter == value
        let agent: Agent? = if case .agent(let agent) = value { agent } else { nil }
        let count = sidebarCount(for: value)
        return Button { select(value) } label: {
            SidebarRow(
                title: value.title,
                icon: value.icon,
                agent: agent,
                count: count,
                selected: selected,
                // An installed agent no skill reaches yet reads quieter than the ones in use.
                muted: agent != nil && count == 0 && !selected,
                subtitle: agent.flatMap(agentSubtitle),
                countTint: value == .health ? AtlasColor.warning : AtlasColor.muted,
                countOpacity: value == .cache ? Self.quietCountOpacity : 1
            )
        }
        .help(agent.map(agentHelp) ?? value.help)
        .buttonStyle(SidebarButtonStyle(selected: selected, focused: selected && sidebarFocused, namespace: sidebarSelection))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

private struct SidebarRow: View {
    let title: String
    let icon: String
    let agent: Agent?
    let count: Int?
    let selected: Bool
    var muted = false
    /// A quiet second line, such as who makes an agent and what kind it is.
    var subtitle: String? = nil
    var countTint: Color = AtlasColor.muted
    var countOpacity = 1.0

    var body: some View {
        HStack(spacing: AtlasSpace.s) {
            Group {
                if let agent {
                    AgentLogo(agent: agent).opacity(muted ? 0.5 : 1)
                } else {
                    Image(systemName: icon)
                        .foregroundStyle(selected ? AtlasColor.ink : AtlasColor.muted)
                }
            }
            .frame(width: 18, height: 16)
            .accessibilityHidden(true)
            // One weight for every state: swapping to semibold on selection made titles jump wider.
            // The pill and the icon turning ink carry the selection.
            VStack(alignment: .leading, spacing: 0) {
                Text(title)
                    .font(AtlasFont.body)
                    .lineLimit(1)
                if let subtitle {
                    Text(subtitle)
                        .font(AtlasFont.metadata)
                        .foregroundStyle(AtlasColor.muted)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 3)
            if let count {
                Text(count, format: .number)
                    .font(AtlasFont.metadata)
                    .monospacedDigit()
                    .foregroundStyle(countTint)
                    .opacity(countOpacity)
                    .contentTransition(.numericText())
            }
        }
        // Two-line rows get room above and below, so stacked rows don't touch.
        .padding(.vertical, subtitle == nil ? 0 : 4)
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
            let shape = RoundedRectangle(cornerRadius: AtlasRadius.row, style: .continuous)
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
