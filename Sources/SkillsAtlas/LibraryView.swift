import AppKit
import AtlasCore
import SwiftUI

private enum LibraryFilter: Hashable {
    case all, variants, cache, agent(Agent)

    var title: String {
        switch self {
        case .all: "All skills"
        case .variants: "Multiple versions"
        case .cache: "Plugin cache"
        case .agent(let agent): agent.name
        }
    }

    var icon: String {
        switch self {
        case .all: "square.grid.2x2"
        case .variants: "square.on.square"
        case .cache: "shippingbox"
        case .agent(let agent): agent.icon
        }
    }

    func contains(_ skill: Skill) -> Bool {
        switch self {
        case .all: !skill.isCacheOnly
        case .variants: skill.hasDifferentInstructions && !skill.isCacheOnly
        case .cache: skill.locations.contains { $0.scope == .cache }
        case .agent(let agent): skill.locations.contains { $0.scope != .cache && $0.agents.contains(agent) }
        }
    }
}

struct LibraryView: View {
    let model: LibraryModel
    @State private var filter: LibraryFilter? = .all
    @State private var search = ""
    @State private var showIssues = false

    private var currentFilter: LibraryFilter { filter ?? .all }

    private var visibleSkills: [Skill] {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        return model.skills.filter { skill in
            currentFilter.contains(skill) && (query.isEmpty || skill.locations.contains { location in
                [location.manifest.name, location.manifest.description, location.id, location.origin ?? ""]
                    .contains { $0.localizedStandardContains(query) }
            })
        }
    }

