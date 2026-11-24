import AppKit
import AtlasCore
import SwiftUI

/// What a plan review sheet is reviewing. Collections and imports let the person pick where to install.
enum PlanRequest: Identifiable {
    case collection(SkillCollection)
    case imported(CollectionImport)
    case restore(RestorePreparation)

    var id: String {
        switch self {
        case .collection(let collection): "collection-\(collection.id)"
        case .imported(let imported): "import-\(imported.id)"
        case .restore(let restore): "restore-\(restore.id)"
        }
    }
}

/// File menu commands for export, import, collections and backups.
struct PortabilityCommands: Commands {
    let model: LibraryModel

    var body: some Commands {
        CommandGroup(after: .importExport) {
            Button("Collections…") { model.showingCollections = true }
                .keyboardShortcut("k", modifiers: [.command, .shift])
            Button("Import Collection…") { model.importCollection() }
            Button("Compare Skills Across Projects…") { model.showingMatrix = true }
            Divider()
            Button("Export Library Inventory…") { model.exportInventory() }
            Button("Export Skill…") { model.exportSelectedSkill() }
                .disabled(model.selectedSkillID == nil)
            Divider()
            Button("Back Up Atlas-Installed Skills…") { model.backUpManagedSkills() }
            Button("Restore from Backup…") { model.restoreBackup() }
        }
    }
}

extension LibraryModel {
    private func chooseFolder(_ prompt: String) -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.prompt = prompt
        return panel.runModal() == .OK ? panel.url : nil
    }

    private func chooseFile(_ prompt: String) -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.prompt = prompt
        return panel.runModal() == .OK ? panel.url : nil
    }

    /// The personal library plus every available saved project.
    func scanAllProjects() async -> ProjectCatalog {
        await library.scan(projects: projects.filter(\.availability.isAvailable).map(\.project))
    }

    func exportInventory() {
        guard let folder = chooseFolder("Export Here") else { return }
        Task {
            do {
                let urls = try await library.exportInventory(await scanAllProjects(), to: folder)
                NSWorkspace.shared.activateFileViewerSelecting(urls)
            } catch { notification = error.localizedDescription }
        }
    }

    func exportSelectedSkill() {
        guard let skill = skills.first(where: { $0.id == selectedSkillID }), let location = skill.activeLocations.first,
              let folder = chooseFolder("Export Here") else { return }
        Task {
            do {
                let url = try await library.exportSkill(folder: location.folder, to: folder, format: .zip,
                                                        reviewedFingerprint: location.fingerprint)
                NSWorkspace.shared.activateFileViewerSelecting([url])
            } catch { notification = error.localizedDescription }
        }
    }

    func importCollection() {
        guard let file = chooseFile("Review Collection") else { return }
        Task {
            do { planRequest = .imported(try await library.prepareCollectionImport(from: file)) }
            catch { notification = error.localizedDescription }
        }
    }

    func backUpManagedSkills() {
        guard let folder = chooseFolder("Back Up Here") else { return }
        Task {
            do {
                let archive = try await library.backupManagedSkills(to: folder)
                NSWorkspace.shared.activateFileViewerSelecting([archive])
            } catch { notification = error.localizedDescription }
        }
    }

    func restoreBackup() {
        guard let file = chooseFile("Review Backup") else { return }
        Task {
            do { planRequest = .restore(try await library.prepareRestore(from: file)) }
            catch { notification = error.localizedDescription }
        }
    }

    /// Shows what the lockfile will contain, then writes it only after confirmation.
    func writeLockfile(for project: Project) {
        Task {
            let lockfile = await library.generateLockfile(project: project.url)
            let alert = NSAlert()
            alert.messageText = "Write skills-atlas.lock.json?"
            alert.informativeText = "Atlas will write \(lockfile.skills.count) \(lockfile.skills.count == 1 ? "skill" : "skills") to skills-atlas.lock.json in \(project.name). It records each skill’s source and fingerprint so the project can be checked later."
            alert.addButton(withTitle: "Write Lockfile")
            alert.addButton(withTitle: "Cancel")
            guard alert.runModal() == .alertFirstButtonReturn else { return }
            do {
                let url = try await library.writeLockfile(lockfile, project: project.url)
                NSWorkspace.shared.activateFileViewerSelecting([url])
            } catch { notification = error.localizedDescription }
        }
    }

    static func lockfileSummary(_ report: LockfileReport, project: String) -> String {
        if report.items.isEmpty { return "\(project) has no skills-atlas.lock.json, or it lists no skills." }
        var counts: [String: Int] = [:]
        for item in report.items {
            let key = switch item.status {
            case .matches: "match"
            case .missing: "missing"
            case .modified: "changed"
            case .unexpected: "not in the lockfile"
            case .unverified: "unverified"
            }
            counts[key, default: 0] += 1
        }
        let parts = ["match", "changed", "missing", "not in the lockfile", "unverified"].compactMap { key in
            counts[key].map { "\($0) \(key)" }
        }
        let drift = report.items.filter { $0.status != .matches && $0.status != .unverified }.map(\.name)
        return "\(project): " + parts.joined(separator: ", ") + "." + (drift.isEmpty ? "" : "\n\nCheck: " + drift.prefix(10).joined(separator: ", "))
    }

    func verifyLockfile(for project: Project) {
        Task {
            do {
                let report = try await library.verifyLockfile(project: project.url)
                notification = Self.lockfileSummary(report, project: project.name)
            } catch { notification = error.localizedDescription }
        }
    }
}

