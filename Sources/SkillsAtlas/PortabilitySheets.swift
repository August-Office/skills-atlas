import AppKit
import AtlasCore
import SwiftUI

// MARK: - Export Skill

struct ExportSkillSheet: View {
    @Environment(\.dismiss) private var dismiss
    let skill: Skill
    let model: LibraryModel
    @State private var copyID: String
    @State private var zip = true
    @State private var error: String?
    @State private var working = false

    init(skill: Skill, model: LibraryModel) {
        self.skill = skill
        self.model = model
        _copyID = State(initialValue: SkillCopyPicker.defaultCopy(skill)?.id ?? "")
    }

    private var location: SkillLocation? { skill.activeLocations.first { $0.id == copyID } }

    var body: some View {
        PortabilitySheetFrame(title: "Export Skill", subtitle: skill.displayName, width: 520) {
            Form {
                SkillCopyPicker(skill: skill, selection: $copyID)
                Picker("Format", selection: $zip) {
                    Text("Zip Archive").tag(true)
                    Text("Folder").tag(false)
                }
                .pickerStyle(.segmented)
            }
            .formStyle(.columns)
            Text("Atlas copies every file except .git and .DS_Store. Nothing is uploaded.")
                .font(AtlasFont.caption)
                .foregroundStyle(AtlasColor.muted)
            if let error { ErrorLine(message: error) }
        } buttons: {
            Spacer()
            Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
            Button("Export…") { export() }
                .buttonStyle(AtlasButtonStyle(prominent: true))
                .keyboardShortcut(.defaultAction)
                .disabled(location == nil || working)
        }
    }

    private func export() {
        guard let location, let folder = model.chooseFolder("Export Here", message: "Choose where to save \(skill.manifest.name).")
        else { return }
        working = true
        Task {
            do {
                let url = try await model.library.exportSkill(folder: location.folder, to: folder, format: zip ? .zip : .folder,
                                                              reviewedFingerprint: location.fingerprint)
                NSWorkspace.shared.activateFileViewerSelecting([url])
                dismiss()
            } catch { self.error = error.localizedDescription }
            working = false
        }
    }
}

// MARK: - Copy to Project

struct CopyToProjectSheet: View {
    @Environment(\.dismiss) private var dismiss
    let skill: Skill
    let model: LibraryModel
    @State private var copyID: String
    @State private var projectID: UUID?
    @State private var agent: Agent = .claude
    @State private var destination: URL?
    @State private var conflict: SkillConflictError?
    @State private var outcome: CopyOutcome?
    @State private var error: String?
    @State private var working = false

    init(skill: Skill, model: LibraryModel) {
        self.skill = skill
        self.model = model
        _copyID = State(initialValue: SkillCopyPicker.defaultCopy(skill)?.id ?? "")
        let projects = model.availableProjects
        _projectID = State(initialValue: projects.first { $0.id == model.activeProjectID }?.id ?? projects.first?.id)
        let agents = model.relevantAgents
        _agent = State(initialValue: agents.contains(.claude) ? .claude : (agents.first ?? .claude))
    }

    private var location: SkillLocation? { skill.activeLocations.first { $0.id == copyID } }
    private var project: Project? { model.availableProjects.first { $0.id == projectID } }

