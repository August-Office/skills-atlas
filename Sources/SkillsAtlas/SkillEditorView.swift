import AppKit
import AtlasCore
import SwiftUI

/// Edits a SKILL.md in place with live validation and a rendered preview.
struct SkillEditorView: View {
    @Environment(\.dismiss) private var dismiss
    let request: EditorRequest
    let model: LibraryModel
    @State private var document: EditableSkill
    @State private var showPreview = false
    @State private var saving = false
    @State private var error: String?
    @State private var alert: EditorAlert?
    @State private var problems: [ManifestProblem]?

    init(request: EditorRequest, model: LibraryModel) {
        self.request = request
        self.model = model
        _document = State(initialValue: request.document)
    }

    private enum EditorAlert {
        case close, revert, overwrite

        var title: String {
            switch self {
            case .close: "Discard Unsaved Changes?"
            case .revert: "Revert Unsaved Changes?"
            case .overwrite: "SKILL.md Changed on Disk"
            }
        }

        var button: String {
            switch self {
            case .close: "Discard Changes"
            case .revert: "Revert"
            case .overwrite: "Overwrite"
            }
        }

        var message: String {
            switch self {
            case .close: "Your edits to SKILL.md will be lost."
            case .revert: "The editor will return to the version you opened."
            case .overwrite: "Another app changed this file while you were editing. Overwrite replaces its changes with yours."
            }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Edit \(request.name)").font(AtlasFont.section)
                        .accessibilityAddTraits(.isHeader)
                    Text(abbreviatedPath(document.file))
                        .font(AtlasFont.mono).foregroundStyle(AtlasColor.muted)
                }
                Spacer()
                AtlasSegmentedControl(title: "View", options: [false, true], selection: $showPreview) {
                    $0 ? "Preview" : "Source"
                }
            }
            .padding(AtlasSpace.l)
            AtlasDivider()

            Group {
                if showPreview {
                    ScrollView {
                        MarkdownDocument(source: SkillInstructions.markdownBody(in: document.text))
                            .padding(20)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                } else {
                    TextEditor(text: $document.text)
                        .font(AtlasFont.code)
                        .scrollContentBackground(.hidden)
                        .padding(AtlasSpace.s)
                        .accessibilityLabel("SKILL.md source")
                        .disabled(saving)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(AtlasColor.canvas)

            AtlasDivider()
            VStack(alignment: .leading, spacing: 6) {
                if let problems, problems.isEmpty {
                    Label("The frontmatter is valid.", systemImage: "checkmark.circle")
                        .foregroundStyle(AtlasColor.muted)
                }
                ForEach(problems ?? [], id: \.self) { problem in
                    Label(problem.line.map { "Line \($0): \(problem.message)" } ?? problem.message,
                          systemImage: "exclamationmark.triangle")
                }
                if let error {
                    Label(error, systemImage: "exclamationmark.octagon")
                }
            }
            .font(AtlasFont.caption)
            .padding(.horizontal, AtlasSpace.l)
            .padding(.top, 10)

            HStack {
                Button("Revert…") { alert = .revert }
                    .help("Go back to the version you opened")
                    .disabled(!document.hasChanges || saving)
                Spacer()
                if saving { AtlasProgress("Saving") }
                Button("Cancel", role: .cancel) {
                    if document.hasChanges { alert = .close } else { dismiss() }
                }
                .keyboardShortcut(.cancelAction)
                .disabled(saving)
                Button("Save") { Task { await save(overwrite: false) } }
                    .keyboardShortcut("s")
                    .buttonStyle(AtlasButtonStyle(prominent: true))
                    .disabled(!document.hasChanges || saving)
            }
            .buttonStyle(AtlasButtonStyle())
            .padding(AtlasSpace.l)
        }
        .font(AtlasFont.body)
        .foregroundStyle(AtlasColor.ink)
        .frame(minWidth: 720, minHeight: 560)
        .background(AtlasColor.canvas)
        .interactiveDismissDisabled(document.hasChanges || saving)
        .task(id: document.text) {
            let source = document.text
            let folderName = request.file.deletingLastPathComponent().lastPathComponent
            if document.hasChanges {
                do { try await Task.sleep(for: .milliseconds(180)) } catch { return }
            }
            let result = await Self.validate(source, folderName: folderName, library: model.library)
            guard !Task.isCancelled else { return }
            problems = result
        }
        .alert(alert?.title ?? "", isPresented: Binding(
            get: { alert != nil },
            set: { if !$0 { alert = nil } }
        ), presenting: alert) { action in
            Button("Keep Editing", role: .cancel) {}
            Button(action.button, role: .destructive) {
                switch action {
                case .close: dismiss()
                case .revert:
                    document.text = document.baseline
                    error = nil
                case .overwrite: Task { await save(overwrite: true) }
                }
            }
        } message: { action in
            Text(action.message)
        }
    }

    private func save(overwrite: Bool) async {
        guard !saving, document.hasChanges else { return }
        saving = true
        defer { saving = false }
        do {
            document = try await model.library.save(document, overwriteExternalChanges: overwrite)
            error = nil
            await model.reload()
            dismiss()
        } catch let failure as AtlasError where !overwrite && failure.errorDescription?.contains("changed on disk") == true {
            alert = .overwrite
        } catch {
            self.error = error.localizedDescription
        }
    }

    private nonisolated static func validate(_ source: String, folderName: String, library: Library) async -> [ManifestProblem] {
        library.validate(text: source, folderName: folderName)
    }
}

/// Creates a new skill from a template.
struct NewSkillSheet: View {
    @Environment(\.dismiss) private var dismiss
    let model: LibraryModel
    @State private var name = ""
    @State private var summary = ""
    @State private var templateID = SkillTemplate.all[0].id
    @State private var agent: Agent
    @State private var inProject = false
    @State private var error: String?
    @State private var working = false