/// Install plans for collections, imports and restores. Nothing changes until the person runs it.
struct PlanReviewSheet: View {
    @Environment(\.dismiss) private var dismiss
    let request: PlanRequest
    let model: LibraryModel
    @State private var agents: Set<Agent> = [.claude]
    @State private var inProject = false
    @State private var plan: InstallPlan?
    @State private var replacing: Set<String> = []
    @State private var report: PlanReport?
    @State private var working = false

    private var choosesDestination: Bool {
        if case .restore = request { false } else { true }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(plan?.title ?? title).atlasHeading()
            if choosesDestination && report == nil {
                HStack {
                    Menu("\(agents.count) \(agents.count == 1 ? "Agent" : "Agents")") {
                        ForEach(model.relevantAgents.isEmpty ? Agent.allCases : model.relevantAgents) { agent in
                            Toggle(agent.name, isOn: Binding(
                                get: { agents.contains(agent) },
                                set: { on in if on { agents.insert(agent) } else if agents.count > 1 { agents.remove(agent) } }
                            ))
                        }
                    }
                    .fixedSize()
                    Picker("Install In", selection: $inProject) {
                        Text("Personal").tag(false)
                        if let project = model.project { Text(project.lastPathComponent).tag(true) }
                    }
                    .fixedSize()
                }
            }
            if let report {
                reportView(report)
            } else if let plan {
                Text("\(plan.installs.count) to install · \(plan.conflicts.count) conflicts · \(plan.items.count - plan.installs.count - plan.conflicts.count - plan.unavailable.count) already present · \(plan.unavailable.count) unavailable")
                    .font(AtlasFont.caption).foregroundStyle(AtlasColor.muted)
                List(plan.items) { item in itemRow(item) }
                    .frame(minHeight: 260)
            } else {
                ProgressView("Planning…")
            }
            HStack {
                Spacer()
                if report != nil {
                    Button("Done") { finish() }.keyboardShortcut(.defaultAction)
                } else {
                    Button("Cancel", role: .cancel) { cancel() }.keyboardShortcut(.cancelAction)
                    Button(runTitle) { run() }
                        .buttonStyle(AtlasButtonStyle(prominent: true))
                        .disabled(working || plan == nil || (plan?.installs.isEmpty == true && replacing.isEmpty))
                }
            }
            .buttonStyle(AtlasButtonStyle())
        }
        .font(AtlasFont.body)
        .padding(AtlasSpace.sheet)
        .frame(width: 660, height: 540)
        .background(AtlasColor.canvas)
        .task(id: "\(agents.map(\.rawValue).sorted())\(inProject)") { await makePlan() }
    }

    private var title: String {
        switch request {
        case .collection(let collection): "Apply \(collection.name)"
        case .imported(let imported): "Import \(imported.collection.name)"
        case .restore: "Restore from Backup"
        }
    }

    private var runTitle: String {
        let count = (plan?.installs.count ?? 0) + replacing.count
        return count == 0 ? "Nothing to Do" : "Install \(count) \(count == 1 ? "Copy" : "Copies")"
    }

    private func itemRow(_ item: InstallPlan.Item) -> some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 2) {
                Text(item.name).font(AtlasFont.rowTitle)
                Text([item.agent?.name, item.destination.map { ($0.path as NSString).abbreviatingWithTildeInPath }]
                    .compactMap { $0 }.joined(separator: " · "))
                    .font(AtlasFont.metadata).foregroundStyle(AtlasColor.muted).lineLimit(1).truncationMode(.middle)
                ForEach(item.notes, id: \.self) { Text($0).font(AtlasFont.caption).foregroundStyle(AtlasColor.muted) }
            }
            Spacer()
            switch item.action {
            case .install: Text("Install").font(AtlasFont.caption)
            case .alreadyPresent: Text("Already there").font(AtlasFont.caption).foregroundStyle(AtlasColor.muted)
            case .unavailable(let reason): Text(reason).font(AtlasFont.caption).foregroundStyle(AtlasColor.muted).lineLimit(2)
            case .conflict(_, let modified):
                Toggle(modified ? "Replace (edited copy)" : "Replace", isOn: Binding(
                    get: { replacing.contains(item.id) },
                    set: { if $0 { replacing.insert(item.id) } else { replacing.remove(item.id) } }
                ))
                .toggleStyle(.checkbox)
                .help("A different copy is already there. Atlas backs it up before replacing it.")
            }
        }
    }

    private func reportView(_ report: PlanReport) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("\(report.installedCount) installed", systemImage: "checkmark.circle").font(AtlasFont.rowTitle)
            ForEach(Array(report.failures.enumerated()), id: \.offset) { _, failure in
                Label("\(failure.item.name): \(failure.message)", systemImage: "exclamationmark.triangle")
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func makePlan() async {
        guard let catalog = model.catalog else { return }
        let project = inProject ? model.project : nil
        replacing = []
        switch request {
        case .collection(let collection):
            plan = await model.library.planCollection(collection, agents: agents, project: project, catalog: catalog)
        case .imported(let imported):
            plan = await model.library.planCollectionImport(imported, agents: agents, project: project, catalog: catalog)
        case .restore(let restore):
            plan = restore.plan
        }
    }

    private func run() {
        guard let plan else { return }
        working = true
        Task {
            defer { working = false }
            report = await model.library.execute(plan, replacing: replacing)
            if case .imported(let imported) = request {
                do { _ = try await model.library.saveImportedCollection(imported) }
                catch { model.notification = error.localizedDescription }
            }
            await model.reload()
        }
    }

    private func cancel() {
        switch request {
        case .imported(let imported): Task { await model.library.discardImport(imported) }
        case .restore(let restore): Task { await model.library.discardRestore(restore) }
        case .collection: break
        }
        dismiss()
    }

    private func finish() {
        cancel()
    }
}

