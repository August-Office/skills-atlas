import AppKit
import AtlasCore
import SwiftUI

extension LibraryView {
    private static let mainFilters: [LibraryFilter] = [.home, .all, .discover, .favourites, .recent]
    static let toolFilters: [LibraryFilter] = [.updates, .activity, .health, .variants, .cache]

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
                .padding(.horizontal, AtlasSpace.s)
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
        if filter == .updates { return model.outdatedSkillIDs.isEmpty ? nil : model.outdatedSkillIDs.count }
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
}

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