    var body: some View {
        PortabilitySheetFrame(title: "Copy to Project", subtitle: skill.displayName) {
            if model.availableProjects.isEmpty {
                Text("Add a project in the sidebar first.").foregroundStyle(AtlasColor.muted)
            } else if let outcome {
                result(outcome)
            } else {
                Form {
                    SkillCopyPicker(skill: skill, selection: $copyID)
                    Picker("Project", selection: $projectID) {
                        ForEach(model.availableProjects) { Text($0.name).tag(UUID?.some($0.id)) }
                    }
                    Picker("Agent", selection: $agent) {
                        ForEach(model.relevantAgents.isEmpty ? Agent.allCases : model.relevantAgents) { Text($0.name).tag($0) }
                    }
                }
                .formStyle(.columns)
                .disabled(working)
                if let destination {
                    LabeledPath(label: "Copies to", url: destination)
                }
                if let conflict {
                    WarningBox(
                        title: "A Different Copy Is Already There",
                        message: "Replacing it backs up the existing copy first. Fingerprint there: \(shortFingerprint(conflict.existingFingerprint)). This copy: \(shortFingerprint(conflict.incomingFingerprint))."
                    )
                }
                if let error { ErrorLine(message: error) }
            }
        } buttons: {
            Spacer()
            if outcome != nil {
                if let url = outcome?.destination {
                    Button("Reveal in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                }
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
                    .buttonStyle(AtlasButtonStyle(prominent: true))
            } else {
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(conflict == nil ? "Copy" : "Replace") { copy(replace: conflict != nil) }
                    .buttonStyle(AtlasButtonStyle(prominent: true))
                    .keyboardShortcut(.defaultAction)
                    .disabled(location == nil || project == nil || working)
            }
        }
        .task(id: "\(projectID?.uuidString ?? "")\(agent.rawValue)\(copyID)") {
            conflict = nil
            error = nil
            guard let project, let location else { destination = nil; return }
            destination = await model.library.destination(for: location.manifest.name, agent: agent, project: project.url)
        }
    }

    private func result(_ outcome: CopyOutcome) -> some View {
        let message = switch outcome {
        case .installed: "Copied into \(project?.name ?? "the project")."
        case .alreadyPresent: "An identical copy was already there. Nothing changed."
        case .replaced(_, let backup): "Replaced the existing copy. The earlier copy is saved at \(abbreviatedPath(backup))."
        }
        return VStack(alignment: .leading, spacing: 10) {
            Label(message, systemImage: "checkmark.circle").fixedSize(horizontal: false, vertical: true)
            LabeledPath(label: "Location", url: outcome.destination)
        }
    }

    private func copy(replace: Bool) {
        guard let location, let project else { return }
        working = true
        error = nil
        Task {
            do {
                outcome = try await model.library.copySkill(location, to: agent, project: project.url, replaceExisting: replace)
                conflict = nil
                await model.reload()
            } catch let found as SkillConflictError {
                conflict = found
            } catch {
                self.error = error.localizedDescription
            }
            working = false
        }
    }
}

// MARK: - Add to Collection

struct AddToCollectionSheet: View {
    @Environment(\.dismiss) private var dismiss
    let skill: Skill
    let model: LibraryModel
    @State private var copyID: String
    @State private var collections: [SkillCollection] = []
    @State private var newName = ""
    @State private var error: String?

    init(skill: Skill, model: LibraryModel) {
        self.skill = skill
        self.model = model
        _copyID = State(initialValue: SkillCopyPicker.defaultCopy(skill)?.id ?? "")
    }

    private var location: SkillLocation? { skill.activeLocations.first { $0.id == copyID } }

    var body: some View {
        PortabilitySheetFrame(title: "Add to Collection", subtitle: skill.displayName, width: 480) {
            if skill.hasDifferentPackages {
                Form { SkillCopyPicker(skill: skill, selection: $copyID) }.formStyle(.columns)
            }
            AtlasCard {
                if collections.isEmpty {
                    Text("No collections yet. Name one below.")
                        .foregroundStyle(AtlasColor.muted)
                        .padding(AtlasSpace.l)
                        .frame(maxWidth: .infinity)
                } else {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 0) {
                            ForEach(Array(collections.enumerated()), id: \.element.id) { index, collection in
                                if index > 0 { AtlasDivider() }
                                Toggle(isOn: Binding(get: { contains(collection) }, set: { set(collection, included: $0) })) {
                                    HStack {
                                        Text(collection.name)
                                        Spacer()
                                        Text("\(collection.items.count)").font(AtlasFont.caption).monospacedDigit()
                                            .foregroundStyle(AtlasColor.muted)
                                    }
                                }
                                .toggleStyle(.checkbox)
                                .padding(.horizontal, AtlasSpace.m)
                                .padding(.vertical, AtlasSpace.s)
                            }
                        }
                    }
                    .frame(maxHeight: 220)
                }
            }
            HStack(spacing: 8) {
                TextField("New Collection", text: $newName)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(create)
                Button("Create and Add", action: create)
                    .buttonStyle(AtlasButtonStyle())
                    .disabled(newName.trimmingCharacters(in: .whitespaces).isEmpty || location == nil)
            }
            if let error { ErrorLine(message: error) }
        } buttons: {
            Button("Manage Collections…") {
                model.afterSheet = { [model] in model.showingCollections = true }
                dismiss()
            }
            Spacer()
            Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
                .buttonStyle(AtlasButtonStyle(prominent: true))
        }
        .task { await load() }
    }

