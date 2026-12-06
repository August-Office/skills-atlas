import AppKit
import AtlasCore
import KeyboardShortcuts
import SwiftUI

/// The menu bar item: the library's state at a glance, and the actions people reach for without
/// opening the window. Shown unless turned off in Settings → General.
enum MenuBarSetting {
    static let key = "showsMenuBarExtra"
}

/// The menu bar icon: Home's orb at menu bar size, a dithered disc lit from below under a dark cap.
/// A template image, so macOS tints it for the menu bar. With critical findings, a dot sits at its
/// lower right.
enum MenuBarOrb {
    private struct Key: Hashable { let alert: Bool, points: Int }
    @MainActor private static var images: [Key: NSImage] = [:]

    /// The icon at `points` square, with one- and two-pixel-per-point bitmaps so the dither stays sharp.
    @MainActor static func image(alert: Bool, points: Int = 18) -> NSImage {
        let key = Key(alert: alert, points: points)
        if let cached = images[key] { return cached }
        let image = NSImage(size: NSSize(width: points, height: points))
        for pixels in [points, points * 2] {
            image.addRepresentation(representation(pixels: pixels, points: points, alert: alert))
        }
        image.isTemplate = true
        image.accessibilityDescription = alert ? "Skills Atlas, critical findings" : "Skills Atlas"
        images[key] = image
        return image
    }

    private static func representation(pixels n: Int, points: Int, alert: Bool) -> NSBitmapImageRep {
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: n, pixelsHigh: n, bitsPerSample: 8,
                                   samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                   bytesPerRow: n * 4, bitsPerPixel: 32)!
        rep.size = NSSize(width: points, height: points)
        let data = rep.bitmapData!
        for (index, filled) in cells(n, alert: alert).enumerated() where filled {
            data[index * 4 + 3] = 255
        }
        return rep
    }

    /// One cell per pixel, row by row from the top: true where the icon is drawn.
    nonisolated static func cells(_ n: Int, alert: Bool) -> [Bool] {
        let size = Double(n), radius = size * 0.42
        let dot = (x: size * 0.82, y: size * 0.82, radius: size * 0.17)
        var cells = [Bool](repeating: false, count: n * n)
        for row in 0..<n {
            for column in 0..<n {
                let x = Double(column) + 0.5, y = Double(row) + 0.5
                if alert {
                    let d = hypot(x - dot.x, y - dot.y)
                    if d <= dot.radius { cells[row * n + column] = true; continue }
                    // A clear gap between the dot and the orb, so they read as two shapes.
                    if d <= dot.radius + size * 0.08 { continue }
                }
                let dx = (x - size / 2) / radius, dy = (y - size / 2) / radius
                let r = (dx * dx + dy * dy).squareRoot()
                // Light comes from below: the lower half fills in, the cap above stays dark.
                var light = r <= 1 ? smooth(-0.45, 0.6, dy) : 0
                // A solid rim, so the disc keeps its outline over the dark cap.
                if abs(r - 1) * radius < 0.75 { light = 1 }
                cells[row * n + column] = light > bayer[(row % 4) * 4 + column % 4]
            }
        }
        return cells
    }

    /// 4 × 4 Bayer thresholds, 0...1: coarse enough to show as dither at menu bar size.
    nonisolated private static let bayer: [Double] = [0, 8, 2, 10, 12, 4, 14, 6, 3, 11, 1, 9, 15, 7, 13, 5]
        .map { (Double($0) + 0.5) / 16 }

    nonisolated private static func smooth(_ edge0: Double, _ edge1: Double, _ x: Double) -> Double {
        let t = min(1, max(0, (x - edge0) / (edge1 - edge0)))
        return t * t * (3 - 2 * t)
    }
}

struct MenuBarIcon: View {
    let model: LibraryModel

    var body: some View {
        Image(nsImage: MenuBarOrb.image(alert: (model.healthReport?.countsBySeverity[.critical] ?? 0) > 0))
    }
}

