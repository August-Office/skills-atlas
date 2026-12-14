import AppKit
import AtlasCore
import KeyboardShortcuts
import LaunchAtLogin
import SwiftUI

/* ─────────────────────────────────────────────────────────
 * SETTINGS
 *
 *   General             how Atlas starts, opens files and installs
 *   Agents              which agents Atlas reads, and your own folders
 *   GitHub              the optional token behind update checks
 *   Privacy & Security  what Atlas fetches, warns about and trusts
 *   MCP                 connecting agents to Atlas
 *
 * Each control says what it does in one line under its name. The
 * longer story lives in its help tag, one hover away, so the window
 * reads as a list of choices rather than a manual.
 * ───────────────────────────────────────────────────────── */
struct SettingsView: View {
    let model: LibraryModel
    /// The last tab shown, so Settings reopens where the person left it. Other screens set it too
    /// (the menu bar's Connect Agents opens "mcp").
    @AppStorage(SettingsTab.key) private var tab = SettingsTab.general.rawValue

    var body: some View {
        VStack(spacing: 0) {
            SettingsTabBar(selection: $tab)
            AtlasDivider()
            content(selected)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(width: 640, height: 600)
        .font(AtlasFont.body)
        .navigationTitle(selected.title)
    }

    private var selected: SettingsTab { SettingsTab(rawValue: tab) ?? .general }

    @ViewBuilder
    private func content(_ tab: SettingsTab) -> some View {
        switch tab {
        case .general: GeneralSettings()
        case .agents: AgentSettingsView(model: model)
        case .github: GitHubSettings()
        case .privacy: PrivacySettings(model: model)
        case .mcp: MCPSettingsView(model: model)
        }
    }
}

/// The tabs across the top of Settings. The system's own tab toolbar packs them edge to edge and
/// doesn't let the gap change.
private struct SettingsTabBar: View {
    @Binding var selection: String

    var body: some View {
        HStack(spacing: AtlasSpace.s) {
            ForEach(SettingsTab.allCases, id: \.self) { tab in
                Button { selection = tab.rawValue } label: {
                    VStack(spacing: AtlasSpace.xs) {
                        Image(systemName: tab.icon)
                            .font(AtlasFont.system(.heading))
                            .frame(height: 24)
                            .accessibilityHidden(true)
                        Text(tab.title).font(AtlasFont.caption)
                    }
                }
                .buttonStyle(SettingsTabStyle(selected: selection == tab.rawValue))
                .accessibilityAddTraits(selection == tab.rawValue ? .isSelected : [])
            }
        }
        .padding(.horizontal, AtlasSpace.l)
        .padding(.vertical, AtlasSpace.s)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Settings Tabs")
    }
}

private struct SettingsTabStyle: ButtonStyle {
    let selected: Bool

    func makeBody(configuration: Configuration) -> some View {
        Tab(label: configuration.label, pressed: configuration.isPressed, selected: selected)
    }

    private struct Tab: View {
        @Environment(\.isFocused) private var focused
        @State private var hovered = false
        let label: ButtonStyle.Configuration.Label
        let pressed: Bool
        let selected: Bool

        var body: some View {
            let shape = RoundedRectangle(cornerRadius: AtlasRadius.row, style: .continuous)
            label
                .foregroundStyle(selected ? AtlasColor.ink : AtlasColor.muted)
                .padding(.horizontal, AtlasSpace.m)
                .padding(.vertical, AtlasSpace.s)
                .frame(minWidth: 76)
                .background(selected || pressed ? AtlasColor.selected : hovered ? AtlasColor.fill : .clear, in: shape)
                .overlay(shape.strokeBorder(focused ? AtlasColor.focus : .clear).allowsHitTesting(false))
                .contentShape(shape)
                .onHover { hovered = $0 }
        }
    }
}

enum SettingsTab: String, CaseIterable {
    case general, agents, github, privacy, mcp

    static let key = "settingsTab"

    var title: String {
        switch self {
        case .general: "General"
        case .agents: "Agents"
        case .github: "GitHub"
        case .privacy: "Privacy & Security"
        case .mcp: "MCP"
        }
    }