/// Named sets of skills that can be applied to agents and projects, or shared as a file.
struct CollectionsView: View {
    @Environment(\.dismiss) private var dismiss
    let model: LibraryModel
    @State private var collections: [SkillCollection] = []
    @State private var selection: UUID?
    @State private var newName = ""
    @State private var error: String?

    private var selected: SkillCollection? { collections.first { $0.id == selection } }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Collections").atlasHeading()
            HSplitView {
                VStack(alignment: .leading) {
                    List(collections, selection: $selection) { collection in
                        Text(collection.name).tag(collection.id)
                    }
                    HStack {
                        TextField("New collection", text: $newName).onSubmit(create)
                        Button("Add", action: create).disabled(newName.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                }
                .frame(minWidth: 200, idealWidth: 230, maxWidth: 280)
                detail
                    .padding(.leading, 14)
                    .frame(minWidth: 340, maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
            if let error { Label(error, systemImage: "exclamationmark.triangle") }
            HStack {
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .buttonStyle(AtlasButtonStyle())
        .font(AtlasFont.body)
        .padding(AtlasSpace.sheet)
        .frame(width: 760, height: 520)
        .background(AtlasColor.canvas)
        .task { await load() }
    }

    @ViewBuilder
    private var detail: some View {
        if let collection = selected {
            VStack(alignment: .leading, spacing: 10) {
                Text(collection.name).font(AtlasFont.section)
                if collection.items.isEmpty {
                    Text("Select a skill in the library and choose Add to Collection, or add the selected skill here.")
                        .foregroundStyle(AtlasColor.muted).fixedSize(horizontal: false, vertical: true)
                }
                List(collection.items) { item in
                    HStack {
                        VStack(alignment: .leading) {
                            Text(item.name).font(AtlasFont.rowTitle)
                            Text(item.provenance ?? "Local copy").font(AtlasFont.caption).foregroundStyle(AtlasColor.muted)
                        }
                        Spacer()
                        Button("Remove") { update(collection) { $0.items.removeAll { $0.id == item.id } } }
                    }
                }
                HStack {
                    Button("Add Selected Skill") { addSelected(to: collection) }
                        .disabled(model.selectedSkillID == nil)
                    Button("Apply…") { model.planRequest = .collection(collection); dismiss() }
                        .disabled(collection.items.isEmpty)
                    Menu("Export") {
                        Button("Manifest Only…") { export(collection, bundle: false) }
                        Button("With Skill Files…") { export(collection, bundle: true) }
                    }
                    .fixedSize()
                    Spacer()
                    Button("Delete", role: .destructive) {
                        Task {
                            do { try await model.library.deleteCollection(collection.id); await load() }
                            catch { self.error = error.localizedDescription }
                        }
                    }
                }
            }
        } else {
            Text("Choose or add a collection.").foregroundStyle(AtlasColor.muted)
        }
    }

    private func load() async {
        do { collections = try await model.library.collections() } catch { self.error = error.localizedDescription }
        if selection == nil { selection = collections.first?.id }
    }

    private func create() {
        let name = newName.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { return }
        Task {
            do {
                let created = try await model.library.createCollection(name: name)
                newName = ""
                await load()
                selection = created.id
            } catch { self.error = error.localizedDescription }
        }
    }

    private func addSelected(to collection: SkillCollection) {
        guard let skill = model.skills.first(where: { $0.id == model.selectedSkillID }),
              let location = skill.activeLocations.first else { return }
        let item = SkillCollection.Item(name: skill.manifest.name, provenance: location.provenance,
                                        fingerprint: location.fingerprint, version: location.manifest.version,
                                        sourcePath: location.folder.path)
        update(collection) { if !$0.items.contains(item) { $0.items.append(item) } }
    }

    private func update(_ collection: SkillCollection, _ change: @escaping (inout SkillCollection) -> Void) {
        var next = collection
        change(&next)
        Task {
            do { try await model.library.updateCollection(next); await load() }
            catch { self.error = error.localizedDescription }
        }
    }

    private func export(_ collection: SkillCollection, bundle: Bool) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.prompt = "Export Here"
        guard panel.runModal() == .OK, let folder = panel.url, let catalog = model.catalog else { return }
        Task {
            do {
                let url = try await model.library.exportCollection(collection, to: folder, bundlePackages: bundle, catalog: catalog)
                NSWorkspace.shared.activateFileViewerSelecting([url])
            } catch { self.error = error.localizedDescription }
        }
    }
}

/// Which skills each agent has in the personal library and each saved project.
struct AvailabilityMatrixView: View {
    @Environment(\.dismiss) private var dismiss
    let model: LibraryModel
    @State private var matrix: AvailabilityMatrix?
    @State private var onlyDifferences = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Skills Across Projects").atlasHeading()
                Spacer()
                Toggle("Only Skills That Differ", isOn: $onlyDifferences).toggleStyle(.checkbox)
            }
            if let matrix {
                let rows = matrix.rows.filter { !onlyDifferences || $0.differs }
                ScrollView([.horizontal, .vertical]) {
                    Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 6) {
                        GridRow {
                            Text("Skill").font(AtlasFont.label)
                            ForEach(matrix.scopes, id: \.self) { scope in
                                Text(name(scope)).font(AtlasFont.label).lineLimit(1)
                            }
                        }
                        Divider()
                        ForEach(rows) { row in
                            GridRow {
                                Text(row.name).font(AtlasFont.rowTitle)
                                ForEach(matrix.scopes, id: \.self) { scope in
                                    cell(row, scope: scope, agents: matrix.agents)
                                }
                            }
                        }
                    }
                    .padding(4)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                Text("Each cell lists the agents that have the skill there. ≠ marks a copy that differs from the others.")
                    .font(AtlasFont.caption).foregroundStyle(AtlasColor.muted)
            } else {
                ProgressView("Scanning the library and saved projects…")
            }
            HStack { Spacer(); Button("Done") { dismiss() }.keyboardShortcut(.defaultAction) }
        }
        .buttonStyle(AtlasButtonStyle())
        .font(AtlasFont.body)
        .padding(AtlasSpace.sheet)
        .frame(minWidth: 760, minHeight: 520)
        .background(AtlasColor.canvas)
        .task { matrix = await model.scanAllProjects().availabilityMatrix }
    }

    private func name(_ scope: LibraryScope) -> String {
        switch scope {
        case .personal: return "Personal"
        case .project(let id, let subpath):
            let project = model.projects.first { $0.id == id }?.project.name ?? "Project"
            return subpath.isEmpty ? project : "\(project)/\(subpath)"
        }
    }

    private func cell(_ row: AvailabilityMatrix.Row, scope: LibraryScope, agents: [Agent]) -> some View {
        let present = agents.filter { row.cell(agent: $0, scope: scope)?.isPresent == true }
        let outlier = agents.contains { row.isOutlier(agent: $0, scope: scope) }
        return HStack(spacing: 4) {
            if present.isEmpty {
                Text("–").foregroundStyle(AtlasColor.muted)
            } else {
                AgentStrip(agents: present, limit: 3)
                if outlier { Text("≠").font(AtlasFont.label).help("This copy differs from the others") }
            }
        }
        .help(present.map(\.name).joined(separator: ", "))
    }
}