    private func contains(_ collection: SkillCollection) -> Bool {
        collection.items.contains { $0.name.lowercased() == skill.manifest.name.lowercased() }
    }

    private func load() async {
        do { collections = try await model.library.collections() } catch { self.error = error.localizedDescription }
    }

    private func set(_ collection: SkillCollection, included: Bool) {
        guard let location else { return }
        var next = collection
        if included {
            next.items.append(SkillCollection.Item(location))
        } else {
            next.items.removeAll { $0.name.lowercased() == skill.manifest.name.lowercased() }
        }
        Task {
            do { try await model.library.updateCollection(next) } catch { self.error = error.localizedDescription }
            await load()
        }
    }

    private func create() {
        let name = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, let location else { return }
        Task {
            do {
                try await model.library.createCollection(name: name, items: [SkillCollection.Item(location)])
                newName = ""
            } catch { self.error = error.localizedDescription }
            await load()
        }
    }
}

// MARK: - Lockfile

struct WriteLockfileSheet: View {
    @Environment(\.dismiss) private var dismiss
    let project: Project
    let lockfile: ProjectLockfile
    let existing: ProjectLockfile?
    let model: LibraryModel
    @State private var error: String?
    @State private var working = false

    private var unchanged: Bool { existing == lockfile }

    var body: some View {
        PortabilitySheetFrame(title: "Write Lockfile", subtitle: "\(project.name) · \(ProjectLockfile.fileName)", width: 640) {
            Text(summary).fixedSize(horizontal: false, vertical: true)
            if lockfile.skills.isEmpty {
                Text("This project has no skills yet. The lockfile will list none.")
                    .foregroundStyle(AtlasColor.muted)
            } else {
                AtlasCard {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 0) {
                            ForEach(Array(lockfile.skills.enumerated()), id: \.offset) { index, entry in
                                if index > 0 { AtlasDivider() }
                                LockfileEntryRow(entry: entry)
                            }
                        }
                    }
                    .frame(maxHeight: 300)
                }
            }
            Text("Commit the file with the project so teammates can check their copies match. It has no timestamps, so it changes only when the skills change.")
                .font(AtlasFont.caption)
                .foregroundStyle(AtlasColor.muted)
                .fixedSize(horizontal: false, vertical: true)
            if let error { ErrorLine(message: error) }
        } buttons: {
            Spacer()
            Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
            Button(existing == nil ? "Write Lockfile" : "Replace Lockfile") { write() }
                .buttonStyle(AtlasButtonStyle(prominent: true))
                .keyboardShortcut(.defaultAction)
                .disabled(working || unchanged)
        }
    }

    private var summary: String {
        let count = "\(lockfile.skills.count) \(lockfile.skills.count == 1 ? "skill" : "skills")"
        guard let existing else { return "Atlas will create \(ProjectLockfile.fileName) in the project folder, listing \(count)." }
        if unchanged { return "The project’s lockfile already matches. Nothing to write." }
        return "Atlas will replace the existing lockfile, which lists \(existing.skills.count), with one listing \(count)."
    }

    private func write() {
        working = true
        Task {
            do {
                let url = try await model.library.writeLockfile(lockfile, project: project.url)
                NSWorkspace.shared.activateFileViewerSelecting([url])
                dismiss()
            } catch { self.error = error.localizedDescription }
            working = false
        }
    }
}

private struct LockfileEntryRow: View {
    let entry: ProjectLockfile.Entry

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(entry.name).font(AtlasFont.rowTitle)
                Text(entry.path).font(AtlasFont.mono).foregroundStyle(AtlasColor.muted)
                    .lineLimit(1).truncationMode(.middle)
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 2) {
                Text(entry.source ?? "Local").font(AtlasFont.caption).foregroundStyle(AtlasColor.muted).lineLimit(1)
                Text(shortFingerprint(entry.fingerprint)).font(AtlasFont.metadata).foregroundStyle(AtlasColor.muted)
                    .help(entry.fingerprint ?? "No fingerprint")
            }
        }
        .padding(.horizontal, AtlasSpace.m)
        .padding(.vertical, AtlasSpace.s)
    }
}

