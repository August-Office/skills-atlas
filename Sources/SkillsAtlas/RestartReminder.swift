import AppKit
import AtlasCore
import SwiftUI

/// Tells the person which affected agents are running, since an agent reads skills when a session
/// starts and keeps the old set until it restarts. Mac apps get a button that brings them forward;
/// command-line agents just need a new session. Shows nothing when none of them is running.
struct RestartReminder: View {
    /// Agents that load what changed.
    let agents: Set<Agent>
    let model: LibraryModel
    /// Already worked out by a sheet that needed the answer to decide whether to stay open.
    var known: [RunningAgent]?
    @State private var running: [RunningAgent] = []

    var body: some View {
        Group {
            if let text = running.restartReminder {
                AtlasCard(fill: AtlasColor.inset) {
                    VStack(alignment: .leading, spacing: AtlasSpace.s) {
                        Label(text, systemImage: "arrow.clockwise.circle")
                            .font(AtlasFont.label)
                            .fixedSize(horizontal: false, vertical: true)
                        let commands = running.filter { $0.app == nil }
                        if !commands.isEmpty {
                            Text("In \(ListFormatter.localizedString(byJoining: commands.map(\.name))), start a new session. A session that’s open keeps the skills it started with.")
                                .font(AtlasFont.caption)
                                .foregroundStyle(AtlasColor.muted)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        let apps = Self.apps(running)
                        if !apps.isEmpty {
                            HStack(spacing: AtlasSpace.s) {
                                ForEach(apps, id: \.self) { app in
                                    Button("Switch to \(Self.name(of: app))") { Self.bringForward(app) }
                                        .buttonStyle(AtlasButtonStyle())
                                        .help("Bring \(Self.name(of: app)) forward so you can quit and reopen it")
                                }
                            }
                        }
                    }
                    .padding(AtlasSpace.m)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .task(id: agents) {
            if let known { running = known; return }
            running = await model.runningAgents(affecting: agents)
        }
    }

    /// One button per app: several agents can run inside the same editor.
    private static func apps(_ running: [RunningAgent]) -> [URL] {
        var seen = Set<String>()
        return running.compactMap(\.app).filter { seen.insert($0.standardizedFileURL.path).inserted }
    }

    private static func name(of app: URL) -> String {
        (FileManager.default.displayName(atPath: app.path) as NSString).deletingPathExtension
    }

    private static func bringForward(_ app: URL) {
        let path = app.standardizedFileURL.path
        if let running = NSWorkspace.shared.runningApplications.first(where: { $0.bundleURL?.standardizedFileURL.path == path }) {
            running.activate()
        } else {
            NSWorkspace.shared.openApplication(at: app, configuration: NSWorkspace.OpenConfiguration())
        }
    }
}

extension LibraryModel {
    /// Agents that load a skill from any of `folders`: the copies there and every link that leads
    /// to one of them, so a change to a linked install reminds about all of its agents.
    func agents(reading folders: [URL]) -> Set<Agent> {
        let paths = Set(folders.map { $0.resolvingSymlinksInPath().standardizedFileURL.path })
        guard !paths.isEmpty else { return [] }
        return Set(skills.flatMap(\.locations).filter { location in
            paths.contains(location.folder.standardizedFileURL.path) || paths.contains(location.resolvedFolder.standardizedFileURL.path)
        }.flatMap(\.agents))
    }

    /// Which of `agents` are running now. Reads the process list on the library's actor, not the main thread.
    func runningAgents(affecting agents: Set<Agent>) async -> [RunningAgent] {
        await library.runningAgents(among: agents)
    }
}
