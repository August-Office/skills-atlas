import AppKit
import AtlasCore
import SwiftUI

/// Reviews an install plan for a collection, an imported collection or a backup restore.
/// Nothing changes until the person chooses Install; conflicts are replaced only when picked.
struct PlanReviewSheet: View {
    @Environment(\.dismiss) private var dismiss
    let request: PlanRequest
    let model: LibraryModel
    @State private var agents: Set<Agent> = []
    /// Nil installs into personal folders.
    @State private var projectID: UUID?
    @State private var plan: InstallPlan?
    @State private var replacing: Set<String> = []
    @State private var report: PlanReport?
    @State private var working = false
    @State private var saveCollection = true

    private var choosesDestination: Bool {
        if case .restore = request { false } else { true }
    }

    private var isImport: Bool {
        if case .imported = request { true } else { false }
    }

    private var agentChoices: [Agent] {
        model.relevantAgents.isEmpty ? Agent.allCases : model.relevantAgents
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            header
            if report == nil, choosesDestination { destinationControls }
            if let report {
                ScrollView { results(report) }
            } else if let plan {
                totals(plan)
                if plan.items.isEmpty {
                    Text("This collection has no skills.").foregroundStyle(AtlasColor.muted)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollView { groups(plan) }
                }
            } else {
                AtlasProgress("Checking destinations…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            AtlasDivider()
            footer
        }
        .font(AtlasFont.body)
        .foregroundStyle(AtlasColor.ink)
        .padding(AtlasSpace.sheet)
        .frame(width: 680, height: 580)
        .background(AtlasColor.canvas)
        .onAppear {
            if agents.isEmpty { agents = [agentChoices.contains(.claude) ? .claude : (agentChoices.first ?? .claude)] }
        }
        .task(id: "\(agents.map(\.rawValue).sorted())\(projectID?.uuidString ?? "")") {
            guard !agents.isEmpty || !choosesDestination else { return }
            await makePlan()
        }
    }

    // MARK: - Header and controls

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(report == nil ? title : "Done")
                .atlasHeading()
                .tracking(-0.5)
                .accessibilityAddTraits(.isHeader)
            Text(report == nil ? subtitle : (plan.map { "Results for \($0.title)" } ?? ""))
                .foregroundStyle(AtlasColor.muted)
                .lineLimit(2)
        }
    }

    private var title: String {
        switch request {
        case .collection(let collection): "Apply \(collection.name)"
        case .imported(let imported): "Import \(imported.collection.name)"
        case .restore: "Restore from Backup"
        }
    }

    private var subtitle: String {
        switch request {
        case .collection, .imported: "Choose where to install. Nothing changes until you choose Install."
        case .restore(let restore):
            "Backup from \(restore.manifest.createdAt.formatted(date: .abbreviated, time: .shortened)). Nothing changes until you choose Restore."
        }
    }

    private var destinationControls: some View {
        HStack(spacing: 12) {
            Menu {
                ForEach(agentChoices) { agent in
                    Toggle(agent.name, isOn: Binding(
                        get: { agents.contains(agent) },
                        set: { on in
                            if on { agents.insert(agent) } else if agents.count > 1 { agents.remove(agent) }
                        }
                    ))
                }
            } label: {
                Text(agents.count == 1 ? (agents.first?.name ?? "Agent") : "\(agents.count) Agents")
            }
            .fixedSize()
            .help("Agents to install for. Atlas uses the fewest folders that cover them.")
            Picker("Install In", selection: $projectID) {
                Text("Personal Folders").tag(UUID?.none)
                if !model.availableProjects.isEmpty {
                    Divider()
                    ForEach(model.availableProjects) { project in
                        Text(project.name).tag(UUID?.some(project.id))
                    }
                }
            }
            .fixedSize()
            Spacer()
        }
        .disabled(working)
    }

    private func totals(_ plan: InstallPlan) -> some View {
        let present = plan.items.filter { $0.action == .alreadyPresent }.count
        return HStack(spacing: 8) {
            PlanCount(value: plan.installs.count, label: "To Install")
            PlanCount(value: plan.conflicts.count, label: plan.conflicts.count == 1 ? "Conflict" : "Conflicts")
            PlanCount(value: present, label: "Already There")
            PlanCount(value: plan.unavailable.count, label: "Unavailable")
        }
    }

    // MARK: - Plan groups

    private func groups(_ plan: InstallPlan) -> some View {
        let present = plan.items.filter { $0.action == .alreadyPresent }
        return VStack(alignment: .leading, spacing: 14) {
            if !plan.conflicts.isEmpty {
                PlanGroup(title: "Conflicts", detail: "A different copy is already there. Atlas backs it up before replacing it.",
                          items: plan.conflicts) { row($0) }
            }
            if !plan.installs.isEmpty {
                PlanGroup(title: "To Install", items: plan.installs) { row($0) }
            }
            if !present.isEmpty {
                PlanGroup(title: "Already There", items: present) { row($0) }
            }
            if !plan.unavailable.isEmpty {
                PlanGroup(title: "Unavailable", items: plan.unavailable) { row($0) }
            }
        }
        .padding(.bottom, AtlasSpace.xs)
    }

    private func row(_ item: InstallPlan.Item) -> some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    if let agent = item.agent { AgentLogo(agent: agent) }
                    Text(item.name).font(AtlasFont.rowTitle)
                }
                if let destination = item.destination {
                    Text(abbreviatedPath(destination))
                        .font(AtlasFont.metadata)
                        .foregroundStyle(AtlasColor.muted)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(destination.path)
                }
                if case .unavailable(let reason) = item.action {
                    Text(reason).font(AtlasFont.caption).foregroundStyle(AtlasColor.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
                ForEach(item.notes, id: \.self) { note in
                    Text(note).font(AtlasFont.caption).foregroundStyle(AtlasColor.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 8)
            if case .conflict(_, let modified) = item.action {
                VStack(alignment: .trailing, spacing: 3) {
                    Toggle("Replace", isOn: Binding(
                        get: { replacing.contains(item.id) },
                        set: { if $0 { replacing.insert(item.id) } else { replacing.remove(item.id) } }
                    ))
                    .toggleStyle(.checkbox)
                    .disabled(working)
                    Label(modified ? "Existing Copy Has Edits" : "Existing Copy Unedited",
                          systemImage: modified ? "pencil" : "checkmark.seal")
                        .font(AtlasFont.caption)
                        .foregroundStyle(AtlasColor.muted)
                        .help(modified
                              ? "The copy there changed since Atlas installed it, or Atlas didn’t install it."
                              : "The copy there is exactly as Atlas installed it.")
                }
            }
        }
        .padding(.vertical, AtlasSpace.s)
        .padding(.horizontal, AtlasSpace.m)
        .accessibilityElement(children: .combine)
    }

    // MARK: - Results

    private func results(_ report: PlanReport) -> some View {
        let replaced = report.results.compactMap { entry -> (InstallPlan.Item, URL)? in
            if case .replaced(let backup) = entry.result { (entry.item, backup) } else { nil }
        }
        let skipped = report.results.filter { if case .skipped = $0.result { true } else { false } }.count
        return VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                PlanCount(value: report.installedCount - replaced.count, label: "Installed")
                PlanCount(value: replaced.count, label: "Replaced")
                PlanCount(value: skipped, label: "Skipped")
                PlanCount(value: report.failures.count, label: "Failed")
            }
            if !report.failures.isEmpty {
                PlanGroup(title: "Failed", items: report.failures.map { ResultLine(name: $0.item.name, detail: $0.message) }) {
                    resultRow($0.name, $0.detail, icon: "exclamationmark.triangle")
                }
            }
            if !replaced.isEmpty {
                PlanGroup(title: "Replaced", detail: "Earlier copies are saved in Atlas’s backups.",
                          items: replaced.map { ResultLine(name: $0.0.name, detail: abbreviatedPath($0.1)) }) {
                    resultRow($0.name, $0.detail, icon: "arrow.triangle.2.circlepath")
                }
            }
            if isImport, saveCollection {
                Label("Saved to your collections.", systemImage: "checkmark.circle")
                    .foregroundStyle(AtlasColor.muted)
            }
        }
    }

    private func resultRow(_ name: String, _ detail: String, icon: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: icon).foregroundStyle(AtlasColor.muted).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(name).font(AtlasFont.rowTitle)
                Text(detail).font(AtlasFont.caption).foregroundStyle(AtlasColor.muted)
                    .fixedSize(horizontal: false, vertical: true)
                    .copyable(detail)
            }
            Spacer()
        }
        .padding(.vertical, AtlasSpace.s)
        .padding(.horizontal, AtlasSpace.m)
    }

    // MARK: - Footer

    private var footer: some View {
        HStack(spacing: 8) {
            if isImport, report == nil {
                Toggle("Save to My Collections", isOn: $saveCollection)
                    .toggleStyle(.checkbox)
                    .disabled(working)
            }
            if working { AtlasProgress("Working") }
            Spacer()
            if report != nil {
                Button("Done") { close() }.keyboardShortcut(.defaultAction)
                .buttonStyle(AtlasButtonStyle(prominent: true))
            } else {
                Button("Cancel", role: .cancel) { close() }
                    .keyboardShortcut(.cancelAction)
                    .disabled(working)
                Button(runTitle) { run() }
                    .buttonStyle(AtlasButtonStyle(prominent: true))
                    .keyboardShortcut(.defaultAction)
                    .disabled(working || plan == nil || runCount == 0 && !(isImport && saveCollection))
            }
        }
        .buttonStyle(AtlasButtonStyle())
    }

    private var runCount: Int { (plan?.installs.count ?? 0) + replacing.count }

    private var runTitle: String {
        if runCount == 0 { return isImport && saveCollection ? "Save Collection" : "Nothing to Install" }
        let verb = if case .restore = request { "Restore" } else { "Install" }
        return "\(verb) \(runCount)"
    }

    // MARK: - Actions

    private func makePlan() async {
        replacing = []
        let project = model.availableProjects.first { $0.id == projectID }?.url
        switch request {
        case .collection(let collection):
            guard let catalog = model.catalog else { return }
            plan = await model.library.planCollection(collection, agents: agents, project: project, catalog: catalog)
        case .imported(let imported):
            guard let catalog = model.catalog else { return }
            plan = await model.library.planCollectionImport(imported, agents: agents, project: project, catalog: catalog)
        case .restore(let restore):
            plan = restore.plan
        }
    }

    private func run() {
        guard let plan else { return }
        working = true
        let chosen = replacing
        Task {
            let result = await model.library.execute(plan, replacing: chosen)
            if case .imported(let imported) = request, saveCollection {
                do { _ = try await model.library.saveImportedCollection(imported) }
                catch { model.notification = error.localizedDescription }
            }
            report = result
            working = false
            if result.installedCount > 0 { await model.reload() }
        }
    }

    /// Cancel and Done both delete any staged import or restore files.
    private func close() {
        switch request {
        case .imported(let imported): Task { await model.library.discardImport(imported) }
        case .restore(let restore): Task { await model.library.discardRestore(restore) }
        case .collection: break
        }
        dismiss()
    }
}

