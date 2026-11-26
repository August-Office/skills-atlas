import AppKit
import AtlasCore
import KeyboardShortcuts
import LaunchAtLogin
import SwiftUI

struct SettingsView: View {
    let model: LibraryModel
    /// The last tab shown, so Settings reopens where the person left it.
    @AppStorage("settingsTab") private var tab = "general"

    var body: some View {
        TabView(selection: $tab) {
            GeneralSettings(model: model)
                .tabItem { Label("General", systemImage: "gearshape") }
                .tag("general")
            AgentSettingsView(model: model)
                .tabItem { Label("Agents", systemImage: "person.2") }
                .tag("agents")
            MCPSettingsView(model: model)
                .tabItem { Label("MCP", systemImage: "point.3.connected.trianglepath.dotted") }
                .tag("mcp")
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
}

private struct GeneralSettings: View {
    let model: LibraryModel
    @AppStorage(ExternalEditor.key) private var editorPath = ""
    @AppStorage(AuthorProfiles.settingKey) private var showAuthorProfiles = true
    @AppStorage(MenuBarSetting.key) private var showsMenuBarExtra = true
    @AppStorage(InstallSetting.oneCopyKey) private var installOneCopy = true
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
                Toggle("Install One Copy for All Agents", isOn: $installOneCopy)
            } footer: {
                Text("When a skill goes to several agents’ folders, Atlas installs one copy and links the other folders to it, so an update changes it for every agent. The copy goes in ~/.agents/skills when you choose an agent that reads it, otherwise in the first agent’s folder. Turn this off to give each folder its own copy. Installs into a project always get copies.")
                    .foregroundStyle(AtlasColor.muted)
            }
            Section {
                LaunchAtLogin.Toggle("Open at Login")
                Toggle("Show in Menu Bar", isOn: $showsMenuBarExtra)
            } footer: {
                Text("The menu bar item shows health, updates and your project, and keeps Atlas a click away with the window closed. iCloud sync and the daily update check run only while Atlas is open.")
                    .foregroundStyle(AtlasColor.muted)
            }
            Section {
                Toggle("Notify About Risky New Skills", isOn: Binding(
                    get: { RiskySkillNotifications.isEnabled },
                    set: { UserDefaults.standard.set($0, forKey: RiskySkillNotifications.enabledKey) }
                ))
            } footer: {
                Text("When a new skill copy gets a critical security finding, Atlas can notify you once. Clicking the notification opens that skill’s Security tab.")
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
            Section {
                if model.trustedHealthSources.isEmpty {
                    Text("No trusted sources").foregroundStyle(AtlasColor.muted)
                }
                ForEach(model.trustedHealthSources.sorted(), id: \.self) { source in
                    HStack {
                        Text(verbatim: source).textSelection(.enabled)
                        Spacer()
                        Button("Remove") { model.setHealthSource(source, trusted: false) }
                            .accessibilityLabel("Remove trust for \(source)")
                    }
                }
            } header: {
                Text("Trusted Sources")
            } footer: {
                Text("Health moves warnings and notes from these sources to Reviewed. Critical findings still need your attention.")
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
        // An unsaved token shouldn't sit in memory after the window closes.
        .onDisappear { token = "" }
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
    @State private var pendingFolder: PendingFolder?
    /// Set when `agents.json` can't be read. Editing stays off so Atlas never replaces the file.
    @State private var damaged = false
    /// False until the saved settings are read. Saving earlier would replace them with an empty list.
    @State private var loaded = false

    private struct PendingFolder: Identifiable {
        let url: URL
        var id: String { url.path }
    }

    /// Agents Atlas found first, then the ones it only supports.
    private var sortedStatuses: [AgentStatus] {
        let order: [AgentState] = [.configured, .installed, .notDetected, .supported]
        return model.agentStatuses.enumerated()
            .sorted { (order.firstIndex(of: $0.element.state) ?? 0, $0.offset) < (order.firstIndex(of: $1.element.state) ?? 0, $1.offset) }
            .map(\.element)
    }

    var body: some View {
        Form {
            if let error {
                Label(error, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(AtlasColor.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Section {
                ForEach(sortedStatuses) { status in
                    AgentStatusRow(status: status)
                }
            } header: {
                Text("Agents")
            } footer: {
                Text("Atlas calls an agent Configured when it finds the app, its settings folder or its command and the agent has a skills folder. Installed means found, with no skills folder yet. Supported agents are ones Atlas reads but didn’t find here. Which skills an agent loads depends on its own settings and whether it trusts the project.")
                    .foregroundStyle(AtlasColor.muted)
            }

            Section("Custom Skill Folders") {
                if settings.customDirectories.isEmpty {
                    Text("Add a folder, such as a shared Dropbox or Git checkout, and choose which agent reads it or call it a custom agent.")
                        .foregroundStyle(AtlasColor.muted)
                }
                ForEach(settings.customDirectories) { directory in
                    customDirectoryRow(directory)
                }
                Button("Add Folder…", action: addFolder)
            }
            .disabled(damaged || !loaded)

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
                            settings.removeCustomAgent(agent.id)
                            save()
                        }
                    }
                }
                HStack {
                    TextField("Name", text: $newAgentName)
                    TextField("Skills folder, such as ~/.myagent/skills", text: $newAgentFolder)
                    Button("Add") {
                        var updated = settings
                        do {
                            try updated.addCustomAgent(named: newAgentName, folder: newAgentFolder)
                        } catch {
                            self.error = error.localizedDescription
                            return
                        }
                        settings = updated
                        newAgentName = ""
                        newAgentFolder = ""
                        save()
                    }
                    .disabled(newAgentName.trimmingCharacters(in: .whitespaces).isEmpty
                              || !(newAgentFolder.hasPrefix("/") || newAgentFolder.hasPrefix("~/")))
                }
            }
            .disabled(damaged || !loaded)
        }
        .formStyle(.grouped)
        .task {
            do {
                settings = try await model.library.agentSettings()
                loaded = true
            } catch {
                damaged = true
                self.error = error.localizedDescription
            }
            await model.refreshAgentStatuses()
        }
        .sheet(item: $pendingFolder) { pending in
            AddFolderSheet(folder: pending.url) { choice in add(choice, folder: pending.url) }
        }
    }

    private func add(_ choice: AddFolderSheet.Reader, folder: URL) {
        var updated = settings
        do {
            switch choice {
            case .agent(let agent): try updated.addFolder(folder.path, readBy: agent)
            case .custom(let name): try updated.addCustomAgent(named: name, folder: folder.path)
            }
        } catch {
            self.error = error.localizedDescription
            return
        }
        settings = updated
        save()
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
                settings.removeFolder(directory.path)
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
        pendingFolder = PendingFolder(url: url)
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
                Text(abbreviatedPath(status.personalInstall))
                    .font(AtlasFont.mono).foregroundStyle(AtlasColor.muted)
                    .copyable(status.personalInstall.path)
            }
            Spacer()
            Text(status.state.title).font(AtlasFont.caption).foregroundStyle(AtlasColor.muted)
            if let url = status.definition.documentation {
                Link(destination: url) { Image(systemName: "book") }
                    .help("Open \(status.definition.name)’s skills documentation")
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// Asks which agent reads a folder the person just chose, or whether it belongs to a new custom agent.
private struct AddFolderSheet: View {
    enum Reader {
        case agent(Agent)
        case custom(String)
    }

    let folder: URL
    let onAdd: (Reader) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var selection = Self.customTag
    @State private var customName = ""

    private static let customTag = "custom"

    private var agents: [Agent] { AgentRegistry.shared.all.filter { $0.support != .custom }.map(\.agent) }

    private var reader: Reader? {
        if selection == Self.customTag {
            let name = customName.trimmingCharacters(in: .whitespaces)
            return name.isEmpty ? nil : .custom(name)
        }
        return Agent(rawValue: selection).map { .agent($0) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: AtlasSpace.l) {
            Text("Add Skill Folder").font(AtlasFont.section)
            Text(abbreviatedPath(folder))
                .font(AtlasFont.mono).foregroundStyle(AtlasColor.muted)
                .lineLimit(2).truncationMode(.middle)
            Picker("Read By", selection: $selection) {
                ForEach(agents) { agent in Text(agent.name).tag(agent.rawValue) }
                Divider()
                Text("Custom Agent…").tag(Self.customTag)
            }
            if selection == Self.customTag {
                TextField("Agent Name", text: $customName)
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Add Folder") {
                    if let reader { onAdd(reader) }
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(reader == nil)
            }
        }
        .padding(AtlasSpace.sheet)
        .frame(width: 420)
    }
}
