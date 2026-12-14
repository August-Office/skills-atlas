import AppKit
import AtlasCore
import SwiftUI

/// Which skills each agent has in the personal library and each saved project, with copies that
/// differ from the rest marked.
struct AvailabilityMatrixView: View {
    @Environment(\.dismiss) private var dismiss
    let model: LibraryModel
    @State private var catalog: ProjectCatalog?
    @State private var matrix: AvailabilityMatrix?
    @State private var visibleRows: [AvailabilityMatrix.Row] = []
    @State private var onlyDifferences = false
    /// Nil shows every agent.
    @State private var agent: Agent?
    private struct Selection: Hashable {
        let row: String
        let scope: LibraryScope
    }
    @State private var selection: Selection?
    @State private var search = ""
    @FocusState private var searchFocused: Bool

    private static let nameWidth: CGFloat = 220
    private static let columnWidth: CGFloat = 132

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            header
            if let catalog, let matrix {
                if let issue = catalog.issues.first {
                    DisclosureGroup(catalog.issues.count == 1 ? "Partial scan · 1 issue" : "Partial scan · \(catalog.issues.count) issues") {
                        ScrollView {
                            VStack(alignment: .leading, spacing: 6) {
                                ForEach(catalog.issues) { item in
                                    Text([item.path, item.message].compactMap { $0 }.joined(separator: " · "))
                                        .textSelection(.enabled)
                                }
                            }.frame(maxWidth: .infinity, alignment: .leading)
                        }.frame(maxHeight: 100)
                    }
                    .font(AtlasFont.caption)
                    .help(issue.message)
                }
                let rows = filteredRows()
                controls(matrix, count: rows.count)
                if rows.isEmpty {
                    if !catalog.issues.isEmpty || !catalog.unavailable.isEmpty {
                        ContentUnavailableView("Scan Incomplete", systemImage: "exclamationmark.triangle",
                                               description: Text("Some folders or projects were unavailable. Results may be missing."))
                    } else if matrix.rows.isEmpty {
                        ContentUnavailableView("No Skills to Compare", systemImage: "square.grid.3x3",
                                               description: Text("Add a personal or project skill to see it here."))
                    } else if onlyDifferences && matchingRows.contains(where: { $0.comparison.isIncomplete }) {
                        ContentUnavailableView("Comparison Incomplete", systemImage: "questionmark.circle",
                                               description: Text("No confirmed differences. Turn off Only Differences to see unchecked copies."))
                    } else if onlyDifferences && !matchingRows.isEmpty {
                        ContentUnavailableView("No Differences Found", systemImage: "checkmark.seal",
                                               description: Text("No verified copies differ within this selection."))
                    } else {
                        ContentUnavailableView("No Matching Skills", systemImage: "magnifyingglass",
                                               description: Text("Try changing the filters."))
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
                if agent != nil || onlyDifferences || !search.isEmpty {
                    Button("Clear Filters") {
                        agent = nil
                        onlyDifferences = false
                        search = ""
                    }
                }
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
            let result = scanned.availabilityMatrix
            matrix = result
            visibleRows = result.rows(for: agent)
            catalog = scanned
        }
        .onChange(of: agent) { _, chosen in visibleRows = matrix?.rows(for: chosen) ?? [] }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Skills Across Projects").atlasHeading().accessibilityAddTraits(.isHeader)
            Text("Select a skill’s agent icons to see its folders and compatible agents.")
                .foregroundStyle(AtlasColor.muted)
        }
    }

    private func controls(_ matrix: AvailabilityMatrix, count: Int) -> some View {
        HStack(spacing: 12) {
            AtlasSearchField(prompt: "Filter skills", accessibilityTitle: "Filter Skills", text: $search, focus: $searchFocused)
                .frame(maxWidth: 260)
            Picker("Agent", selection: $agent) {
                Text("All Compatible Agents").tag(Agent?.none)
                Divider()
                ForEach(matrix.agents) { reader in
                    Text(model.relevantAgents.contains(reader) ? reader.name : "\(reader.name) · Not detected")
                        .tag(Agent?.some(reader))
                }
            }
            .frame(maxWidth: 250)
            Toggle("Only Differences", isOn: $onlyDifferences).toggleStyle(.checkbox)
            Spacer()
            Text("\(count) of \(visibleRows.count)")
                .font(AtlasFont.caption).monospacedDigit().foregroundStyle(AtlasColor.muted)
        }
    }

    private var matchingRows: [AvailabilityMatrix.Row] {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        return query.isEmpty ? visibleRows : visibleRows.filter { $0.name.localizedCaseInsensitiveContains(query) }
    }

