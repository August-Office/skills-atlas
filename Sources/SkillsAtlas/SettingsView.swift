import AppKit
import AtlasCore
import KeyboardShortcuts
import LaunchAtLogin
import SwiftUI

struct SettingsView: View {
    let model: LibraryModel

    var body: some View {
        TabView {
            GeneralSettings()
                .tabItem { Label("General", systemImage: "gearshape") }
            AgentSettingsView(model: model)
                .tabItem { Label("Agents", systemImage: "person.2") }
        }
        .frame(width: 640, height: 520)
        .font(AtlasFont.body)
    }
}

/// Opens files in the editor chosen in Settings, or the system default.
enum ExternalEditor {
    static let key = "externalEditorPath"

    static func open(_ url: URL) {
        // A SKILL.md that links to a script or app would be run by its default handler. Show it instead.
        guard let url = LinkPolicy.openableInstructions(url) else {
            NSWorkspace.shared.activateFileViewerSelecting([url])
            return
        }
        if let path = UserDefaults.standard.string(forKey: key), FileManager.default.fileExists(atPath: path) {
            NSWorkspace.shared.open([url], withApplicationAt: URL(fileURLWithPath: path), configuration: NSWorkspace.OpenConfiguration())
        } else {
            NSWorkspace.shared.open(url)
        }
    }

    static var name: String? {
        UserDefaults.standard.string(forKey: key).map { FileManager.default.displayName(atPath: $0) }
    }
}

private struct GeneralSettings: View {
    @AppStorage(ExternalEditor.key) private var editorPath = ""
    @AppStorage(AuthorProfiles.settingKey) private var showAuthorProfiles = true
    /// The Updates screen's token state, so this section and its sheet agree on whether one is saved.
    private let updates = UpdatesStore.shared
    @State private var token = ""
    @State private var tokenError: String?
    private static let tokenPage = URL(string: "https://github.com/settings/personal-access-tokens/new")!

    var body: some View {
        Form {
            Section {
                LabeledContent("External Editor") {
                    HStack {
                        Text(editorPath.isEmpty ? "Default App" : FileManager.default.displayName(atPath: editorPath))
                            .foregroundStyle(AtlasColor.muted)
                        Button("Choose…", action: chooseEditor)
                        if !editorPath.isEmpty { Button("Use Default") { editorPath = "" } }
                    }
                }
            } footer: {
                Text("To edit SKILL.md in Atlas, open the skill’s instructions and choose Edit.")
                    .foregroundStyle(AtlasColor.muted)
            }
            Section {
                LabeledContent("Quick Find") {
                    KeyboardShortcuts.Recorder(for: .quickFind)
                }
            } footer: {
                Text("Opens a search of your library from any app. Return shows the skill in Atlas.")
                    .foregroundStyle(AtlasColor.muted)
            }
            Section {
                LaunchAtLogin.Toggle("Open at Login")
            } footer: {
                Text("iCloud sync and the daily update check run only while Atlas is open.")
                    .foregroundStyle(AtlasColor.muted)
            }
            Section {
                Toggle("Show Author Profiles From GitHub", isOn: $showAuthorProfiles)
            } footer: {
                Text("Loads the avatar, name and bio of a skill’s author from GitHub when you open the skill. Each author is fetched at most once a day and kept in Atlas’s caches folder, so the list can show avatars without going online.")
                    .foregroundStyle(AtlasColor.muted)
            }
            Section {
                LabeledContent("Status") {
                    Text(updates.hasToken ? "Saved in Keychain" : "None saved")
                        .foregroundStyle(AtlasColor.muted)
                }
                SecureField(updates.hasToken ? "Replace Token" : "Paste Token", text: $token)
                    .onSubmit(saveToken)
                HStack {
                    Button("Save Token", action: saveToken)
                        .disabled(token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    if updates.hasToken {
                        Button("Remove Token", role: .destructive, action: removeToken)
                    }
                    Spacer()
                    Link("Create a Token", destination: Self.tokenPage)
                }
                if let tokenError {
                    Label(tokenError, systemImage: "exclamationmark.triangle")
                        .foregroundStyle(AtlasColor.muted)
                }
            } header: {
                Text("GitHub")
            } footer: {
                Text("Without a token, GitHub allows 60 requests an hour, shared by update checks, Featured Collections and author avatars. A token needs no scopes to read public repositories.")
                    .foregroundStyle(AtlasColor.muted)
            }
            Section("Privacy") {
                Text("""
                    Your library stays on this Mac unless you choose to sync personal skills through iCloud. \
                    Atlas reads agent history when you ask for a scan. No account is required, and Atlas sends no analytics.
                    """)
                .foregroundStyle(AtlasColor.muted)
                .fixedSize(horizontal: false, vertical: true)
            }
        }
        .formStyle(.grouped)
        .onAppear { updates.refreshTokenState() }
    }

    /// Uses the same Keychain store as the Updates screen. The token is cleared after a save and never shown.
    private func saveToken() {
        guard !token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        do {
            try RemoteAccess.token.save(token)
            token = ""
            tokenError = nil
        } catch {
            tokenError = error.localizedDescription
        }
        updates.refreshTokenState()
    }

    private func removeToken() {
        do {
            try RemoteAccess.token.delete()
            tokenError = nil
        } catch {
            tokenError = error.localizedDescription
        }
        updates.refreshTokenState()
    }

    private func chooseEditor() {
        let panel = NSOpenPanel()
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.allowedContentTypes = [.application]
        panel.prompt = "Choose Editor"
        if panel.runModal() == .OK, let url = panel.url { editorPath = url.path }
    }
}

private struct AgentSettingsView: View {
    let model: LibraryModel
    @State private var settings = AgentSettings()
    @State private var error: String?
    @State private var newAgentName = ""
    @State private var newAgentFolder = ""

