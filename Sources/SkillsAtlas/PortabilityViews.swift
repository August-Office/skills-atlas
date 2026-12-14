import AppKit
import AtlasCore
import SwiftUI

/// What a plan review sheet is reviewing. Collections and imports let the person pick where to install.
enum PlanRequest: Identifiable {
    case collection(SkillCollection)
    case imported(CollectionImport)
    case restore(RestorePreparation)

    var id: String {
        switch self {
        case .collection(let collection): "collection-\(collection.id)"
        case .imported(let imported): "import-\(imported.id)"
        case .restore(let restore): "restore-\(restore.id)"
        }
    }
}

/// Smaller portability sheets: exporting or copying one skill, adding it to a collection, and
/// reviewing a project's lockfile.
enum PortabilitySheet: Identifiable {
    case exportSkill(Skill)
    case copyToProject(Skill)
    case addToCollection(Skill)
    /// The lockfile Atlas would write, and the one already in the project, if any.
    case writeLockfile(Project, ProjectLockfile, existing: ProjectLockfile?)
    case lockfileReport(Project, LockfileReport, hasLockfile: Bool)
    case checkWorkflow(Project, existing: Bool)

    var id: String {
        switch self {
        case .exportSkill(let skill): "export-\(skill.id)"
        case .copyToProject(let skill): "copy-\(skill.id)"
        case .addToCollection(let skill): "collect-\(skill.id)"
        case .writeLockfile(let project, _, _): "lock-\(project.id)"
        case .lockfileReport(let project, _, _): "verify-\(project.id)"
        case .checkWorkflow(let project, _): "check-\(project.id)"
        }
    }
}

/// File menu commands for export, import, collections and backups.
struct PortabilityCommands: Commands {
    let model: LibraryModel

    private var selectedSkill: Skill? { model.skills.first { $0.id == model.selectedSkillID } }

    var body: some Commands {
        CommandGroup(after: .importExport) {
            portabilityCommands.disabled(model.presentsSheet)
        }
    }

    @ViewBuilder
    private var portabilityCommands: some View {
        Button("Collections…") { if !model.presentsSheet { model.showingCollections = true } }
            .keyboardShortcut("k", modifiers: [.command, .shift])
        Button("Import Collection…") { model.importCollection() }
        Button("Compare Skills Across Projects…") { model.showingMatrix = true }
        Divider()
        Button("Export Library Inventory…") { model.exportInventory() }
        Button("Export Skill…") {
            if let skill = selectedSkill { model.portabilitySheet = .exportSkill(skill) }
        }
        .disabled(selectedSkill == nil)
        Divider()
        Button("Back Up Atlas-Installed Skills…") { model.backUpManagedSkills() }
        Button("Restore from Backup…") { model.restoreBackup() }
    }
}

extension LibraryModel {
    func chooseFolder(_ prompt: String, message: String) -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.prompt = prompt
        panel.message = message
        return panel.runModal() == .OK ? panel.url : nil
    }

    private func chooseFile(_ prompt: String, message: String) -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.prompt = prompt
        panel.message = message
        return panel.runModal() == .OK ? panel.url : nil
    }

    /// Saved projects whose folders are there now.
    var availableProjects: [Project] {
        let available = projects.filter(\.availability.isAvailable).map(\.project)
        #if DEBUG
        if let fixture = SnapshotFixture.project { return available + [fixture] }
        #endif
        return available
    }

    /// Let the scan recheck availability so disconnected projects are reported and
    /// reconnected projects return even if the sidebar still has an old status.
    func scanAllProjects() async -> ProjectCatalog {
        var saved = projects.map(\.project)
        #if DEBUG
        if let fixture = SnapshotFixture.project { saved.append(fixture) }
        #endif
        return await library.scan(projects: saved)
    }

    func exportInventory() {
        let panel = NSSavePanel()
        panel.title = "Export Library Inventory"
        panel.message = "Save the inventory as JSON and Markdown. Both files list your skills and omit their contents."
        panel.prompt = "Export"
        panel.allowedContentTypes = [.json]
        panel.canCreateDirectories = true
        panel.nameFieldStringValue = "Skills Atlas Inventory \(Date().formatted(.iso8601.year().month().day()))"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let directory = url.deletingLastPathComponent()
        let base = url.deletingPathExtension().lastPathComponent
        Task {
            do {
                let catalog = await scanAllProjects()
                let urls = try await library.exportInventory(catalog, to: directory, baseName: base)
                if !catalog.issues.isEmpty || !catalog.unavailable.isEmpty {
                    notification = "Exported a partial inventory. The report lists the folders Atlas couldn’t check."
                }
                NSWorkspace.shared.activateFileViewerSelecting(urls)
            } catch { notification = error.localizedDescription }
        }
    }

    func importCollection() {
        guard let file = chooseFile("Review", message: "Choose a .atlascollection file or .atlascollection.zip bundle. Nothing is installed until you review it.")
        else { return }
        Task {
            do { planRequest = .imported(try await library.prepareCollectionImport(from: file)) }
            catch { notification = error.localizedDescription }
        }
    }

    func backUpManagedSkills() {
        guard let folder = chooseFolder("Back Up Here", message: "Atlas writes a dated zip of every skill it installed, with a manifest.")
        else { return }
        Task {
            do {
                let archive = try await library.backupManagedSkills(to: folder)
                NSWorkspace.shared.activateFileViewerSelecting([archive])
            } catch { notification = error.localizedDescription }
        }
    }

    func restoreBackup() {
        guard let file = chooseFile("Review", message: "Choose a Skills Atlas backup to review the skills you can restore.")
        else { return }
        Task {
            do { planRequest = .restore(try await library.prepareRestore(from: file)) }
            catch { notification = error.localizedDescription }
        }
    }

    /// Shows what the lockfile will contain. It's written only from that sheet.
    func writeLockfile(for project: Project) {
        Task {
            do {
                let lockfile = try await library.generateLockfile(project: project.url)
                let existing = try await library.readLockfile(project: project.url)
                portabilitySheet = .writeLockfile(project, lockfile, existing: existing)
            } catch { notification = error.localizedDescription }
        }
    }

    /// Shows the workflow first. It's written only from that sheet.
    func addCheckWorkflow(for project: Project) {
        let existing = FileManager.default.fileExists(atPath: project.url.appending(path: CheckWorkflow.relativePath).path)
        portabilitySheet = .checkWorkflow(project, existing: existing)
    }

    func verifyLockfile(for project: Project) {
        Task {
            do {
                let hasLockfile = try await library.readLockfile(project: project.url) != nil
                let report = try await library.verifyLockfile(project: project.url)
                portabilitySheet = .lockfileReport(project, report, hasLockfile: hasLockfile)
            } catch { notification = error.localizedDescription }
        }
    }
}