    private func filteredRows() -> [AvailabilityMatrix.Row] {
        onlyDifferences ? matchingRows.filter(\.differs) : matchingRows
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
        let copies = Dictionary(present.flatMap { row.cell(agent: $0, scope: scope)?.copies ?? [] }.map { ($0.id, $0) },
                                uniquingKeysWith: { first, _ in first }).values.sorted { $0.id < $1.id }
        let key = Selection(row: row.id, scope: scope)
        if present.isEmpty {
            Text("·").foregroundStyle(AtlasColor.muted).accessibilityLabel("No copy found")
        } else {
            let help = cellHelp(present: present, copies: copies, outlier: outlier, tied: row.mostCommonFingerprint == nil)
            Button { selection = key } label: {
                HStack(spacing: 5) {
                    if agent == nil {
                        AgentStrip(agents: present.filter(model.relevantAgents.contains) + present.filter { !model.relevantAgents.contains($0) }, limit: 3)
                    } else {
                        Image(systemName: "checkmark").font(AtlasFont.system(.caption, weight: .semibold))
                    }
                    if let version = copies.first?.version, copies.allSatisfy({ $0.version == version }) {
                        Text("v\(version)").font(AtlasFont.metadata).foregroundStyle(AtlasColor.muted).lineLimit(1)
                    }
                    if outlier {
                        Text("≠")
                            .font(AtlasFont.rowTitle)
                            .padding(.horizontal, AtlasSpace.xs)
                            .background(AtlasColor.selected, in: RoundedRectangle(cornerRadius: AtlasRadius.badge, style: .continuous))
                            .accessibilityLabel("Differs")
                    }
                    if copies.contains(where: { $0.fingerprint == nil }) {
                        Image(systemName: "questionmark.circle").accessibilityLabel("Unchecked package")
                    }
                    if copies.contains(where: \.hasLocalModifications) {
                        Image(systemName: "pencil").font(AtlasFont.system(.caption)).foregroundStyle(AtlasColor.muted)
                            .accessibilityLabel("Edited since install")
                    }
                }
                .frame(maxWidth: .infinity, minHeight: 30, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(help)
            .accessibilityLabel("\(row.name), \(name(scope))")
            .accessibilityValue(help)
            .popover(isPresented: Binding(get: { selection == key }, set: { if !$0 && selection == key { selection = nil } })) {
                VStack(alignment: .leading, spacing: AtlasSpace.m) {
                    Text(row.name).font(AtlasFont.rowTitle)
                    Text(name(scope)).foregroundStyle(AtlasColor.muted)
                    ScrollView {
                        VStack(alignment: .leading, spacing: AtlasSpace.m) {
                            ForEach(copies) { copy in
                                let readers = present.filter { row.cell(agent: $0, scope: scope)?.copies.contains(copy) == true }
                                let local = readers.filter(model.relevantAgents.contains)
                                let others = readers.filter { !model.relevantAgents.contains($0) }
                                AtlasDivider()
                                HStack {
                                    Text(abbreviatedPath(copy.folder)).font(AtlasFont.mono).textSelection(.enabled)
                                        .fixedSize(horizontal: false, vertical: true)
                                    Spacer()
                                    Button { NSWorkspace.shared.activateFileViewerSelecting([copy.folder]) } label: {
                                        Image(systemName: "folder")
                                    }
                                    .help("Reveal in Finder").accessibilityLabel("Reveal in Finder")
                                }
                                Text(copy.fingerprint == nil ? "Comparison unavailable" : "Fingerprint · " + shortFingerprint(copy.fingerprint))
                                    .foregroundStyle(AtlasColor.muted)
                                if !local.isEmpty {
                                    Text("Available to " + local.map(\.name).formatted(.list(type: .and)))
                                }
                                if !others.isEmpty {
                                    DisclosureGroup("Compatible but not detected (\(others.count))") {
                                        Text(others.map(\.name).joined(separator: ", ")).foregroundStyle(AtlasColor.muted)
                                            .fixedSize(horizontal: false, vertical: true)
                                    }
                                }
                            }
                        }
                    }
                    .frame(height: copies.count > 1 ? 300 : 180)
                }
                .padding(AtlasSpace.l)
                .frame(width: 380)
                .font(AtlasFont.body)
            }
        }
    }

    private func cellHelp(present: [Agent], copies: [AvailabilityMatrix.Copy], outlier: Bool, tied: Bool) -> String {
        var lines = [present.map(\.name).joined(separator: ", ")]
        lines += copies.map { abbreviatedPath($0.folder) + " · " + ($0.fingerprint == nil ? "Couldn’t compare" : shortFingerprint($0.fingerprint)) }
        if outlier { lines.append(tied ? "Versions differ. No single version is most common." : "A copy here differs from the most common version.") }
        return lines.joined(separator: "\n")
    }

    private func legend(_ catalog: ProjectCatalog) -> some View {
        HStack(spacing: 16) {
            Label("Different version", systemImage: "notequal")
            Label("Unchecked", systemImage: "questionmark.circle")
            Label("Edited Since Install", systemImage: "pencil")
            if catalog.projects.isEmpty && catalog.unavailable.isEmpty {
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