private struct ResultLine: Identifiable {
    let id = UUID()
    let name: String
    let detail: String
}

/// A labelled count, such as "3 To Install".
struct PlanCount: View {
    let value: Int
    let label: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 5) {
            Text("\(value)").font(AtlasFont.rowTitle).monospacedDigit()
            Text(label).font(AtlasFont.caption).foregroundStyle(AtlasColor.muted)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(AtlasColor.inset, in: RoundedRectangle(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(AtlasColor.border))
        .opacity(value == 0 ? 0.6 : 1)
        .accessibilityElement(children: .combine)
    }
}

/// A titled card of rows separated by hairlines.
struct PlanGroup<Item, ID: Hashable, Row: View>: View {
    let title: String
    var detail: String?
    let items: [Item]
    let id: KeyPath<Item, ID>
    @ViewBuilder let row: (Item) -> Row

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text(title).font(AtlasFont.section).accessibilityAddTraits(.isHeader)
                if let detail {
                    Text(detail).font(AtlasFont.caption).foregroundStyle(AtlasColor.muted).lineLimit(1)
                        .help(detail)
                }
            }
            AtlasCard {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(items.enumerated()), id: \.offset) { index, item in
                        if index > 0 { AtlasDivider() }
                        row(item)
                    }
                }
            }
        }
    }
}

extension PlanGroup where Item: Identifiable, ID == Item.ID {
    init(title: String, detail: String? = nil, items: [Item], @ViewBuilder row: @escaping (Item) -> Row) {
        self.init(title: title, detail: detail, items: items, id: \.id, row: row)
    }
}