    init(model: LibraryModel) {
        self.model = model
        let agents = model.relevantAgents
        _agent = State(initialValue: agents.contains(.claude) ? .claude : agents.first ?? .claude)
    }

    private var availableAgents: [Agent] {
        model.relevantAgents.isEmpty ? Agent.allCases : model.relevantAgents
    }

    private var trimmedSummary: String { summary.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var nameIsValid: Bool { isInstallableSkillName(name) }
    private var summaryIsTooLong: Bool { trimmedSummary.count > ManifestValidator.maxDescriptionLength }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("New Skill").atlasHeading().accessibilityAddTraits(.isHeader)
            Form {
                TextField("Name", text: $name, prompt: Text("lowercase-with-hyphens"))
                TextField("Description", text: $summary, prompt: Text("What it does and when to use it"), axis: .vertical)
                    .lineLimit(2...4)
                Picker("Template", selection: $templateID) {
                    ForEach(SkillTemplate.all) { Text($0.title).tag($0.id) }
                }
                Picker("Agent", selection: $agent) {
                    ForEach(availableAgents) { agent in
                        AgentLabel(agent: agent, inMenu: true).tag(agent)
                    }
                }
                Picker("Install In", selection: $inProject) {
                    Text("Personal").tag(false)
                    if let project = model.project { Text(project.lastPathComponent).tag(true) }
                }
            }
            .formStyle(.grouped)
            .disabled(working)
            if !name.isEmpty && !nameIsValid {
                Text("Use up to 64 lowercase letters, numbers, and single hyphens.").font(AtlasFont.caption)
            }
            if summaryIsTooLong {
                Text("Keep the description to 1,024 characters or fewer.").font(AtlasFont.caption)
            }
            if let error { Label(error, systemImage: "exclamationmark.triangle") }
            HStack {
                if working { AtlasProgress("Creating") }
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .disabled(working)
                Button("Create and Edit") { Task { await create() } }
                    .buttonStyle(AtlasButtonStyle(prominent: true))
                    .keyboardShortcut(.defaultAction)
                    .disabled(!nameIsValid || trimmedSummary.isEmpty || summaryIsTooLong || working)
            }
            .buttonStyle(AtlasButtonStyle())
        }
        .font(AtlasFont.body)
        .padding(AtlasSpace.sheet)
        .frame(width: 480)
        .background(AtlasColor.canvas)
        .interactiveDismissDisabled(working)
        .onChange(of: availableAgents, initial: true) { _, agents in
            if !agents.contains(agent), let first = agents.first { agent = first }
        }
    }

    private func create() async {
        guard !working, let template = SkillTemplate.all.first(where: { $0.id == templateID }) else { return }
        working = true
        defer { working = false }
        do {
            let folder = try await model.library.create(
                name: name, description: trimmedSummary,
                template: template, agent: agent, project: inProject ? model.project : nil
            )
            await model.reload()
            let path = folder.standardizedFileURL.path
            model.installedSkillID = model.skills.first { skill in
                skill.locations.contains { $0.folder.standardizedFileURL.path == path }
            }?.id
            // A file-watcher scan may still be publishing the new skill. We already know its file.
            let file = folder.appending(path: "SKILL.md")
            model.afterSheet = { [model, name] in model.edit(file: file, name: name) }
            dismiss()
        } catch {
            self.error = error.localizedDescription
        }
    }
}
