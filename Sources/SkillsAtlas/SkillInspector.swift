import AppKit
import AtlasCore
import SwiftUI

private enum InspectorTab: String, Identifiable, CaseIterable {
    case overview = "Overview"
    case instructions = "Instructions"
    case files = "Files"
    case activity = "Activity"

    var id: Self { self }
}

struct SkillInspector: View {
    let skill: Skill
    let model: LibraryModel
    @State private var tab: InspectorTab = .overview
    @State private var locationID: String?
    @State private var removing: SkillLocation?
    @State private var activitySource: Agent?

    private var location: SkillLocation {
        skill.locations.first { $0.id == locationID } ?? skill.locations[0]
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 19) {
                    switch tab {
                    case .overview: overview
                    case .instructions:
                        InstructionView(library: model.library, file: location.file, modifiedAt: location.modifiedAt)
                            .id(location.id)
                    case .files: SkillFiles(library: model.library, folder: location.folder)
                    case .activity: activity
                    }
                }
                .frame(maxWidth: 800, alignment: .leading)
                .padding(.horizontal, 25)
                .padding(.vertical, 22)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .background(.background)
        .alert("Scan local \(activitySource?.name ?? "") history?", isPresented: Binding(
            get: { activitySource != nil },
            set: { if !$0 { activitySource = nil } }
        ), presenting: activitySource) { source in
            Button("Scan History") { Task { await model.readActivity(source: source) } }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("Skills Atlas reads local session logs to match successful skill calls to the model that made them. The app keeps only summary counts and timestamps in memory.")
        }
        .confirmationDialog("Move this skill copy to Trash?", isPresented: Binding(
            get: { removing != nil },
            set: { if !$0 { removing = nil } }
        ), titleVisibility: .visible, presenting: removing) { location in
            Button("Move to Trash", role: .destructive) { Task { await model.remove(location) } }
        } message: { location in
            Text(location.folder.path)
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 15) {
            HStack(alignment: .center, spacing: 13) {
                PackageIcon(size: 48)
                VStack(alignment: .leading, spacing: 4) {
                    Text(skill.manifest.name)
                        .font(.title.weight(.semibold))
                        .lineLimit(2)
                        .textSelection(.enabled)
                        .accessibilityAddTraits(.isHeader)
                    Text(skill.isCacheOnly ? "Plugin cache" : "\(skill.locations.count) \(skill.locations.count == 1 ? "location" : "locations") on this Mac")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 4)
                Button { model.reviewImport(folder: location.folder) } label: {
                    Label("Install Copy", systemImage: "plus")
                }
                .help("Install a copy for another agent or project")
            }
            Picker("Skill details", selection: $tab) {
                ForEach(InspectorTab.allCases) { tab in Text(tab.rawValue).tag(tab) }
            }
            .labelsHidden()
            .pickerStyle(.segmented)

            if [.instructions, .files].contains(tab), skill.locations.count > 1 {
                Picker("Location", selection: Binding(get: { location.id }, set: { locationID = $0 })) {
                    ForEach(skill.locations) { row in
                        Text((row.id as NSString).abbreviatingWithTildeInPath).tag(row.id)
                    }
                }
                .lineLimit(1)
            }
        }
        .padding(.horizontal, 25)
        .padding(.top, 19)
        .padding(.bottom, 15)
    }

    private var overview: some View {
        Group {
            if !skill.manifest.description.isEmpty {
                Text(skill.manifest.description)
                    .font(.body)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if skill.hasDifferentInstructions {
                Label("These locations contain different SKILL.md files.", systemImage: "square.on.square")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }

            if let warning = skill.manifest.warning {
                Label(warning, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.secondary)
            }

            if !skill.manifest.metadata.isEmpty {
                DetailGroup(title: "Manifest metadata") {
                    ForEach(skill.manifest.metadata.keys.sorted(), id: \.self) { key in
                        LabeledContent(key == "model" ? "Declared model" : key.replacingOccurrences(of: "-", with: " ").capitalized) {
                            Text(skill.manifest.metadata[key] ?? "")
                                .multilineTextAlignment(.trailing)
                                .textSelection(.enabled)
                        }
                    }
                }
            }

            DetailGroup(title: "Discovery locations") {
                ForEach(skill.locations) { row in
                    LocationRow(location: row) {
                        locationID = row.id
                        tab = .instructions
                    } trash: {
                        removing = row
                    }
                    if row.id != skill.locations.last?.id { Divider().padding(.vertical, 4) }
                }
                Text("Agent settings and project trust can affect which copy loads.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var activity: some View {
        Group {
            DetailGroup(title: "Model activity") {
                let sources: [Agent] = [.claude, .gemini]
                if model.reports.isEmpty {
                    Text("Scan local agent history to see model names, call counts, and last use.")
                        .foregroundStyle(.secondary)
                } else {
                    let activity = sources.flatMap { model.reports[$0]?.activity(for: skill) ?? [] }
                        .sorted { $0.lastUsed > $1.lastUsed }
                    if activity.isEmpty {
                        Text("No matching skill calls in the scanned history.")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(activity) { row in
                        HStack(alignment: .top, spacing: 10) {
                            Image(systemName: "cpu").foregroundStyle(Color.atlasAccent)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(row.model).font(.callout.weight(.semibold)).textSelection(.enabled)
                                Text("\(row.agent.name) · Last used \(formattedDate(row.lastUsed))")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Text("\(row.count) \(row.count == 1 ? "call" : "calls")")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                    }
                    Divider()
                    ForEach(sources) { source in
                        if let report = model.reports[source] {
                            Text("\(source.name) · \(report.scanned) scanned, \(report.skipped) skipped · \(formattedDate(report.generatedAt))")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                if let message = model.activityError {
                    Label(message, systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.secondary)
                }
                HStack {
                    Menu("Scan Local History") {
                        ForEach(sources) { source in
                            Button(source.name) { activitySource = source }
                        }
                    }
                    .fixedSize()
                    .disabled(model.readingActivity)
                    if !model.reports.isEmpty {
                        Button("Clear Results") { model.clearActivity() }
                            .disabled(model.readingActivity)
                    }
                    if model.readingActivity {
                        ProgressView().controlSize(.small)
                        Text("Scanning…").foregroundStyle(.secondary)
                    }
                }
                Text("Activity covers successful model-initiated skill calls in Claude Code and Gemini CLI. Calls are matched by skill name across locations.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

private struct LocationRow: View {
    let location: SkillLocation
    let open: () -> Void
    let trash: () -> Void

    private var primaryPath: String { (location.id as NSString).abbreviatingWithTildeInPath }

    private var scopeLabel: String {
        let scope = location.linked ? "\(location.scope.rawValue) · Linked folder" : location.scope.rawValue
        return location.manifest.version.map { "\(scope) · \($0)" } ?? scope
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: .top, spacing: 9) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(scopeLabel).font(.callout.weight(.semibold))
                    Text(primaryPath)
                        .font(.caption.monospaced())
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                Menu {
                    Button("View Instructions", action: open)
                    Button("Reveal in Finder") {
                        NSWorkspace.shared.activateFileViewerSelecting([location.file])
                    }
                    Button("Copy Path") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(location.id, forType: .string)
                    }
                    if location.canRemove {
                        Divider()
                        Button("Move to Trash…", role: .destructive, action: trash)
                    }
                } label: {
                    Label("Location actions", systemImage: "ellipsis.circle").labelStyle(.iconOnly)
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
            }
            Text(location.scope == .cache
                ? "Codex plugin cache · Activation unverified"
                : location.agents.map(\.name).joined(separator: " · "))
                .font(.caption.weight(.medium))
                .foregroundStyle(Color.atlasAccent)
                .accessibilityLabel(location.scope == .cache
                    ? "Codex plugin cache. Activation unverified."
                    : "Agent directories: \(location.agents.map(\.name).joined(separator: ", "))")
            VStack(alignment: .leading, spacing: 3) {
                if let date = location.installedAt {
                    Text("Installed \(formattedDate(date))")
                } else {
                    Text("First seen \(formattedDate(location.firstSeen))")
                    if let date = location.folderCreatedAt { Text("Folder created \(formattedDate(date))") }
                }
                if let date = location.modifiedAt {
                    Text("Instructions modified \(formattedDate(date))")
                }
                if let origin = location.origin {
                    Text("Source \(origin)").lineLimit(2).textSelection(.enabled)
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
    }
}

struct DetailGroup<Content: View>: View {
    let title: String
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            Text(title)
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
            VStack(alignment: .leading, spacing: 10) { content }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(13)
                .background(.quaternary.opacity(0.26), in: RoundedRectangle(cornerRadius: 9))
                .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(.quaternary.opacity(0.5)))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct InstructionView: View {
    let library: Library
    let file: URL
    let modifiedAt: Date?
    @State private var instructions: SkillInstructions?
    @State private var errorMessage: String?

    var body: some View {
        Group {
            if let instructions {
                if !instructions.frontmatter.isEmpty {
                    DisclosureGroup("Frontmatter") {
                        documentText(instructions.frontmatter)
                            .padding(.top, 7)
                    }
                    Divider()
                }
                if instructions.body.isEmpty {
                    Text("This manifest has no instructions.").foregroundStyle(.secondary)
                } else {
                    documentText(instructions.body)
                }
            } else if let errorMessage {
                Label(errorMessage, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.secondary)
            } else {
                ProgressView("Reading instructions…")
            }
        }
        .task(id: modifiedAt) {
            errorMessage = nil
            do {
                let document = try await library.instructions(for: file)
                if !Task.isCancelled { instructions = document }
            } catch {
                if !Task.isCancelled {
                    instructions = nil
                    errorMessage = error.localizedDescription
                }
            }
        }
    }

    private func documentText(_ text: String) -> some View {
        Text(verbatim: text)
            .font(.system(.callout, design: .monospaced))
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
    }
}

private struct SkillFiles: View {
    let library: Library
    let folder: URL
    @State private var listing: PackageContents?

    var body: some View {
        DetailGroup(title: "Package files") {
            if let listing {
                if listing.files.isEmpty { Text("No readable package files.").foregroundStyle(.secondary) }
                ForEach(listing.files) { file in
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: file.isLink ? "link" : "doc")
                            .foregroundStyle(.secondary)
                        Text(file.path)
                            .font(.callout.monospaced())
                            .textSelection(.enabled)
                        Spacer(minLength: 5)
                        Button {
                            NSWorkspace.shared.activateFileViewerSelecting([file.url])
                        } label: {
                            Label("Reveal \(file.path) in Finder", systemImage: "arrow.up.forward")
                                .labelStyle(.iconOnly)
                        }
                        .buttonStyle(.borderless)
                    }
                }
                if listing.truncated {
                    Text("Showing the first 500 files.").foregroundStyle(.secondary)
                }
            } else {
                ProgressView("Reading files…")
            }
        }
        .task(id: folder) {
            listing = nil
            let result = await library.contents(folder: folder)
            if !Task.isCancelled { listing = result }
        }
    }
}

private func formattedDate(_ date: Date) -> String {
    date.formatted(date: .abbreviated, time: .shortened)
}
