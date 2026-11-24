import AppKit
import AtlasCore
import SwiftUI

@main
struct SkillsAtlasApp: App {
    @State private var library = LibraryModel()

    var body: some Scene {
        Window("Skills Atlas", id: "library") {
            LibraryView(model: library)
                .frame(minWidth: 880, minHeight: 560)
        }
        .defaultSize(width: 1180, height: 770)
        .commands {
            CommandGroup(after: .newItem) {
                Button("Install Skill…") { library.chooseImport() }
                    .keyboardShortcut("i", modifiers: [.command, .shift])
                Button("Refresh Library") { Task { await library.reload() } }
                    .keyboardShortcut("r")
                    .disabled(library.loading)
            }
        }
    }
}

@MainActor
@Observable
final class LibraryModel {
    let library: Library
    private(set) var skills: [Skill] = []
    private(set) var issues: [String] = []
    private(set) var loading = false
    private(set) var hasLoaded = false
    private(set) var hasLoadedPluginCache = false
    private(set) var readingActivity = false
    private(set) var reports: [Agent: ActivityReport] = [:]
    private(set) var activityError: String?
    private(set) var project: URL?
    var importing: ImportRequest?
    var notification: String?
    var selectedSkillID: String?
    var installedSkillID: String?
    private var reloadRequested = false
    private var includesPluginCache = false

    init(library: Library = Library()) {
        self.library = library
        if let path = UserDefaults.standard.string(forKey: "projectFolder"),
           FileManager.default.fileExists(atPath: path) {
            project = URL(fileURLWithPath: path, isDirectory: true)
        }
    }

    func reload() async {
        if loading {
            reloadRequested = true
            return
        }
        loading = true
        repeat {
            reloadRequested = false
            let snapshot = project
            let includePluginCache = includesPluginCache
            let catalog = await library.scan(project: snapshot, includePluginCache: includePluginCache)
            guard snapshot == project else {
                reloadRequested = true
                continue
            }
            skills = catalog.skills
            issues = catalog.issues
            hasLoaded = true
            hasLoadedPluginCache = includePluginCache
        } while reloadRequested
        loading = false
    }

    func loadPluginCache() async {
        guard !includesPluginCache else { return }
        includesPluginCache = true
        await reload()
    }

    func chooseProject() {
        let panel = folderPanel(title: "Choose a project", prompt: "Scan Project")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        updateProject(url)
    }

    func updateProject(_ url: URL?) {
        project = url?.resolvingSymlinksInPath().standardizedFileURL
        UserDefaults.standard.set(project?.path, forKey: "projectFolder")
        Task { await reload() }
    }

    func chooseImport() {
        let panel = folderPanel(title: "Choose a skill folder", prompt: "Review Skill")
        panel.message = "Select the folder that contains SKILL.md and its supporting files."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        reviewImport(folder: url)
    }

    func reviewImport(folder: URL) {
        Task {
            do {
                let manifest = try await library.inspect(folder: folder)
                let contents = await library.contents(folder: folder)
                importing = ImportRequest(folder: folder, manifest: manifest, contents: contents)
            } catch {
                notification = error.localizedDescription
            }
        }
    }

    func readActivity(source: Agent) async {
        guard !readingActivity else { return }
        readingActivity = true
        activityError = nil
        defer { readingActivity = false }
        do { reports[source] = try await library.readActivity(source: source) }
        catch { activityError = error.localizedDescription }
    }

    func clearActivity() {
        reports.removeAll()
        activityError = nil
    }

    func remove(_ location: SkillLocation) async {
        do {
            try await library.moveToTrash(location)
            await reload()
        } catch {
            notification = error.localizedDescription
        }
    }

    private func folderPanel(title: String, prompt: String) -> NSOpenPanel {
        let panel = NSOpenPanel()
        panel.title = title
        panel.prompt = prompt
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.showsHiddenFiles = true
        return panel
    }
}

struct ImportRequest: Identifiable {
    var id: URL { folder }
    let folder: URL
    let manifest: SkillManifest
    let contents: PackageContents
}