    var body: some View {
        Form {
            Section {
                ForEach(model.agentStatuses) { status in
                    AgentStatusRow(status: status)
                }
            } header: {
                Text("Supported Agents")
            } footer: {
                Text("Atlas marks an agent as installed when it finds the app or its settings folder. Which skills it loads depends on its settings and whether it trusts the project.")
                    .foregroundStyle(AtlasColor.muted)
            }

            Section("Custom Skill Folders") {
                if settings.customDirectories.isEmpty {
                    Text("Add a folder, such as a shared Dropbox or Git checkout, and choose which agents read it.")
                        .foregroundStyle(AtlasColor.muted)
                }
                ForEach(settings.customDirectories) { directory in
                    customDirectoryRow(directory)
                }
                Button("Add Folder…", action: addFolder)
            }

            Section("Custom Agents") {
                ForEach(settings.customAgents) { agent in
                    HStack {
                        VStack(alignment: .leading) {
                            Text(agent.name)
                            Text(agent.globalDirectories.joined(separator: ", "))
                                .font(AtlasFont.mono).foregroundStyle(AtlasColor.muted)
                        }
                        Spacer()
                        Button("Remove") {
                            settings.customAgents.removeAll { $0.id == agent.id }
                            save()
                        }
                    }
                }
                HStack {
                    TextField("Name", text: $newAgentName)
                    TextField("Skills folder, such as ~/.myagent/skills", text: $newAgentFolder)
                    Button("Add") {
                        settings.customAgents.append(CustomAgent(
                            name: newAgentName.trimmingCharacters(in: .whitespaces),
                            globalDirectories: [newAgentFolder.trimmingCharacters(in: .whitespaces)], projectDirectories: []
                        ))
                        newAgentName = ""
                        newAgentFolder = ""
                        save()
                    }
                    .disabled(newAgentName.trimmingCharacters(in: .whitespaces).isEmpty
                              || !(newAgentFolder.hasPrefix("/") || newAgentFolder.hasPrefix("~/")))
                }
            }

            if let error {
                Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(AtlasColor.muted)
            }
        }
        .formStyle(.grouped)
        .task {
            settings = await model.library.agentSettings()
            await model.refreshAgentStatuses()
        }
    }

    private func customDirectoryRow(_ directory: CustomDirectory) -> some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 2) {
                Text((directory.path as NSString).abbreviatingWithTildeInPath).font(AtlasFont.mono)
                Text(directory.agents.compactMap { Agent(rawValue: $0)?.name }.joined(separator: ", "))
                    .font(AtlasFont.caption).foregroundStyle(AtlasColor.muted)
            }
            Spacer()
            Menu("Agents") {
                ForEach(Agent.allCases) { agent in
                    Toggle(agent.name, isOn: Binding(
                        get: { directory.agents.contains(agent.rawValue) },
                        set: { on in update(directory) { $0.agents = on ? $0.agents + [agent.rawValue] : $0.agents.filter { $0 != agent.rawValue } } }
                    ))
                }
            }
            .fixedSize()
            Stepper("Depth \(directory.depth)", value: Binding(
                get: { directory.depth },
                set: { value in update(directory) { $0.depth = max(1, min(value, 8)) } }
            ), in: 1...8)
            .fixedSize()
            .help("How many folder levels below this folder to look for SKILL.md")
            Button("Remove") {
                settings.customDirectories.removeAll { $0.id == directory.id }
                save()
            }
        }
    }

    private func update(_ directory: CustomDirectory, _ change: (inout CustomDirectory) -> Void) {
        guard let index = settings.customDirectories.firstIndex(of: directory) else { return }
        change(&settings.customDirectories[index])
        save()
    }

    private func addFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.showsHiddenFiles = true
        panel.prompt = "Add Folder"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        guard !settings.customDirectories.contains(where: { $0.path == url.path }) else { return }
        settings.customDirectories.append(CustomDirectory(path: url.path, agents: [.claude]))
        save()
    }

    private func save() {
        let snapshot = settings
        Task {
            do {
                try await model.library.updateAgentSettings(snapshot)
                error = nil
                await model.reload()
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}

private struct AgentStatusRow: View {
    let status: AgentStatus

    var body: some View {
        HStack(spacing: 10) {
            AgentLogo(agent: status.definition.agent)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(status.definition.name)
                    if status.definition.support != .verified {
                        Text(status.definition.support == .custom ? "Custom" : "Experimental")
                            .font(AtlasFont.caption)
                            .padding(.horizontal, AtlasSpace.xs)
                            .background(AtlasColor.fill, in: RoundedRectangle(cornerRadius: 4))
                    }
                }
                Text((status.personalInstall.path as NSString).abbreviatingWithTildeInPath)
                    .font(AtlasFont.mono).foregroundStyle(AtlasColor.muted)
                    .copyable(status.personalInstall.path)
            }
            Spacer()
            Text(state).font(AtlasFont.caption).foregroundStyle(AtlasColor.muted)
            if let url = status.definition.documentation {
                Link(destination: url) { Image(systemName: "book") }
                    .help("Open \(status.definition.name)’s skills documentation")
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var state: String {
        if status.isDetected { return status.hasSkillFolder ? "Installed · has skills folder" : "Installed" }
        return status.hasSkillFolder ? "Skills folder only" : "Not detected"
    }
}