struct MenuBarPanel: View {
    let model: LibraryModel
    let updater: AppUpdater
    private let updates = UpdatesStore.shared
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider().padding(.vertical, AtlasSpace.xs)
            status
            if !recentSkills.isEmpty {
                Divider().padding(.vertical, AtlasSpace.xs)
                sectionLabel("Recently Opened")
                ForEach(recentSkills) { skill in
                    MenuBarRow(icon: "doc.text", title: skill.displayName) { reveal(skill.id) }
                }
            }
            Divider().padding(.vertical, AtlasSpace.xs)
            actions
        }
        .padding(AtlasSpace.xs + 2)
        .frame(width: 300)
        .font(AtlasFont.body)
    }

    // MARK: Sections

    private var header: some View {
        HStack(spacing: AtlasSpace.s) {
            Image(nsImage: MenuBarOrb.image(alert: false, points: 28))
                .renderingMode(.template)
                .foregroundStyle(AtlasColor.ink)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text("Skills Atlas").font(AtlasFont.label)
                Text(summary).font(AtlasFont.caption).foregroundStyle(AtlasColor.muted)
            }
            Spacer(minLength: 0)
            Button { Task { await model.refresh() } } label: {
                if model.showsLoading {
                    ProgressView().controlSize(.small)
                } else {
                    Image(systemName: "arrow.clockwise")
                }
            }
            .buttonStyle(.borderless)
            .disabled(model.loading)
            .help("Refresh Library")
            .accessibilityLabel("Refresh Library")
        }
        .padding(.horizontal, AtlasSpace.s)
        .padding(.vertical, AtlasSpace.xs + 2)
    }

    @ViewBuilder private var status: some View {
        MenuBarRow(icon: LibraryFilter.health.icon, title: "Health", detail: healthDetail.text,
                   detailTint: healthDetail.attention ? AtlasColor.warning : nil, chevron: true) { show(.health) }
        MenuBarRow(icon: "wrench.and.screwdriver", title: "Tidy Up…", detail: tidyUpDetail) {
            showLibrary()
            model.tidyingUp = true
        }
        .disabled(model.presentsSheet || model.tidyUpPlan?.isEmpty != false)
        .help("Review suggested fixes and skills you can reduce to a single copy.")
        MenuBarRow(icon: LibraryFilter.updates.icon, title: "Updates", detail: updatesDetail.text,
                   detailTint: updatesDetail.attention ? AtlasColor.warning : nil, chevron: true) { show(.updates) }
        projectRow
        if model.iCloudEnabled {
            MenuBarRow(icon: "icloud", title: "iCloud", detail: iCloudDetail.text,
                       detailTint: iCloudDetail.attention ? AtlasColor.warning : nil) {
                Task { await model.syncICloud(reloadCatalog: true) }
            }
            .help("Sync Now")
        }
    }

    private var projectRow: some View {
        Menu {
            Button("No Project") { model.activateProject(nil) }
            if !model.projects.isEmpty { Divider() }
            ForEach(model.projects) { status in
                Button {
                    model.activateProject(status.id)
                } label: {
                    if status.id == model.activeProjectID {
                        Label(status.project.name, systemImage: "checkmark")
                    } else {
                        Text(status.project.name)
                    }
                }
                .disabled(!status.availability.isAvailable)
            }
            Divider()
            Button("Add Project…") {
                activate()
                model.chooseProject()
            }
        } label: {
            MenuBarRowLabel(icon: "folder", title: "Project",
                            detail: activeProject?.project.name ?? "None", chevron: true)
        }
        .menuStyle(.button)
        .menuIndicator(.hidden)
        .buttonStyle(MenuBarRowStyle())
    }

    @ViewBuilder private var actions: some View {
        MenuBarRow(icon: "magnifyingglass", title: "Quick Find…", shortcut: quickFindShortcut) {
            close()
            QuickFind.shared.show()
        }
        MenuBarRow(icon: "plus", title: "New Skill…") {
            showLibrary()
            model.creatingSkill = true
        }
        .disabled(model.presentsSheet)
        MenuBarRow(icon: "point.3.connected.trianglepath.dotted", title: "Connect Agents…") { settings(tab: "mcp") }
        if updater.canCheckForUpdates {
            MenuBarRow(icon: "arrow.down.app", title: "Check for App Updates…") {
                activate()
                updater.checkForUpdates()
            }
            .disabled(model.holdsUpdatePrompt)
        }
        Divider().padding(.vertical, AtlasSpace.xs)
        MenuBarRow(icon: "macwindow", title: "Open Skills Atlas") { showLibrary() }
        MenuBarRow(icon: "gearshape", title: "Settings…", shortcut: "⌘,") { settings(tab: nil) }
        MenuBarRow(icon: "power", title: "Quit Skills Atlas", shortcut: "⌘Q") { NSApp.terminate(nil) }
    }

    private func sectionLabel(_ text: String) -> some View {
        Text(text)
            .font(AtlasFont.compactLabel)
            .foregroundStyle(AtlasColor.muted)
            .padding(.horizontal, AtlasSpace.s)
            .padding(.top, AtlasSpace.xs)
            .padding(.bottom, 2)
            .accessibilityAddTraits(.isHeader)
    }

    // MARK: What the rows say

    private var summary: String {
        guard model.hasLoaded else { return "Reading your library…" }
        let skills = model.skills.filter { !$0.isCacheOnly }.count
        // Agents found on this Mac, as in the sidebar: most agents read the shared folder, so
        // "agents with skills" would count nearly every agent Atlas supports.
        let agents = model.relevantAgents.count
        return "\(skills) \(skills == 1 ? "skill" : "skills") · \(agents) \(agents == 1 ? "agent" : "agents")"
    }

    private var healthDetail: (text: String, attention: Bool) {
        guard let report = model.healthReport else { return ("Checking…", false) }
        let counts = report.countsBySeverity
        let critical = counts[.critical] ?? 0, warnings = counts[.warning] ?? 0
        var parts: [String] = []
        if critical > 0 { parts.append("\(critical) critical") }
        if warnings > 0 { parts.append("\(warnings) \(warnings == 1 ? "warning" : "warnings")") }
        return parts.isEmpty ? ("No problems", false) : (parts.joined(separator: " · "), true)
    }

    private var tidyUpDetail: String {
        guard let plan = model.tidyUpPlan else { return "Checking…" }
        return plan.isEmpty ? "Nothing to tidy" : plan.summary
    }

    private var updatesDetail: (text: String, attention: Bool) {
        let count = model.outdatedSkillIDs.count
        if count > 0 { return ("\(count) available", true) }
        if updates.checking { return ("Checking…", false) }
        guard let checkedAt = updates.checkedAt else { return ("Not checked", false) }
        return ("Up to date, \(checkedAt.formatted(.relative(presentation: .named)))", false)
    }

    private var iCloudDetail: (text: String, attention: Bool) {
        if model.iCloudError != nil { return ("Couldn’t sync", true) }
        if model.iCloudSyncing { return ("Syncing…", false) }
        guard let report = model.iCloudReport else { return ("Waiting to sync", false) }
        if report.downloading > 0 { return ("Downloading \(report.downloading)", false) }
        if !report.conflicts.isEmpty { return ("\(report.conflicts.count) to resolve", true) }
        if !report.issues.isEmpty { return ("\(report.issues.count) \(report.issues.count == 1 ? "issue" : "issues")", true) }
        return ("\(report.count) \(report.count == 1 ? "skill" : "skills") synced", model.iCloudNeedsAttention)
    }

    private var activeProject: ProjectStatus? {
        model.projects.first { $0.id == model.activeProjectID }
    }

    private var recentSkills: [Skill] {
        let byID = Dictionary(model.skills.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return model.recentlyOpened.sorted { $0.value > $1.value }.lazy.compactMap { byID[$0.key] }.prefix(4).map { $0 }
    }

    private var quickFindShortcut: String? {
        KeyboardShortcuts.getShortcut(for: .quickFind)?.description
    }

    // MARK: Actions

    private func show(_ filter: LibraryFilter) {
        showLibrary()
        model.revealFilter = filter
    }

    private func reveal(_ skillID: String) {
        showLibrary()
        model.revealSkillID = skillID
    }

    private func showLibrary() {
        close()
        QuickFind.shared.showLibrary()
    }

    private func settings(tab: String?) {
        if let tab { UserDefaults.standard.set(tab, forKey: "settingsTab") }
        close()
        activate()
        openSettings()
    }

    private func activate() {
        NSApp.activate(ignoringOtherApps: true)
    }

    /// Closes the panel. SwiftUI's menu bar window has no dismiss action of its own.
    private func close() {
        NSApp.windows.first { $0.isVisible && String(describing: type(of: $0)).contains("MenuBarExtra") }?.orderOut(nil)
    }
}

