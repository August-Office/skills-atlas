import AtlasCore
import SwiftUI

/// Which skills each agent has in the personal library and each saved project, with copies that
/// differ from the rest marked.
struct AvailabilityMatrixView: View {
    @Environment(\.dismiss) private var dismiss
    let model: LibraryModel
    @State private var catalog: ProjectCatalog?
    @State private var matrix: AvailabilityMatrix?
    @State private var onlyDifferences = false
    /// Nil shows every agent.
    @State private var agent: Agent?
    @State private var search = ""
    @FocusState private var searchFocused: Bool

    private static let nameWidth: CGFloat = 220
    private static let columnWidth: CGFloat = 132

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            header
            if let catalog, let matrix {
                controls(matrix)
                let rows = filteredRows(matrix)
                if rows.isEmpty {
                    let filtered = agent != nil || !search.trimmingCharacters(in: .whitespaces).isEmpty
                    if matrix.rows.isEmpty {
                        ContentUnavailableView("No Skills to Compare", systemImage: "square.grid.3x3",
                                               description: Text("Add a personal or project skill to see it here."))
                    } else if filtered {
                        ContentUnavailableView("No Matching Skills", systemImage: "magnifyingglass",
                                               description: Text("Try changing the filters."))
                    } else {
                        ContentUnavailableView("No Differences", systemImage: "checkmark.seal",
                                               description: Text("The copies Atlas compared all match."))
                    }
                } else {
                    table(matrix, rows: rows)
                }
                legend(catalog)
            } else {
                AtlasProgress("Scanning the library and saved projects…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            AtlasDivider()
            HStack {
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(AtlasButtonStyle(prominent: true))
            }
            .buttonStyle(AtlasButtonStyle())
        }
        .font(AtlasFont.body)
        .foregroundStyle(AtlasColor.ink)
        .padding(AtlasSpace.sheet)
        .frame(minWidth: 760, idealWidth: 900, minHeight: 540, idealHeight: 620)
        .background(AtlasColor.canvas)
        .task {
            let scanned = await model.scanAllProjects()
            matrix = scanned.availabilityMatrix
            catalog = scanned
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Skills Across Projects").atlasHeading().accessibilityAddTraits(.isHeader)
            Text("Personal and project copies, by agent")
                .foregroundStyle(AtlasColor.muted)
        }
    }

    private func controls(_ matrix: AvailabilityMatrix) -> some View {
        HStack(spacing: 12) {
            AtlasSearchField(prompt: "Filter skills", accessibilityTitle: "Filter Skills", text: $search, focus: $searchFocused)
                .frame(maxWidth: 260)
            Picker("Agent", selection: $agent) {
                Text("All Agents").tag(Agent?.none)
                Divider()
                ForEach(matrix.agents) { Text($0.name).tag(Agent?.some($0)) }
            }
            .fixedSize()
            Toggle("Only Differences", isOn: $onlyDifferences).toggleStyle(.checkbox)
            Spacer()
            Text("\(filteredRows(matrix).count) of \(matrix.rows.count)")
                .font(AtlasFont.caption).monospacedDigit().foregroundStyle(AtlasColor.muted)
        }
    }

    private func filteredRows(_ matrix: AvailabilityMatrix) -> [AvailabilityMatrix.Row] {
        let query = search.trimmingCharacters(in: .whitespaces).lowercased()
        return matrix.rows.filter { row in
            (!onlyDifferences || row.differs)
                && (query.isEmpty || row.name.lowercased().contains(query))
                && agent.map { chosen in matrix.scopes.contains { row.cell(agent: chosen, scope: $0)?.isPresent == true } } != false
        }
    }

