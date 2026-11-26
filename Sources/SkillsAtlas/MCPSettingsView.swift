import AppKit
import AtlasCore
import SwiftUI

/// The `atlas` command-line tool that ships next to the app's executable. Agents start it as
/// `atlas mcp`. In a `swift build` folder it sits beside `SkillsAtlas` too.
enum BundledCLI {
    static var url: URL? {
        guard let folder = Bundle.main.executableURL?.deletingLastPathComponent() else { return nil }
        let url = folder.appending(path: "atlas")
        return FileManager.default.isExecutableFile(atPath: url.path) ? url : nil
    }

    /// The preference behind Let Agents Read Skill Files.
    static let fileContentsKey = "mcpAllowFileContents"

    /// `atlas mcp`, or with `--no-file-contents` when agents may not read skill text and files.
    static func serverCommand(fileContents: Bool) -> MCPServerCommand? {
        url.map { MCPServerCommand(executable: $0.path, arguments: fileContents ? ["mcp"] : ["mcp", "--no-file-contents"]) }
    }

    static var appVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? AtlasVersion.current
    }

    /// Run from a disk image, or translocated by Gatekeeper, the app's path is temporary.
    static var isInStableLocation: Bool {
        let path = Bundle.main.bundleURL.path
        return !path.hasPrefix("/Volumes/") && !path.contains("/AppTranslocation/")
    }
}

/// Settings → MCP: connect agents to `atlas mcp`, the read-only server that lets them search the
/// library, read skills and run Atlas's checks.
struct MCPSettingsView: View {
    let model: LibraryModel
    @AppStorage(BundledCLI.fileContentsKey) private var allowFileContents = true
    @State private var statuses: [MCPClientStatus] = []
    @State private var detected: Set<Agent> = []
    @State private var pending: MCPConfigChange?
    @State private var error: String?
    @State private var copied = false
    /// Folder variables from the login shell, looked up once per launch.
    @State private var shellValues: [String: String] = [:]
    @State private var memory = MCPConnectionMemory(keys: Set(UserDefaults.standard.stringArray(forKey: Self.memoryKey) ?? []))

    /// Entries Atlas added, by client and file, so one that disappears later reads as removed.
    private static let memoryKey = "mcpConnectedEntries"

    private var command: MCPServerCommand? { BundledCLI.serverCommand(fileContents: allowFileContents) }