struct LockfileReportSheet: View {
    @Environment(\.dismiss) private var dismiss
    let project: Project
    let report: LockfileReport
    let hasLockfile: Bool
    let model: LibraryModel

    private enum Group: String, CaseIterable {
        case modified = "Changed", missing = "Missing", unexpected = "Not in Lockfile", unverified = "Unverified", matches = "Matches"

        var icon: String {
            switch self {
            case .modified: "pencil.circle"
            case .missing: "questionmark.circle"
            case .unexpected: "plus.circle"
            case .unverified: "circle.dashed"
            case .matches: "checkmark.circle"
            }
        }

        var detail: String {
            switch self {
            case .modified: "The files differ from the locked fingerprint."
            case .missing: "Listed in the lockfile but not in the project."
            case .unexpected: "In the project but not in the lockfile."
            case .unverified: "Listed without a fingerprint, so only the folder was checked."
            case .matches: "Identical to the lockfile."
            }
        }

        func contains(_ status: LockfileReport.Status) -> Bool {
            switch (self, status) {
            case (.modified, .modified), (.missing, .missing), (.unexpected, .unexpected),
                 (.unverified, .unverified), (.matches, .matches): true
            default: false
            }
        }
    }

    var body: some View {
        PortabilitySheetFrame(title: "Lockfile Check", subtitle: project.name, width: 640) {
            if !hasLockfile && report.skillsCLI.isEmpty {
                ContentUnavailableView {
                    Label("No Lockfile", systemImage: "lock.open")
                } description: {
                    Text("\(project.name) has no \(ProjectLockfile.fileName). Write one to record which skills the project expects.")
                }
                .frame(minHeight: 200)
            } else {
                Label(headline, systemImage: report.hasDrift ? "exclamationmark.triangle" : "checkmark.seal")
                    .font(AtlasFont.section)
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        ForEach(Group.allCases, id: \.self) { group in
                            let items = report.items.filter { group.contains($0.status) }
                            if !items.isEmpty {
                                PlanGroup(title: group.rawValue, detail: group.detail, items: items) { item in
                                    row(item, icon: group.icon)
                                }
                            }
                        }
                        if !report.skillsCLI.isEmpty {
                            PlanGroup(title: "Skills CLI", detail: "From skills-lock.json. Atlas checks these exist but never edits the file.",
                                      items: report.skillsCLI) { item in
                                HStack(alignment: .firstTextBaseline) {
                                    Image(systemName: item.present ? "checkmark.circle" : "questionmark.circle")
                                        .foregroundStyle(AtlasColor.muted).accessibilityHidden(true)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(item.name).font(AtlasFont.rowTitle)
                                        if !item.source.isEmpty {
                                            Text(item.source).font(AtlasFont.caption).foregroundStyle(AtlasColor.muted)
                                        }
                                    }
                                    Spacer()
                                    Text(item.present ? "Present" : "Missing").font(AtlasFont.caption).foregroundStyle(AtlasColor.muted)
                                }
                                .padding(.horizontal, AtlasSpace.m)
                                .padding(.vertical, AtlasSpace.s)
                            }
                        }
                    }
                }
                .frame(maxHeight: 360)
            }
        } buttons: {
            Button(hasLockfile ? "Update Lockfile…" : "Write Lockfile…") {
                dismiss()
                model.writeLockfile(for: project)
            }
            Spacer()
            Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
                .buttonStyle(AtlasButtonStyle(prominent: true))
        }
    }

    private var headline: String {
        let drift = report.items.filter { $0.status != .matches && $0.status != .unverified }.count
            + report.skillsCLI.filter { !$0.present }.count
        if drift == 0 { return "Matches the lockfile" }
        return "\(drift) \(drift == 1 ? "difference" : "differences")"
    }

    private func row(_ item: LockfileReport.Item, icon: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: icon).foregroundStyle(AtlasColor.muted).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(item.name).font(AtlasFont.rowTitle)
                Text(item.path).font(AtlasFont.mono).foregroundStyle(AtlasColor.muted)
                    .lineLimit(1).truncationMode(.middle)
            }
            Spacer()
            if case .modified(let actual) = item.status {
                Text(shortFingerprint(actual)).font(AtlasFont.metadata).foregroundStyle(AtlasColor.muted)
                    .help("Fingerprint now: \(actual ?? "none")")
            }
        }
        .padding(.horizontal, AtlasSpace.m)
        .padding(.vertical, AtlasSpace.s)
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Shared pieces