    var body: some View {
        @Bindable var model = model
        let skills = visibleSkills

        NavigationSplitView {
            sidebar.navigationSplitViewColumnWidth(min: 175, ideal: 195, max: 220)
        } content: {
            libraryList(skills)
                .navigationSplitViewColumnWidth(min: 255, ideal: 320, max: 425)
        } detail: {
            if let skill = skills.first(where: { $0.id == model.selectedSkillID }) {
                SkillInspector(skill: skill, model: model).id(skill.id)
            } else {
                ContentUnavailableView("Select a skill", systemImage: "doc.text.magnifyingglass",
                                       description: Text("Choose a skill to view its files, locations, and model activity."))
            }
        }
        .navigationSplitViewStyle(.balanced)
        .tint(.atlasAccent)
        .toolbar {
            Button { Task { await model.reload() } } label: {
                Label("Refresh Library", systemImage: "arrow.clockwise")
            }
            .help("Rescan local skill folders")
            .disabled(model.loading)

            Button { model.chooseImport() } label: {
                Label("Install Skill", systemImage: "plus")
            }
            .help("Install from a skill folder")
        }
        .task { await model.reload() }
        .task(id: currentFilter) {
            if currentFilter == .cache { await model.loadPluginCache() }
        }
        .onChange(of: skills.map(\.id), initial: true) { _, ids in
            if let selected = model.selectedSkillID, ids.contains(selected) { return }
            model.selectedSkillID = ids.first
        }
        .onChange(of: model.installedSkillID) { _, id in
            if let id {
                filter = .all
                search = ""
                model.selectedSkillID = id
                model.installedSkillID = nil
            }
        }
        .sheet(item: $model.importing) { ImportSheet(request: $0, model: model) }
        .alert("Skills Atlas", isPresented: Binding(
            get: { model.notification != nil },
            set: { if !$0 { model.notification = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(model.notification ?? "")
        }
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            List(selection: $filter) {
                Section("Library") {
                    filterRow(.all)
                    filterRow(.variants)
                    filterRow(.cache)
                }
                Section("Agents") {
                    ForEach(Agent.allCases) { agent in filterRow(.agent(agent)) }
                }
            }
            .listStyle(.sidebar)

            Divider().padding(.horizontal, 12)
            Menu {
                Button(model.project == nil ? "Choose Project…" : "Choose Another Project…") { model.chooseProject() }
                if model.project != nil {
                    Button("Clear Project") { model.updateProject(nil) }
                }
            } label: {
                Label(model.project?.lastPathComponent ?? "Add project…", systemImage: "folder")
                    .lineLimit(1)
            }
            .menuStyle(.borderlessButton)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 15)
            .padding(.vertical, 13)
            .help(model.project?.path ?? "Scan skill folders in a project")
        }
    }

    private func filterRow(_ value: LibraryFilter) -> some View {
        let count = model.skills.count(where: value.contains)
        return HStack {
            Label(value.title, systemImage: value.icon)
            Spacer(minLength: 3)
            if model.hasLoaded && (value != .cache || model.hasLoadedPluginCache) {
                Text(count, format: .number)
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        }
        .tag(value)
    }

    private func libraryList(_ skills: [Skill]) -> some View {
        @Bindable var model = model

        return VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 10) {
                Text(currentFilter.title).font(.title2.weight(.semibold))
                    .accessibilityAddTraits(.isHeader)
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField("Search skills", text: $search)
                        .textFieldStyle(.plain)
                    if !search.isEmpty {
                        Button { search = "" } label: {
                            Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Clear search")
                    }
                }
                .padding(8)
                .background(.quaternary.opacity(0.55), in: RoundedRectangle(cornerRadius: 7))
            }
            .padding(15)

            Divider()
            if currentFilter == .cache && !model.hasLoadedPluginCache {
                ProgressView("Scanning plugin cache…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if !model.hasLoaded && model.loading {
                ProgressView("Scanning this Mac…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if skills.isEmpty {
                if search.isEmpty {
                    ContentUnavailableView("No skills here", systemImage: currentFilter.icon)
                } else {
                    ContentUnavailableView.search(text: search)
                }
            } else {
                List(skills, selection: $model.selectedSkillID) { skill in
                    SkillRow(skill: skill).tag(skill.id)
                }
                .listStyle(.plain)
            }
            Divider()
            HStack {
                if model.loading {
                    ProgressView().controlSize(.small)
                    Text("Scanning…")
                } else {
                    Label("\(skills.count) \(skills.count == 1 ? "skill" : "skills") on this Mac", systemImage: "laptopcomputer")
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
                            Text("Scan issues").font(.headline)
                            ScrollView {
                                ForEach(Array(model.issues.enumerated()), id: \.offset) { _, issue in
                                    Text(issue).textSelection(.enabled).padding(.bottom, 4)
                                }
                            }
                        }
                        .padding(16)
                        .frame(width: 380, height: 220, alignment: .topLeading)
                    }
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.background)
    }
}

private struct SkillRow: View {
    let skill: Skill

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            PackageIcon(size: 30)
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 5) {
                    Text(skill.manifest.name)
                        .font(.callout.weight(.semibold))
                        .lineLimit(1)
                    if skill.hasDifferentInstructions {
                        Image(systemName: "square.on.square")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .accessibilityLabel("Multiple instruction versions")
                    }
                }
                Text(skill.manifest.description.isEmpty ? "No description" : skill.manifest.description)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            Spacer(minLength: 0)
            Text(skill.locations.count, format: .number)
                .font(.caption2.monospacedDigit())
                .foregroundStyle(.secondary)
                .accessibilityLabel("\(skill.locations.count) locations")
                .padding(.top, 2)
        }
        .padding(.vertical, 5)
    }
}

struct PackageIcon: View {
    let size: CGFloat

    var body: some View {
        Image(systemName: "shippingbox")
            .font(.system(size: size * 0.47, weight: .medium))
            .foregroundStyle(Color.atlasAccent)
            .frame(width: size, height: size)
            .background(Color.atlasAccent.opacity(0.12), in: RoundedRectangle(cornerRadius: size * 0.24))
            .accessibilityHidden(true)
    }
}

extension Color {
    static let atlasAccent = Color(nsColor: .systemIndigo)
}