    var body: some View {
        Form {
            Section {
                Text("""
                    Agents connected to Atlas can search every skill on this Mac, read a skill’s files, \
                    review a folder before you install it and run health checks. The server only reads: \
                    installing, updating and removing skills stay here, behind a review.
                    """)
                .foregroundStyle(AtlasColor.muted)
                .fixedSize(horizontal: false, vertical: true)
            }
            if let command {
                Section {
                    ForEach(statuses) { status in
                        MCPClientRow(status: status, detected: detected.contains(status.client.agent),
                                     removed: memory.wasRemoved(status),
                                     canConnect: BundledCLI.isInStableLocation) { action in
                            preview(action, status.client, command: command)
                        }
                    }
                    if let error { ErrorLine(message: error) }
                } header: {
                    Text("Agents")
                } footer: {
                    Text("Atlas adds one entry, named \(MCPClient.serverName), and backs up the file first. Restart the agent to load the server.")
                        .foregroundStyle(AtlasColor.muted)
                }
                Section {
                    Toggle("Let Agents Read Skill Files", isOn: $allowFileContents)
                } footer: {
                    Text(allowFileContents
                         ? "Agents can read a skill’s instructions and the text files in its package."
                         : "Agents see names, descriptions, locations and review results, but no instructions or file contents. Reconnect each agent to apply.")
                        .foregroundStyle(AtlasColor.muted)
                }
                Section {
                    LabeledContent("Command") {
                        Text(([abbreviatedPath(URL(fileURLWithPath: command.executable))] + command.arguments).joined(separator: " "))
                            .font(AtlasFont.mono).foregroundStyle(AtlasColor.muted)
                            .textSelection(.enabled)
                            .lineLimit(1).truncationMode(.middle)
                    }
                    HStack {
                        Button(copied ? "Copied" : "Copy Configuration") { copySnippet(command) }
                        Spacer()
                    }
                } header: {
                    Text("Other Agents")
                } footer: {
                    Text("For OpenCode, VS Code and other agents, paste the configuration into their MCP settings as a stdio server.")
                        .foregroundStyle(AtlasColor.muted)
                }
                if !BundledCLI.isInStableLocation {
                    Section {
                        Label("Move Skills Atlas to Applications first. Agents start the server from the app’s current folder, which changes when it’s opened from a disk image.", systemImage: "exclamationmark.triangle")
                            .foregroundStyle(AtlasColor.muted)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            } else {
                Section {
                    Label("This copy of Skills Atlas doesn’t include the atlas command, so agents can’t connect to it. Build the app with scripts/build-app.sh.", systemImage: "exclamationmark.triangle")
                        .foregroundStyle(AtlasColor.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .formStyle(.grouped)
        .task {
            shellValues = await ShellEnvironment.values()
            await refresh()
            await watchSettingsFiles()
        }
        .onChange(of: allowFileContents) { Task { await refresh() } }
        .sheet(item: Binding(get: { pending.map(PendingChange.init) }, set: { if $0 == nil { pending = nil } })) { item in
            MCPChangeSheet(change: item.change) { await apply(item.change) }
        }
    }

    private struct PendingChange: Identifiable {
        let change: MCPConfigChange
        var id: String { change.client.id }
    }

    private func refresh() async {
        guard let command else { return }
        statuses = await model.library.mcpStatuses(command: command, shellValues: shellValues)
        detected = Set(await model.library.agentStatuses().filter(\.isDetected).map(\.definition.agent))
    }

    /// While the tab is open, notices when an agent rewrites its settings, which can drop the
    /// entry. Settings files sit in the home folder, which Atlas doesn't watch with FSEvents, and
    /// five `stat` calls every two seconds cost nothing. Ends when the tab closes.
    private func watchSettingsFiles() async {
        var last = await model.library.mcpSettingsSignature(shellValues: shellValues)
        while !Task.isCancelled {
            try? await Task.sleep(for: .seconds(2))
            let current = await model.library.mcpSettingsSignature(shellValues: shellValues)
            if current != last {
                last = current
                await refresh()
            }
        }
    }

    private func saveMemory() {
        UserDefaults.standard.set(memory.keys.sorted(), forKey: Self.memoryKey)
    }

    private func preview(_ action: MCPConfigChange.Action, _ client: MCPClient, command: MCPServerCommand) {
        Task {
            do {
                error = nil
                pending = try await model.library.previewMCPChange(
                    action, client: client, command: command, shellValues: shellValues, processes: .system)
            } catch {
                self.error = error.localizedDescription
            }
        }
    }

    /// Returns an error message for the sheet, or nil when the change was made.
    private func apply(_ change: MCPConfigChange) async -> String? {
        do {
            switch change.action {
            case .connect:
                guard let command else { return "Atlas can’t find its atlas command." }
                try await model.library.connectMCP(change.client, command: command, shellValues: shellValues)
                await refresh()
                // Only entries Atlas wrote can later read as removed by the agent.
                if let status = statuses.first(where: { $0.client == change.client }) { memory.remember(status) }
            case .disconnect:
                try await model.library.disconnectMCP(change.client, shellValues: shellValues)
                // Removed on purpose, so it isn't reported as removed by the agent later.
                if let status = statuses.first(where: { $0.client == change.client }) { memory.forget(status) }
                await refresh()
            }
            saveMemory()
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    private func copySnippet(_ command: MCPServerCommand) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(Library.mcpSnippet(command: command), forType: .string)
        copied = true
        Task {
            try? await Task.sleep(for: .seconds(2))
            copied = false
        }
    }
}

private struct MCPClientRow: View {
    let status: MCPClientStatus
    let detected: Bool
    /// Atlas added the entry earlier and it has since disappeared.
    let removed: Bool
    /// False while the app runs from a temporary path, which an entry would point at.
    let canConnect: Bool
    let act: (MCPConfigChange.Action) -> Void

    var body: some View {
        HStack(spacing: 10) {
            AgentLogo(agent: status.client.agent)
            VStack(alignment: .leading, spacing: 2) {
                Text(status.client.name)
                Text(abbreviatedPath(status.file))
                    .font(AtlasFont.mono).foregroundStyle(AtlasColor.muted)
                    .lineLimit(1).truncationMode(.middle)
                    .help(status.variableFromShell.map { "\(status.file.path), from \($0) in your shell" } ?? status.file.path)
                    .copyable(status.file.path)
            }
            Spacer()
            Text(stateText).font(AtlasFont.caption).foregroundStyle(AtlasColor.muted)
                .help(helpText)
            switch status.state {
            case .connected:
                Button("Disconnect") { act(.disconnect) }
            case .otherCommand:
                Button("Reconnect") { act(.connect) }
                    .disabled(!canConnect)
                Button("Disconnect") { act(.disconnect) }
            case .otherOptions:
                Button("Reconnect") { act(.connect) }
                    .disabled(!canConnect)
            case .notConnected where removed:
                Button("Reconnect") { act(.connect) }
                    .disabled(!canConnect)
            case .notConnected:
                Button("Connect") { act(.connect) }
                    .disabled(!canConnect || (!detected && !status.fileExists))
            case .unreadable:
                EmptyView()
            }
        }
        .opacity(detected || status.fileExists ? 1 : 0.6)
    }

    private var stateText: String {
        switch status.state {
        case .connected: "Connected"
        case .otherCommand: "Points elsewhere"
        case .otherOptions: "Reconnect to apply"
        case .notConnected where removed: status.client.rewritesSettingsWhileRunning ? "Removed by \(status.client.name)" : "Entry removed"
        case .notConnected: detected || status.fileExists ? "Not connected" : "Not installed"
        case .unreadable: "Can’t read settings"
        }
    }

    private var helpText: String {
        switch status.state {
        case .connected: "\(status.client.name) starts this copy of Atlas’s server."
        case .otherCommand(let command): "The \(MCPClient.serverName) entry starts \(command). Reconnect to use this copy of Atlas."
        case .otherOptions(let command): "The entry starts \(command). Reconnect to apply the file-access setting."
        case .notConnected where removed && status.client.rewritesSettingsWhileRunning:
            "The entry Atlas added is gone. \(status.client.name) saves \(status.file.lastPathComponent) from memory while it runs, which drops entries added meanwhile. Quit it, then reconnect."
        case .notConnected where removed: "The entry Atlas added is gone from \(status.file.lastPathComponent). Reconnect to add it again."
        case .notConnected: "No \(MCPClient.serverName) entry in \(status.file.lastPathComponent)."
        case .unreadable(let reason): "\(reason) Use Copy Configuration and add the entry by hand."
        }
    }
}

/// Shows exactly what will change in the agent's settings file before anything is written.
private struct MCPChangeSheet: View {
    @Environment(\.dismiss) private var dismiss
    let change: MCPConfigChange
    let apply: () async -> String?
    @State private var error: String?
    @State private var working = false

    private var connecting: Bool { change.action == .connect }

    var body: some View {
        PortabilitySheetFrame(
            title: connecting ? "Connect \(change.client.name)" : "Disconnect \(change.client.name)",
            subtitle: abbreviatedPath(change.file), width: 560
        ) {
            Text(summary).fixedSize(horizontal: false, vertical: true)
            AtlasCard {
                ScrollView(.horizontal) {
                    Text(change.entry)
                        .font(AtlasFont.mono)
                        .textSelection(.enabled)
                        .padding(AtlasSpace.s)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            Text(connecting
                 ? "Every other setting stays as it is, and Atlas saves a backup first. JSON files are written with two-space indentation. Restart \(change.client.name) to load the server."
                 : "Atlas removes only this entry and saves a backup first.")
                .font(AtlasFont.caption)
                .foregroundStyle(AtlasColor.muted)
                .fixedSize(horizontal: false, vertical: true)
            if change.agentIsRunning {
                Label(runningWarning, systemImage: "exclamationmark.triangle")
                    .font(AtlasFont.caption)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let error { ErrorLine(message: error) }
        } buttons: {
            Spacer()
            Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
            Button(connecting ? "Connect" : "Disconnect") {
                working = true
                Task {
                    error = await apply()
                    working = false
                    if error == nil { dismiss() }
                }
            }
            .buttonStyle(AtlasButtonStyle(prominent: true))
            .keyboardShortcut(.defaultAction)
            .disabled(working)
        }
    }

    private var runningWarning: String {
        let name = change.client.name
        if change.client.rewritesSettingsWhileRunning {
            return "\(name) is running. Quit it first: it rewrites \(abbreviatedPath(change.file)) and can drop this entry."
        }
        return "\(name) is running. Restart it afterwards to \(connecting ? "load" : "stop") the server."
    }

    private var summary: String {
        if connecting {
            return change.createsFile
                ? "Atlas will create \(change.file.lastPathComponent) with this entry:"
                : "Atlas will add this entry to \(change.file.lastPathComponent), replacing any earlier \(MCPClient.serverName) entry:"
        }
        return "Atlas will remove this entry from \(change.file.lastPathComponent):"
    }
}