    var icon: String {
        switch self {
        case .general: "gearshape"
        case .agents: "person.2"
        case .github: "key"
        case .privacy: "hand.raised"
        case .mcp: "point.3.connected.trianglepath.dotted"
        }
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

/// A setting's name with one plain line under it, the way System Settings describes a choice.
private struct SettingLabel: View {
    let title: String
    let detail: String
    init(_ title: String, _ detail: String) {
        self.title = title
        self.detail = detail
    }

    var body: some View {
        Text(title)
        Text(detail)
    }
}

private extension View {
    /// Grouped-form footers right-align once they wrap; settings read better from the leading edge.
    func settingFooter() -> some View {
        multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: General

private struct GeneralSettings: View {
    @AppStorage(ExternalEditor.key) private var editorPath = ""
    @AppStorage(MenuBarSetting.key) private var showsMenuBarExtra = true
    @AppStorage(InstallSetting.oneCopyKey) private var installOneCopy = true

    var body: some View {
        Form {
            Section("Startup") {
                LaunchAtLogin.Toggle {
                    Text("Open at Login")
                }
                Toggle(isOn: $showsMenuBarExtra) {
                    SettingLabel("Show in Menu Bar", "Check on your skills with the window closed.")
                }
                .help("Keeping Atlas in the menu bar lets iCloud sync and daily update checks continue after you close the window.")
            }

            Section("Opening Skills") {
                LabeledContent {
                    HStack {
                        if !editorPath.isEmpty {
                            Button("Use Default") { editorPath = "" }
                        }
                        Button(editorPath.isEmpty ? "Choose…" : "Change…", action: chooseEditor)
                    }
                } label: {
                    SettingLabel("External Editor", editorPath.isEmpty
                                 ? "Your Mac’s default app for Markdown."
                                 : FileManager.default.displayName(atPath: editorPath))
                }
                .help("To edit SKILL.md inside Atlas instead, open the skill’s instructions and choose Edit.")
                LabeledContent {
                    KeyboardShortcuts.Recorder(for: .quickFind)
                } label: {
                    SettingLabel("Quick Find Shortcut", "Record one to search your library from any app.")
                }
                .help("Press Return to open the selected skill in Atlas.")
            }

            Section("Installing") {
                Toggle(isOn: $installOneCopy) {
                    SettingLabel("One Copy for All Agents",
                                 "Link the selected agents’ folders to one shared copy.")
                }
                .help("""
                    The copy goes in ~/.agents/skills when you choose an agent that reads it, otherwise in the \
                    first agent’s folder. Turn this off to give each folder its own copy. Installs into a \
                    project always get copies.
                    """)
            }
        }
        .formStyle(.grouped)
    }

    private func chooseEditor() {
        let panel = NSOpenPanel()
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.allowedContentTypes = [.application]
        panel.prompt = "Choose Editor"
        if panel.runModal() == .OK, let url = panel.url { editorPath = url.path }
    }
}

// MARK: GitHub

private struct GitHubSettings: View {
    /// The Updates screen's token state, so this tab and its sheet agree on whether one is saved.
    private let updates = UpdatesStore.shared
    @State private var token = ""
    @State private var tokenError: String?
    private static let tokenPage = URL(string: "https://github.com/settings/personal-access-tokens/new")!

    private var canSave: Bool { !token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    var body: some View {
        Form {
            Section {
                LabeledContent {
                    if updates.hasToken {
                        Button("Remove", role: .destructive, action: removeToken)
                    }
                } label: {
                    Label {
                        SettingLabel(updates.hasToken ? "Token Saved" : "No Token",
                                     updates.hasToken
                                     ? "Kept in your Keychain."
                                     : "Optional. Raises GitHub’s limit of 60 requests an hour.")
                    } icon: {
                        Image(systemName: updates.hasToken ? "checkmark.seal" : "key")
                            .foregroundStyle(AtlasColor.muted)
                    }
                }
            } header: {
                Text("Access Token")
            }

            Section(updates.hasToken ? "Replace Token" : "Add a Token") {
                SecureField("Token", text: $token, prompt: Text("github_pat_…"))
                    .onSubmit(saveToken)
                HStack {
                    Link("Create a Token on GitHub", destination: Self.tokenPage)
                        .help("A token needs no scopes to read public repositories.")
                    Spacer()
                    Button("Save", action: saveToken)
                        .keyboardShortcut(.defaultAction)
                        .disabled(!canSave)
                }
                if let tokenError {
                    Label(tokenError, systemImage: "exclamationmark.triangle")
                        .foregroundStyle(AtlasColor.warning)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .formStyle(.grouped)
        .onAppear { updates.refreshTokenState() }
        // An unsaved token shouldn't sit in memory after the window closes.
        .onDisappear { token = "" }
    }

    /// Uses the same Keychain store as the Updates screen. The token is cleared after a save and never shown.
    private func saveToken() {
        guard canSave else { return }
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
}

// MARK: Privacy & Security

private struct PrivacySettings: View {
    let model: LibraryModel
    @AppStorage(AuthorProfiles.settingKey) private var showAuthorProfiles = true
    @AppStorage(RiskySkillNotifications.enabledKey) private var notifyRiskySkills = true

    var body: some View {
        Form {
            Section {
                Label {
                    Text("Your skills stay on this Mac unless you turn on iCloud sync. No account, no analytics.")
                        .infoTip("Atlas reads your agents’ history only when you ask for a scan.")
                    .fixedSize(horizontal: false, vertical: true)
                } icon: {
                    Image(systemName: "lock").foregroundStyle(AtlasColor.muted)
                }
            }

            Section("Security") {
                Toggle(isOn: $notifyRiskySkills) {
                    SettingLabel("Notify About Risky New Skills",
                                 "Alerts you when a new skill has a critical finding.")
                }
                .help("Clicking the notification opens that skill’s Security tab.")
            }

            Section {
                if model.trustedHealthSources.isEmpty {
                    Text("None yet. Trust a source from a finding in Health.")
                        .foregroundStyle(AtlasColor.muted)
                }
                ForEach(model.trustedHealthSources.sorted(), id: \.self) { source in
                    LabeledContent {
                        Button("Remove") { model.setHealthSource(source, trusted: false) }
                            .accessibilityLabel("Stop trusting \(source)")
                    } label: {
                        Text(verbatim: source).textSelection(.enabled)
                    }
                }
            } header: {
                Text("Trusted Sources")
            } footer: {
                Text("Warnings from these sources move to Reviewed. Critical findings still appear.")
                    .foregroundStyle(AtlasColor.muted)
                    .settingFooter()
            }

            Section("Online") {
                Toggle(isOn: $showAuthorProfiles) {
                    SettingLabel("Show Author Profiles From GitHub",
                                 "Avatar, name and bio of a skill’s author.")
                }
                .help("Atlas saves profiles on this Mac and checks GitHub at most once a day per author. Lists can show saved avatars offline.")
            }
        }
        .formStyle(.grouped)
    }
}

// MARK: Agents

private struct AgentSettingsView: View {
    let model: LibraryModel
    @State private var settings = AgentSettings()
    @State private var error: String?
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
                    .foregroundStyle(AtlasColor.warning)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Section {
                ForEach(sortedStatuses) { status in
                    AgentStatusRow(status: status)
                }
            } header: {
                Text("Agents on This Mac")
                    .infoTip("Configured agents have a skills folder. Installed agents don’t have one yet. Atlas supports the rest but hasn’t found them on this Mac.")
            }

            Section {
                if settings.customDirectories.isEmpty && settings.customAgents.isEmpty {
                    Text("Keep skills somewhere else? Add the folder here.")
                        .foregroundStyle(AtlasColor.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
                ForEach(settings.customDirectories) { directory in
                    customDirectoryRow(directory)
                }
                ForEach(settings.customAgents) { agent in
                    LabeledContent {
                        Button("Remove") {
                            settings.removeCustomAgent(agent.id)
                            save()
                        }
                        .accessibilityLabel("Remove \(agent.name)")
                    } label: {
                        Text(agent.name)
                        Text(agent.globalDirectories.map { ($0 as NSString).abbreviatingWithTildeInPath }.joined(separator: ", "))
                            .font(AtlasFont.mono)
                    }
                }
                HStack {
                    Spacer()
                    Button("Add Folder…", action: addFolder)
                        .help("Choose a folder, then the agent that reads it, or name a new custom agent")
                }
            } header: {
                Text("Your Folders")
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
                            .background(AtlasColor.fill, in: RoundedRectangle(cornerRadius: AtlasRadius.badge, style: .continuous))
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
                    .accessibilityLabel("\(status.definition.name) Skills Documentation")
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