// MARK: - Rows

private struct MenuBarRow: View {
    let icon: String
    let title: String
    var detail: String?
    var detailTint: Color?
    var shortcut: String?
    var chevron = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            MenuBarRowLabel(icon: icon, title: title, detail: detail, detailTint: detailTint,
                            shortcut: shortcut, chevron: chevron)
        }
        .buttonStyle(MenuBarRowStyle())
    }
}

private struct MenuBarRowLabel: View {
    let icon: String
    let title: String
    var detail: String?
    var detailTint: Color?
    var shortcut: String?
    var chevron = false

    var body: some View {
        HStack(spacing: AtlasSpace.s) {
            Image(systemName: icon)
                .frame(width: 16)
                .foregroundStyle(AtlasColor.muted)
                .accessibilityHidden(true)
            Text(title)
                .lineLimit(1)
            Spacer(minLength: AtlasSpace.s)
            if let detail {
                Text(detail)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .foregroundStyle(detailTint ?? AtlasColor.muted)
            }
            if let shortcut {
                Text(shortcut).foregroundStyle(AtlasColor.muted)
            }
            if chevron {
                Image(systemName: "chevron.right")
                    .font(AtlasIcon.chevron)
                    .foregroundStyle(AtlasColor.muted)
                    .accessibilityHidden(true)
            }
        }
        .contentShape(Rectangle())
    }
}

/// A menu-like row: highlighted under the pointer, dimmed when disabled.
private struct MenuBarRowStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        MenuBarRowBody(configuration: configuration)
    }

    private struct MenuBarRowBody: View {
        let configuration: Configuration
        @State private var hovered = false
        @Environment(\.isEnabled) private var isEnabled

        var body: some View {
            configuration.label
                .padding(.horizontal, AtlasSpace.s)
                .padding(.vertical, 5)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: AtlasRadius.control, style: .continuous)
                        .fill(hovered && isEnabled ? AtlasColor.selected : .clear)
                )
                .opacity(isEnabled ? (configuration.isPressed ? 0.7 : 1) : 0.45)
                .onHover { hovered = $0 }
        }
    }
}