struct ErrorLine: View {
    let message: String

    var body: some View {
        Label(message, systemImage: "exclamationmark.triangle")
            .font(AtlasFont.caption)
            .fixedSize(horizontal: false, vertical: true)
            .copyable(message)
    }
}

struct WarningBox: View {
    let title: String
    let message: String

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.triangle").accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(AtlasFont.rowTitle)
                Text(message).font(AtlasFont.caption).foregroundStyle(AtlasColor.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(AtlasSpace.m)
        .background(AtlasColor.inset, in: RoundedRectangle(cornerRadius: AtlasRadius.row, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: AtlasRadius.row, style: .continuous).strokeBorder(AtlasColor.border))
        .accessibilityElement(children: .combine)
    }
}

struct LabeledPath: View {
    let label: String
    let url: URL

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label).font(AtlasFont.caption).foregroundStyle(AtlasColor.muted)
            Text(abbreviatedPath(url))
                .font(AtlasFont.metadata)
                .lineLimit(1)
                .truncationMode(.middle)
                .copyable(url.path)
                .help(url.path)
        }
    }
}

// MARK: - Atlas Check workflow

/// Previews the GitHub Actions workflow that runs Atlas's checks on a project's pull requests.
struct CheckWorkflowSheet: View {
    @Environment(\.dismiss) private var dismiss
    let project: Project
    let existing: Bool
    @State private var failOn = "critical"
    @State private var error: String?

    /// The release commit build-app.sh records for a tagged build. Dev builds have none.
    private static let releaseCommit = (Bundle.main.infoDictionary?["AtlasReleaseCommit"] as? String)
        .flatMap(CheckWorkflow.validCommit)

    private var workflow: CheckWorkflow {
        CheckWorkflow(version: BundledCLI.appVersion, failOn: failOn, commit: Self.releaseCommit)
    }

    private var pinCaption: String {
        if let commit = workflow.commit {
            return "It runs on a macOS runner and uses \(CheckWorkflow.actionRepository) at the v\(workflow.version) release commit (\(commit.prefix(12))…), so the code can’t change under it. Commit the file to turn it on."
        }
        return "This build doesn’t know its release commit, so the workflow uses the v\(workflow.version) tag. Pin it to a commit before relying on it. It runs on a macOS runner; commit the file to turn it on."
    }

    var body: some View {
        PortabilitySheetFrame(title: "Add Atlas Check Workflow", subtitle: "\(project.name) · \(CheckWorkflow.relativePath)", width: 640) {
            Text(existing
                 ? "This project already has \(CheckWorkflow.relativePath). Atlas won’t replace it; copy the text below if you want to compare."
                 : "On each pull request that changes a skill, GitHub runs Atlas’s security and format checks and marks findings on the diff.")
                .fixedSize(horizontal: false, vertical: true)
            Picker("Fail the Check On", selection: $failOn) {
                Text("Critical Findings").tag("critical")
                Text("Warnings or Worse").tag("warning")
            }
            .pickerStyle(.segmented)
            AtlasCard {
                ScrollView {
                    Text(workflow.text)
                        .font(AtlasFont.mono)
                        .textSelection(.enabled)
                        .padding(AtlasSpace.s)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 280)
            }
            Text(pinCaption)
                .font(AtlasFont.caption)
                .foregroundStyle(AtlasColor.muted)
                .fixedSize(horizontal: false, vertical: true)
            if let error { ErrorLine(message: error) }
        } buttons: {
            Button("Copy") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(workflow.text, forType: .string)
            }
            Spacer()
            Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
            Button("Add Workflow") {
                do {
                    let url = try workflow.write(to: project.url)
                    NSWorkspace.shared.activateFileViewerSelecting([url])
                    dismiss()
                } catch {
                    self.error = error.localizedDescription
                }
            }
            .buttonStyle(AtlasButtonStyle(prominent: true))
            .keyboardShortcut(.defaultAction)
            .disabled(existing)
        }
    }
}
