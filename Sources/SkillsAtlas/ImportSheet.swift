import AtlasCore
import SwiftUI

struct ImportSheet: View {
    @Environment(\.dismiss) private var dismiss
    let request: ImportRequest
    let model: LibraryModel
    @State private var agent: Agent = .codex
    @State private var inProject = false
    @State private var installing = false
    @State private var error: String?
    @State private var destination: URL?

    private var project: URL? { inProject ? model.project : nil }
    private var destinationKey: String { agent.rawValue + (project?.path ?? "") }

    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            HStack(spacing: 12) {
                PackageIcon(size: 43)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Install skill").font(.title2.weight(.semibold))
                    Text(request.manifest.name).foregroundStyle(.secondary)
                }
            }
            if !request.manifest.description.isEmpty {
                Text(request.manifest.description).lineLimit(4).foregroundStyle(.secondary)
            }
            if let warning = request.manifest.warning {
                Label(warning, systemImage: "exclamationmark.triangle")
            }
            Divider()
            Picker("Agent", selection: $agent) {
                ForEach(Agent.allCases) { agent in Label(agent.name, systemImage: agent.icon).tag(agent) }
            }
            Picker("Scope", selection: $inProject) {
                Text("Personal").tag(false)
                if let project = model.project { Text(project.lastPathComponent).tag(true) }
            }
            if let destination {
                Text((destination.path as NSString).abbreviatingWithTildeInPath)
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }
            if agent == .codex {
                Text("Codex uses a shared skills folder also searched by Cursor, Gemini CLI, and OpenCode.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if !request.contents.files.isEmpty {
                DisclosureGroup(request.contents.truncated ? "Package files (500+)" : "Package files (\(request.contents.files.count))") {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 4) {
                            ForEach(request.contents.files) { file in
                                Text(file.path)
                                    .font(.caption.monospaced())
                                    .textSelection(.enabled)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.vertical, 6)
                    }
                    .frame(maxHeight: 180)
                }
            }
            if let error {
                Label(error, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Spacer()
                if installing { ProgressView().controlSize(.small) }
                Button("Cancel", role: .cancel) { dismiss() }
                    .disabled(installing)
                Button("Install") { Task { await install() } }
                    .keyboardShortcut(.defaultAction)
                    .disabled(installing || request.manifest.warning != nil)
            }
        }
        .padding(24)
        .frame(width: 490)
        .interactiveDismissDisabled(installing)
        .task(id: destinationKey) {
            error = nil
            destination = await model.library.destination(for: request.manifest.name, agent: agent, project: project)
        }
    }

    private func install() async {
        installing = true
        error = nil
        defer { installing = false }
        do {
            let name = try await model.library.install(folder: request.folder, agent: agent, project: project)
            await model.reload()
            model.installedSkillID = name
            dismiss()
        } catch {
            self.error = error.localizedDescription
        }
    }
}