    private func table(_ matrix: AvailabilityMatrix, rows: [AvailabilityMatrix.Row]) -> some View {
        AtlasCard {
            GeometryReader { proxy in
                ScrollView([.horizontal, .vertical]) {
                    LazyVStack(alignment: .leading, spacing: 0, pinnedViews: [.sectionHeaders]) {
                        Section {
                            ForEach(rows) { row in
                                HStack(spacing: 0) {
                                    Text(row.name)
                                        .font(AtlasFont.rowTitle)
                                        .lineLimit(1)
                                        .truncationMode(.tail)
                                        .frame(width: Self.nameWidth, alignment: .leading)
                                        .help(row.name)
                                    ForEach(matrix.scopes, id: \.self) { scope in
                                        cell(row, scope: scope, agents: matrix.agents)
                                            .frame(width: Self.columnWidth, alignment: .leading)
                                    }
                                }
                                .padding(.horizontal, AtlasSpace.m)
                                .frame(maxWidth: .infinity, minHeight: 32, alignment: .leading)
                                .overlay(alignment: .bottom) { AtlasDivider() }
                            }
                        } header: {
                            HStack(spacing: 0) {
                                Text("Skill").frame(width: Self.nameWidth, alignment: .leading)
                                ForEach(matrix.scopes, id: \.self) { scope in
                                    Text(name(scope))
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                        .frame(width: Self.columnWidth, alignment: .leading)
                                        .help(name(scope))
                                }
                            }
                            .font(AtlasFont.label)
                            .foregroundStyle(AtlasColor.muted)
                            .padding(.horizontal, AtlasSpace.m)
                            .frame(maxWidth: .infinity, minHeight: 32, alignment: .leading)
                            .background(AtlasColor.inset)
                            .overlay(alignment: .bottom) { AtlasDivider() }
                        }
                    }
                    .frame(minWidth: proxy.size.width, minHeight: proxy.size.height, alignment: .topLeading)
                }
            }
        }
    }

    private func name(_ scope: LibraryScope) -> String {
        switch scope {
        case .personal: return "Personal"
        case .project(let id, let subpath):
            let project = catalog?.project(id)?.name ?? model.projects.first { $0.id == id }?.project.name ?? "Project"
            return subpath.isEmpty ? project : "\(project)/\(subpath)"
        }
    }

    @ViewBuilder
    private func cell(_ row: AvailabilityMatrix.Row, scope: LibraryScope, agents: [Agent]) -> some View {
        let shown = agent.map { [$0] } ?? agents
        let present = shown.filter { row.cell(agent: $0, scope: scope)?.isPresent == true }
        let outlier = present.contains { row.isOutlier(agent: $0, scope: scope) }
            || present.contains { row.cell(agent: $0, scope: scope)?.differs == true }
        let copies = Dictionary(present.flatMap { row.cell(agent: $0, scope: scope)?.copies ?? [] }.map { ($0.id, $0) },
                                uniquingKeysWith: { first, _ in first }).values
        HStack(spacing: 5) {
            if present.isEmpty {
                Text("·").foregroundStyle(AtlasColor.muted).accessibilityLabel("Not installed")
            } else {
                if agent == nil {
                    AgentStrip(agents: present, limit: 3)
                } else {
                    Image(systemName: "checkmark").font(AtlasFont.system(.caption, weight: .semibold))
                        .accessibilityLabel("Installed")
                }
                if let version = Set(copies.compactMap(\.version)).sorted().first {
                    Text("v\(version)").font(AtlasFont.metadata).foregroundStyle(AtlasColor.muted).lineLimit(1)
                }
                if outlier {
                    Text("≠")
                        .font(AtlasFont.rowTitle)
                        .padding(.horizontal, AtlasSpace.xs)
                        .background(AtlasColor.selected, in: RoundedRectangle(cornerRadius: AtlasRadius.badge, style: .continuous))
                        .accessibilityLabel("Differs")
                }
                if copies.contains(where: \.hasLocalModifications) {
                    Image(systemName: "pencil").font(AtlasFont.system(.caption)).foregroundStyle(AtlasColor.muted)
                        .accessibilityLabel("Edited since install")
                }
            }
        }
        .help(present.isEmpty ? "Not in \(name(scope))" : cellHelp(present: present, copies: Array(copies), outlier: outlier))
    }

    private func cellHelp(present: [Agent], copies: [AvailabilityMatrix.Copy], outlier: Bool) -> String {
        var lines = [present.map(\.name).joined(separator: ", ")]
        lines += copies.map { abbreviatedPath($0.folder) + " · " + shortFingerprint($0.fingerprint) }
        if outlier { lines.append("This copy differs from the most common version.") }
        return lines.joined(separator: "\n")
    }

    private func legend(_ catalog: ProjectCatalog) -> some View {
        HStack(spacing: 16) {
            Label("Differs from the most common version", systemImage: "notequal")
            Label("Edited Since Install", systemImage: "pencil")
            if catalog.projects.isEmpty {
                Label("Add projects in the sidebar to compare them", systemImage: "folder.badge.plus")
            }
            if !catalog.unavailable.isEmpty {
                Label("\(catalog.unavailable.count) unavailable \(catalog.unavailable.count == 1 ? "project" : "projects") skipped",
                      systemImage: "exclamationmark.triangle")
            }
            Spacer()
        }
        .font(AtlasFont.caption)
        .foregroundStyle(AtlasColor.muted)
    }
}
