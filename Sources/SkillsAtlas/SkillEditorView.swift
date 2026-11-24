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
    @State private var conflict = false

    init(request: EditorRequest, model: LibraryModel) {
        self.request = request
        self.model = model
        _document = State(initialValue: request.document)
    }

    private var problems: [ManifestProblem] {
        model.library.validate(text: document.text, folderName: request.location.folder.lastPathComponent)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Edit \(request.location.manifest.name)").font(AtlasFont.section)
                    Text((document.file.path as NSString).abbreviatingWithTildeInPath)
                        .font(AtlasFont.metadata).foregroundStyle(AtlasColor.muted)
                }
                Spacer()
                Picker("View", selection: $showPreview) {
                    Text("Source").tag(false)
                    Text("Preview").tag(true)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
            }
            .padding(16)
            AtlasDivider()

            Group {
                if showPreview {
                    ScrollView {
                        MarkdownDocument(source: Self.body(of: document.text))
                            .padding(20)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                } else {
                    TextEditor(text: $document.text)
                        .font(AtlasFont.code)
                        .scrollContentBackground(.hidden)
                        .padding(8)
                        .accessibilityLabel("SKILL.md source")
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(AtlasColor.canvas)

            AtlasDivider()
            VStack(alignment: .leading, spacing: 6) {
                if problems.isEmpty {
                    Label("The frontmatter is valid.", systemImage: "checkmark.circle")
                        .foregroundStyle(AtlasColor.muted)
                }
                ForEach(problems, id: \.self) { problem in
                    Label(problem.line.map { "Line \($0): \(problem.message)" } ?? problem.message,
                          systemImage: "exclamationmark.triangle")
                }
                if let error {
                    Label(error, systemImage: "exclamationmark.octagon")
                }
            }
            .font(AtlasFont.caption)
            .padding(.horizontal, 16)
            .padding(.top, 10)

            HStack {
                Button("Revert") { document.text = document.baseline }
                    .disabled(!document.hasChanges || saving)
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Save") { Task { await save(overwrite: false) } }
                    .keyboardShortcut("s")
                    .buttonStyle(AtlasButtonStyle(prominent: true))
                    .disabled(!document.hasChanges || saving)
            }
            .buttonStyle(AtlasButtonStyle())
            .padding(16)
        }
        .font(AtlasFont.body)
        .foregroundStyle(AtlasColor.ink)
        .frame(minWidth: 720, minHeight: 560)
        .background(AtlasColor.canvas)
        .interactiveDismissDisabled(document.hasChanges)
        .alert("SKILL.md Changed on Disk", isPresented: $conflict) {
            Button("Keep Editing", role: .cancel) {}
            Button("Overwrite", role: .destructive) { Task { await save(overwrite: true) } }
        } message: {
            Text("Another app changed this file after you opened it. Overwrite replaces those changes with yours.")
        }
    }

    private func save(overwrite: Bool) async {
        saving = true
        defer { saving = false }
        do {
            document = try await model.library.save(document, overwriteExternalChanges: overwrite)
            error = nil
            await model.reload()
            dismiss()
        } catch let failure as AtlasError where !overwrite && failure.errorDescription?.contains("changed on disk") == true {
            conflict = true
        } catch {
            self.error = error.localizedDescription
        }
    }

    /// The Markdown after the frontmatter, for the preview.
    static func body(of text: String) -> String {
        let lines = text.components(separatedBy: "\n")
        guard lines.first?.trimmingCharacters(in: .whitespaces) == "---",
              let end = lines.dropFirst().firstIndex(where: { $0.trimmingCharacters(in: .whitespaces) == "---" })
        else { return text }
        return lines[(end + 1)...].joined(separator: "\n")
    }
}

/// Creates a new skill from a template.
struct NewSkillSheet: View {
    @Environment(\.dismiss) private var dismiss
    let model: LibraryModel
    @State private var name = ""
    @State private var summary = ""
    @State private var templateID = SkillTemplate.all[0].id
    @State private var agent: Agent = .claude
    @State private var inProject = false
    @State private var error: String?
    @State private var working = false

    private var nameIsValid: Bool { name.wholeMatch(of: /[a-z0-9]+(-[a-z0-9]+)*/) != nil && name.count <= 64 }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("New Skill").font(AtlasFont.heading).accessibilityAddTraits(.isHeader)
            Form {
                TextField("Name", text: $name, prompt: Text("lowercase-with-hyphens"))
                TextField("Description", text: $summary, prompt: Text("What it does and when to use it"), axis: .vertical)
                    .lineLimit(2...4)
                Picker("Template", selection: $templateID) {
                    ForEach(SkillTemplate.all) { Text($0.title).tag($0.id) }
                }
                Picker("Agent", selection: $agent) {
                    ForEach(model.relevantAgents.isEmpty ? Agent.allCases : model.relevantAgents) { agent in
                        AgentLabel(agent: agent, inMenu: true).tag(agent)
                    }
                }
                Picker("Install In", selection: $inProject) {
                    Text("Personal").tag(false)
                    if let project = model.project { Text(project.lastPathComponent).tag(true) }
                }
            }
            .formStyle(.grouped)
            if !name.isEmpty && !nameIsValid {
                Text("Use up to 64 lowercase letters, numbers, and single hyphens.").font(AtlasFont.caption)
            }
            if let error { Label(error, systemImage: "exclamationmark.triangle") }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Create and Edit") { Task { await create() } }
                    .buttonStyle(AtlasButtonStyle(prominent: true))
                    .keyboardShortcut(.defaultAction)
                    .disabled(!nameIsValid || summary.trimmingCharacters(in: .whitespaces).isEmpty || working)
            }
            .buttonStyle(AtlasButtonStyle())
        }
        .font(AtlasFont.body)
        .padding(22)
        .frame(width: 480)
        .background(AtlasColor.canvas)
    }

    private func create() async {
        guard let template = SkillTemplate.all.first(where: { $0.id == templateID }) else { return }
        working = true
        defer { working = false }
        do {
            let folder = try await model.library.create(
                name: name, description: summary.trimmingCharacters(in: .whitespacesAndNewlines),
                template: template, agent: agent, project: inProject ? model.project : nil
            )
            await model.reload()
            dismiss()
            if let location = model.skills.flatMap(\.locations).first(where: { $0.folder.standardizedFileURL.path == folder.standardizedFileURL.path }) {
                model.installedSkillID = model.skills.first { $0.locations.contains { $0.id == location.id } }?.id
                model.edit(location)
            }
        } catch {
            self.error = error.localizedDescription
        }
    }
}