/// Presents whichever portability sheet the model asks for.
struct PortabilitySheetView: View {
    let sheet: PortabilitySheet
    let model: LibraryModel

    var body: some View {
        switch sheet {
        case .exportSkill(let skill): ExportSkillSheet(skill: skill, model: model)
        case .copyToProject(let skill): CopyToProjectSheet(skill: skill, model: model)
        case .addToCollection(let skill): AddToCollectionSheet(skill: skill, model: model)
        case .writeLockfile(let project, let lockfile, let existing):
            WriteLockfileSheet(project: project, lockfile: lockfile, existing: existing, model: model)
        case .lockfileReport(let project, let report, let hasLockfile):
            LockfileReportSheet(project: project, report: report, hasLockfile: hasLockfile, model: model)
        case .checkWorkflow(let project, let existing):
            CheckWorkflowSheet(project: project, existing: existing)
        }
    }
}

/// Title, content and a button row, in the house sheet style.
struct PortabilitySheetFrame<Content: View, Buttons: View>: View {
    let title: String
    var subtitle: String?
    var width: CGFloat = 560
    @ViewBuilder let content: Content
    @ViewBuilder let buttons: Buttons

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .atlasHeading()
                    .tracking(-0.5)
                    .accessibilityAddTraits(.isHeader)
                if let subtitle {
                    Text(subtitle)
                        .foregroundStyle(AtlasColor.muted)
                        .lineLimit(2)
                        .truncationMode(.middle)
                        .copyable(subtitle)
                }
            }
            content
            AtlasDivider()
            HStack(spacing: 8) { buttons }
                .buttonStyle(AtlasButtonStyle())
        }
        .font(AtlasFont.body)
        .foregroundStyle(AtlasColor.ink)
        .padding(AtlasSpace.sheet)
        .frame(width: width)
        .background(AtlasColor.canvas)
    }
}

/// Picks one copy of a skill when its copies differ. Shows nothing when they're all the same.
struct SkillCopyPicker: View {
    let skill: Skill
    @Binding var selection: String

    static func defaultCopy(_ skill: Skill) -> SkillLocation? {
        skill.activeLocations.first { $0.scope == .personal } ?? skill.activeLocations.first
    }

    var body: some View {
        if skill.needsCopyReview {
            Picker("Copy", selection: $selection) {
                ForEach(skill.activeLocations) { location in
                    Text(abbreviatedPath(location.folder) + (location.manifest.version.map { "  v\($0)" } ?? ""))
                        .tag(location.id)
                }
            }
            .help("Choose which copy to use.")
        }
    }
}

func abbreviatedPath(_ url: URL) -> String {
    abbreviatedPath(url.path)
}

func abbreviatedPath(_ path: String) -> String {
    (path as NSString).abbreviatingWithTildeInPath
}

func shortFingerprint(_ fingerprint: String?) -> String {
    guard let fingerprint else { return "None" }
    return String(fingerprint.dropFirst("sha256:".count).prefix(10))
}

#if DEBUG
/// A project folder for snapshots, from `ATLAS_SNAPSHOT_PROJECT`. Shown in project pickers and the
/// matrix during snapshot runs only, and never saved to the project list.
@MainActor
enum SnapshotFixture {
    static let project: Project? = SnapshotCapture.folder == nil ? nil
        : ProcessInfo.processInfo.environment["ATLAS_SNAPSHOT_PROJECT"].map {
            Project(name: URL(fileURLWithPath: $0).lastPathComponent, path: $0)
        }
}
#endif
