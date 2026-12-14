#if DEBUG
import AppKit
import AtlasCore
import SwiftUI

extension LibraryView {
    /// Portability sheets at both window widths, light and dark. Plans are computed, never run.
    /// Set `ATLAS_SNAPSHOT_PROJECT` to a fixture project folder for the lockfile and copy sheets.
    private func runPortabilitySnapshots() async {
        let fixture = SnapshotFixture.project
        filter = .all
        let sample = model.skills.filter { !$0.isCacheOnly }
        model.selectedSkillID = sample.first?.id
        let collection = SkillCollection(name: "Web Project Starter",
                                         items: sample.prefix(5).compactMap { $0.activeLocations.first.map(SkillCollection.Item.init) })
        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            NSApp.appearance = NSAppearance(named: appearance)
            let mode = appearance == .aqua ? "light" : "dark"
            for width in [920.0, 1180] {
                SnapshotCapture.prepareWindow(width: width, height: 770)
                func show(_ name: String, wait: Double = 1.2, open: () -> Void, close: () -> Void) async {
                    open()
                    await SnapshotCapture.settle(wait)
                    SnapshotCapture.capture("portability-\(mode)-\(Int(width))-\(name)")
                    close()
                    await SnapshotCapture.settle(0.6)
                }
                await show("matrix", wait: 4, open: { model.showingMatrix = true }, close: { model.showingMatrix = false })
                await show("collections", open: { model.showingCollections = true }, close: { model.showingCollections = false })
                await show("plan", wait: 2, open: { model.planRequest = .collection(collection) }, close: { model.planRequest = nil })
                if let skill = sample.first {
                    await show("export", open: { model.portabilitySheet = .exportSkill(skill) }, close: { model.portabilitySheet = nil })
                    await show("collect", open: { model.portabilitySheet = .addToCollection(skill) }, close: { model.portabilitySheet = nil })
                    await show("copy", open: { model.portabilitySheet = .copyToProject(skill) }, close: { model.portabilitySheet = nil })
                }
                if let fixture {
                    guard let lockfile = try? await model.library.generateLockfile(project: fixture.url) else { continue }
                    let existing = try? await model.library.readLockfile(project: fixture.url)
                    await show("lockfile", open: { model.portabilitySheet = .writeLockfile(fixture, lockfile, existing: existing ?? nil) },
                               close: { model.portabilitySheet = nil })
                    if let report = try? await model.library.verifyLockfile(project: fixture.url) {
                        await show("verify", open: { model.portabilitySheet = .lockfileReport(fixture, report, hasLockfile: existing != nil) },
                                   close: { model.portabilitySheet = nil })
                    }
                }
            }
        }
    }
}

extension LibraryView {
    /// Health, the Security tab and the install review, at the narrowest and a wide window, light and dark.
    private func runHealthSnapshots() async {
        // The Library actor runs reviews one at a time anyway.
        var reviews: [(Skill, SecurityReview?)] = []
        for skill in model.skills where !skill.isCacheOnly {
            reviews.append((skill, try? await model.library.securityReview(folder: skill.locations[0].folder)))
        }
        let flagged = reviews.max { ($0.1?.highestSeverity?.rawValue ?? -1) < ($1.1?.highestSeverity?.rawValue ?? -1) }?.0
        let clean = reviews.first { $0.1?.findings.isEmpty == true }?.0
        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            NSApp.appearance = NSAppearance(named: appearance)
            let mode = appearance == .aqua ? "light" : "dark"
            for width in [920.0, 1180] {
                SnapshotCapture.prepareWindow(width: width, height: 760)
                filter = .health
                await SnapshotCapture.settle(width == 920 && mode == "light" ? 8 : 1.5)
                SnapshotCapture.capture("health-\(mode)-\(Int(width))")
                filter = .all
                for (name, skill) in [("flagged", flagged), ("clean", clean)] {
                    guard let skill else { continue }
                    model.selectedSkillID = skill.id
                    model.inspectorTab = .security
                    await SnapshotCapture.settle(1.5)
                    SnapshotCapture.capture("security-\(name)-\(mode)-\(Int(width))")
                }
                model.inspectorTab = .overview
            }
            // ATLAS_SNAPSHOT_REVIEW points at a fixture package, to show critical findings in the sheet.
            let reviewFolder = ProcessInfo.processInfo.environment["ATLAS_SNAPSHOT_REVIEW"]
                .map { URL(fileURLWithPath: $0, isDirectory: true) } ?? flagged?.locations[0].folder
            if let reviewFolder {
                model.reviewImport(folder: reviewFolder)
                await SnapshotCapture.settle(2)
                SnapshotCapture.capture("install-review-\(mode)")
                model.importing = nil
                await SnapshotCapture.settle(0.6)
            }
        }
        SnapshotCapture.prepareWindow()
    }

    /// Walks every screen and writes PNGs when `ATLAS_SNAPSHOTS` is set. `ATLAS_SNAPSHOT_ONLY`
    /// picks one mode: promo, health, settings, welcome, command, cache-review, bulk, sidebar, narrow, installers,
    /// portability or light. Quits when done. `scripts/snapshots.sh` runs a fixed set of them against a fixture library.
    func runSnapshots() async {
        guard SnapshotCapture.folder != nil else { return }
        let only = ProcessInfo.processInfo.environment["ATLAS_SNAPSHOT_ONLY"]
        // Modes that draw one appearance start in the one `ATLAS_SNAPSHOT_APPEARANCE` names (light or dark).
        if let name = ProcessInfo.processInfo.environment["ATLAS_SNAPSHOT_APPEARANCE"] {
            NSApp.appearance = NSAppearance(named: name == "dark" ? .darkAqua : .aqua)
        }
        if only == "promo" {
            // No programmatic resize: on a fresh window it can leave the sidebar undrawn.
            SnapshotCapture.prepareWindow(resize: false)
            while !model.hasLoaded { await SnapshotCapture.settle(0.2) }
            await runPromoSnapshots()
            NSApp.terminate(nil)
            return
        }
        SnapshotCapture.prepareWindow()
        while !model.hasLoaded { await SnapshotCapture.settle(0.2) }
        if only == "matrix" {
            SnapshotCapture.prepareWindow(width: 920, height: 770)
            model.showingMatrix = true
            await SnapshotCapture.settle(2)
            SnapshotCapture.capture("matrix")
            if FixtureMode.isActive, let sheet = NSApp.windows.first(where: { $0.isVisible && $0.sheetParent != nil }) {
                SnapshotCapture.click(x: 280, yFromTop: 183, in: sheet)
                await SnapshotCapture.settle(0.7)
                SnapshotCapture.capture("matrix-detail")
            }
            model.showingMatrix = false
            await SnapshotCapture.settle(0.6)
            NSApp.terminate(nil)
            return
        }
        if only == "health" {
            await runHealthSnapshots()
            NSApp.terminate(nil)
            return
        }
        if only == "settings" {
            // Open the app's own Settings scene, so the window is the one people use.
            let previous = NSApp.windows.filter(\.isVisible)
            UserDefaults.standard.set(SettingsTab.general.rawValue, forKey: SettingsTab.key)
            openSnapshotSettings()
            for _ in 0..<50 {
                if NSApp.windows.contains(where: { $0.isVisible && !previous.contains($0) && $0.canBecomeKey }) { break }
                await SnapshotCapture.settle(0.1)
            }
            guard let settings = NSApp.windows.first(where: { $0.isVisible && !previous.contains($0) && $0.canBecomeKey }) else {
                preconditionFailure("The Settings scene did not open")
            }
            previous.forEach { $0.orderOut(nil) }
            settings.makeKeyAndOrderFront(nil)
            for tab in SettingsTab.allCases {
                UserDefaults.standard.set(tab.rawValue, forKey: SettingsTab.key)
                await SnapshotCapture.settle(1)
                SnapshotCapture.capture("settings-\(tab.rawValue)")
            }
            NSApp.terminate(nil)
            return
        }
        if only == "mcp" {
            // Settings → MCP against the fixture home, then the Atlas Check workflow sheet.
            // Hosted in its own window: a snapshot run can't always open the Settings scene.
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 640, height: 640),
                                  styleMask: [.titled], backing: .buffered, defer: false)
            window.title = "MCP"
            window.contentView = NSHostingView(rootView: MCPSettingsView(model: model).font(AtlasFont.body).frame(width: 640, height: 640))
            let hidden = NSApp.windows.filter { $0.isVisible && $0 != window }
            hidden.forEach { $0.orderOut(nil) }
            window.center()
            window.makeKeyAndOrderFront(nil)
            await SnapshotCapture.settle(2)
            SnapshotCapture.capture("settings-mcp")
            window.orderOut(nil)
            hidden.forEach { $0.orderFront(nil) }
            if let fixture = SnapshotFixture.project {
                SnapshotCapture.prepareWindow(width: 1180, height: 770)
                model.portabilitySheet = .checkWorkflow(fixture, existing: false)
                await SnapshotCapture.settle(1.5)
                SnapshotCapture.capture("check-workflow")
            }
            NSApp.terminate(nil)
            return
        }
        if only == "healthfix" {
            // Health with its Fix buttons, then the fix sheet for everything fixable, in a window of
            // its own: a snapshot run can't click Fix.
            while model.healthReport == nil { await SnapshotCapture.settle(0.2) }
            filter = .health
            await SnapshotCapture.settle(6)
            SnapshotCapture.capture("healthfix-health")
            let items = model.healthReport?.items ?? []
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 640, height: 600),
                                  styleMask: [.titled], backing: .buffered, defer: false)
            window.contentView = NSHostingView(rootView: HealthFixSheet(request: HealthFixRequest(items: items), model: model))
            let hidden = NSApp.windows.filter { $0.isVisible && $0 != window }
            hidden.forEach { $0.orderOut(nil) }
            window.setContentSize(NSSize(width: 640, height: 600))
            window.center()
            window.makeKeyAndOrderFront(nil)
            await SnapshotCapture.settle(4)
            SnapshotCapture.capture("healthfix-sheet")
            if let skill = model.skills.first(where: { $0.keepOneCopyPlan() != nil }) {
                window.contentView = NSHostingView(rootView: KeepOneCopySheet(skill: skill, model: model))
                window.setContentSize(NSSize(width: 600, height: 640))
                await SnapshotCapture.settle(2)
                SnapshotCapture.capture("healthfix-keep-one-copy")
            }
            NSApp.terminate(nil)
            return
        }
        if only == "tidyup" {
            // Home's Tidy Up row, the review sheet, and the restart reminder with sample running agents.
            while model.tidyUpPlan == nil { await SnapshotCapture.settle(0.2) }
            filter = .home
            await SnapshotCapture.settle(2)
            SnapshotCapture.capture("tidyup-home")
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 640, height: 600),
                                  styleMask: [.titled], backing: .buffered, defer: false)
            window.contentView = NSHostingView(rootView: TidyUpSheet(model: model))
            let hidden = NSApp.windows.filter { $0.isVisible && $0 != window }
            hidden.forEach { $0.orderOut(nil) }
            window.setContentSize(NSSize(width: 640, height: 600))
            window.center()
            window.makeKeyAndOrderFront(nil)
            await SnapshotCapture.settle(4)
            SnapshotCapture.capture("tidyup-sheet")
            let sample = [RunningAgent(agent: .claude, name: "Claude Code", app: nil),
                          RunningAgent(agent: .cursor, name: "Grok Build", app: URL(fileURLWithPath: "/Applications/Cursor.app"))]
            window.contentView = NSHostingView(rootView: RestartReminder(agents: [.claude, .cursor], model: model, known: sample)
                .padding(AtlasSpace.sheet).frame(width: 520).background(AtlasColor.canvas))
            window.setContentSize(NSSize(width: 520, height: 180))
            await SnapshotCapture.settle(1)
            SnapshotCapture.capture("tidyup-reminder")
            NSApp.terminate(nil)
            return
        }
        if only == "menubar" {
            // The menu bar panel in both appearances, hosted in a window: the real one opens only
            // from a click on the status item.
            while model.healthReport == nil { await SnapshotCapture.settle(0.2) }
            let hidden = NSApp.windows.filter { $0.isVisible }
            hidden.forEach { $0.orderOut(nil) }
            for appearance in [NSAppearance.Name.aqua, .darkAqua] {
                NSApp.appearance = NSAppearance(named: appearance)
                let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 400),
                                      styleMask: [.titled], backing: .buffered, defer: false)
                window.title = "Menu Bar"
                let host = NSHostingView(rootView: MenuBarPanel(model: model, updater: AppUpdater())
                    .background(AtlasColor.chrome))
                window.contentView = host
                window.setContentSize(host.fittingSize)
                window.center()
                window.makeKeyAndOrderFront(nil)
                await SnapshotCapture.settle(1.5)
                SnapshotCapture.capture("menubar-\(appearance == .aqua ? "light" : "dark")")
                window.orderOut(nil)
            }
            NSApp.terminate(nil)
            return
        }
        if only == "command", let command = ProcessInfo.processInfo.environment["ATLAS_SNAPSHOT_COMMAND"] {
            // Pastes a Skills CLI command into Discover. Lists the source over the network once.
            filter = .home
            SourceBrowser.shared.address = command
            await SourceBrowser.shared.listAddress()
            await SnapshotCapture.settle(1.5)
            SnapshotCapture.capture("command-discover")
            NSApp.terminate(nil)
            return
        }
        if only == "orb" {
            // The Home orb lit from several pointer directions, near and far, in both appearances.
            let poses: [(String, CGVector, CGFloat)] = [
                ("rest", OrbMotion.restDirection, 0), ("left", CGVector(dx: -1, dy: 0), 0.6),
                ("top-right", CGVector(dx: 0.7, dy: -0.7), 0.3), ("up-near", CGVector(dx: 0, dy: -1), 1),
            ]
            // The breath at both ends, and a full lean to the right.
            let extras: [(String, AtlasOrb)] = [
                ("inhale", AtlasOrb(pulse: -1)), ("exhale", AtlasOrb(pulse: 1)),
                ("lean-right", AtlasOrb(direction: CGVector(dx: 1, dy: 0), glow: 0.3, lean: CGVector(dx: OrbMotion.maxLean, dy: 0))),
            ]
            for (name, orb) in extras {
                let view = orb.foregroundStyle(AtlasColor.ink.opacity(0.85)).padding(12).background(Color.white)
                    .environment(\.colorScheme, .light)
                let renderer = ImageRenderer(content: view)
                renderer.scale = 2
                if let image = renderer.nsImage, let tiff = image.tiffRepresentation,
                   let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]),
                   let folder = SnapshotCapture.folder {
                    try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                    try? png.write(to: folder.appending(path: "orb-\(name).png"))
                }
            }
            for scheme in [ColorScheme.light, .dark] {
                for (name, direction, glow) in poses {
                    let view = AtlasOrb(direction: direction, glow: glow)
                        .foregroundStyle(AtlasColor.ink.opacity(0.85))
                        .padding(12)
                        .background(scheme == .dark ? Color(white: 0.04) : .white)
                        .environment(\.colorScheme, scheme)
                    let renderer = ImageRenderer(content: view)
                    renderer.scale = 2
                    if let image = renderer.nsImage, let tiff = image.tiffRepresentation,
                       let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]),
                       let folder = SnapshotCapture.folder {
                        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                        try? png.write(to: folder.appending(path: "orb-\(scheme == .dark ? "dark" : "light")-\(name).png"))
                    }
                }
            }
            // Geist Mono in Atlas's backticked messages and in Markdown inline code.
            let sample = VStack(alignment: .leading, spacing: 12) {
                Text(atlasMessage: "The specification requires `name` to match the folder name (`taste-skill`).")
                    .font(AtlasFont.caption)
                MarkdownDocument(source: "Run `npx skills add owner/repo`, then open **SKILL.md**.")
            }
            .padding(16).frame(width: 520, alignment: .leading).background(Color.white)
            .environment(\.colorScheme, .light)
            let sampleRenderer = ImageRenderer(content: sample)
            sampleRenderer.scale = 2
            if let image = sampleRenderer.nsImage, let tiff = image.tiffRepresentation,
               let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]),
               let folder = SnapshotCapture.folder {
                try? png.write(to: folder.appending(path: "mono-sample.png"))
            }
            // The iCloud popover as it opens, before sync is on.
            let popover = ICloudSyncPopover(model: model).environment(\.colorScheme, .light)
            let renderer = ImageRenderer(content: popover)
            renderer.scale = 2
            if let image = renderer.nsImage, let tiff = image.tiffRepresentation,
               let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]),
               let folder = SnapshotCapture.folder {
                try? png.write(to: folder.appending(path: "icloud-popover.png"))
            }
            NSApp.terminate(nil)
            return
        }
        // Snapshot modes owned by feature files: QuickFind.swift and CodeHighlight.swift.
        if only == "quickfind" {
            await runQuickFindSnapshots()
            NSApp.terminate(nil)
            return
        }
        if only == "welcome" {
            await runWelcomeSnapshots()
            NSApp.terminate(nil)
            return
        }
        if only == "whatsnew" {
            filter = .all
            for appearance in [NSAppearance.Name.aqua, .darkAqua] {
                NSApp.appearance = NSAppearance(named: appearance)
                model.whatsNew = .sample
                await SnapshotCapture.settle(2)
                SnapshotCapture.capture("whatsnew-\(appearance == .aqua ? "light" : "dark")")
                model.whatsNew = nil
                await SnapshotCapture.settle(0.8)
            }
            NSApp.terminate(nil)
            return
        }
        if only == "highlight" {
            await runHighlightSnapshots()
            NSApp.terminate(nil)
            return
        }
        if only == "breath" {
            // Home three times, 0.6 s apart: the aura should differ between frames while it breathes.
            filter = .home
            await SnapshotCapture.settle(2)
            for frame in 0..<3 {
                SnapshotCapture.capture("breath-\(frame)")
                await SnapshotCapture.settle(0.6)
            }
            NSApp.terminate(nil)
            return
        }
        if only == "activity" {
            // Activity with a chart tooltip open on the busiest day, light and dark.
            await model.scanActivity()
            let busiest = model.activitySummary?.daily().max { $0.counts.observed < $1.counts.observed }?.day
            ActivityView.snapshotHoveredDay = busiest
            for appearance in [NSAppearance.Name.aqua, .darkAqua] {
                NSApp.appearance = NSAppearance(named: appearance)
                filter = .home
                await SnapshotCapture.settle(0.5)
                filter = .activity
                await SnapshotCapture.settle(1.5)
                SnapshotCapture.capture("activity-\(appearance == .aqua ? "light" : "dark")")
            }
            NSApp.terminate(nil)
            return
        }
        if only == "tour" {
            // Every screen once, for a polish pass: each inspector tab, then the other pages.
            filter = .all
            model.selectedSkillID = model.skills.first { $0.manifest.name == "alignment" }?.id ?? model.skills.first?.id
            for tab in InspectorTab.allCases {
                model.inspectorTab = tab
                await SnapshotCapture.settle(tab == .security ? 3 : 1.2)
                SnapshotCapture.capture("tour-tab-\(tab.rawValue.lowercased())")
            }
            model.inspectorTab = .overview
            for page in [LibraryFilter.favourites, .variants, .cache, .updates] {
                filter = page
                await SnapshotCapture.settle(page == .cache ? 3 : 1.2)
                SnapshotCapture.capture("tour-page-\(page.title.lowercased().replacingOccurrences(of: " ", with: "-"))")
            }
            NSApp.terminate(nil)
            return
        }
        if only == "routes" {
            // Each Install-menu route into Home, arriving from another page, then a plain visit after them.
            func arrive(_ name: String, _ request: HomeRequest?, focusSource: Bool = false) async {
                filter = .activity
                await SnapshotCapture.settle(0.8)
                if focusSource { SourceBrowser.shared.focusPending = true }
                filter = .home
                homeRequest = request
                await SnapshotCapture.settle(1.6)
                SnapshotCapture.capture("route-\(name)")
            }
            await arrive("find-on-skills-sh", .searchSkillsSh)
            await arrive("from-a-link", .showSources, focusSource: true)
            await arrive("plain-visit-after", nil)
            NSApp.terminate(nil)
            return
        }
        if only == "home" {
            // Home and the library in both appearances, to check the sidebar and toolbar read as one surface.
            for appearance in [NSAppearance.Name.aqua, .darkAqua] {
                NSApp.appearance = NSAppearance(named: appearance)
                let mode = appearance == .aqua ? "light" : "dark"
                for width in [920.0, 1240] {
                    SnapshotCapture.prepareWindow(width: width, height: 800)
                    filter = .home
                    await SnapshotCapture.settle(1.6)
                    SnapshotCapture.capture("home-\(mode)-\(Int(width))")
                }
                filter = .all
                model.selectedSkillID = model.skills.first?.id
                await SnapshotCapture.settle(1.2)
                SnapshotCapture.capture("library-\(mode)")
                recentOnly = true
                await SnapshotCapture.settle(1)
                SnapshotCapture.capture("library-recent-\(mode)")
                recentOnly = false
            }
            // Featured Collections, scrolled into view.
            NSApp.appearance = NSAppearance(named: .aqua)
            filter = .home
            await SnapshotCapture.settle(1)
            homeRequest = .showFeatured
            await SnapshotCapture.settle(1.2)
            SnapshotCapture.capture("home-featured")
            // A direct skill link renders a local result without depending on a directory response.
            homeRequest = .searchSkillsSh
            await SnapshotCapture.settle(1)
            directorySearch.query = "https://skills.sh/example/skills/code-review"
            _ = directorySearch.submitFromField()
            await SnapshotCapture.settle(1)
            SnapshotCapture.capture("home-search-results")
            filter = .favourites
            await SnapshotCapture.settle(1)
            SnapshotCapture.capture("library-empty-favourites")
            NSApp.terminate(nil)
            return
        }
        if only == "cache-review" {
            model.reviewingPluginCache = true
            await SnapshotCapture.settle(1.5)
            SnapshotCapture.capture("cache-review")
            model.reviewingPluginCache = false
            await SnapshotCapture.settle()
            NSApp.terminate(nil)
            return
        }
        if only == "icloud" {
            await runICloudSnapshots()
            NSApp.terminate(nil)
            return
        }
        if only == "bulk" {
            // Shows the selection panel and the review sheet. Never presses Move to Trash.
            filter = .agent(.codex)
            await SnapshotCapture.settle(1)
            selectAllSkills()
            await SnapshotCapture.settle(0.8)
            SnapshotCapture.capture("bulk-selection")
            reviewBulkRemoval(visible.skills)
            await SnapshotCapture.settle(1.2)
            SnapshotCapture.capture("bulk-sheet")
            model.bulkRemoval = nil
            await SnapshotCapture.settle(0.6)
            NSApp.terminate(nil)
            return
        }
        if only == "sidebar" {
            // A short window with every sidebar group open, so the sidebar has to scroll.
            showLibraryTools = true
            filter = .agent(.claude)
            for height in [560.0, 760] {
                SnapshotCapture.prepareWindow(width: 920, height: height)
                await SnapshotCapture.settle(1)
                SnapshotCapture.capture("sidebar-\(Int(height))")
                let distance = SnapshotCapture.scrollLeadingScrollView(toBottom: true)
                precondition(height != 560 || distance > 1, "The short sidebar fixture must scroll")
                await SnapshotCapture.settle(1)
                SnapshotCapture.capture("sidebar-\(Int(height))-scrolled")
                _ = SnapshotCapture.scrollLeadingScrollView(toBottom: false)
                // The row under the pointer must be the one that gets selected.
                await SnapshotCapture.settle(0.5)
                SnapshotCapture.click(x: 100, yFromTop: 165)
                await SnapshotCapture.settle(1)
                precondition(filter == .all, "Clicking the All Skills row must select it")
                SnapshotCapture.capture("sidebar-\(Int(height))-clicked-all")
                filter = .agent(.claude)
            }
            SnapshotCapture.prepareWindow(width: 920, height: 600)
            filter = .home
            await SnapshotCapture.settle(1)
            SnapshotCapture.capture("sidebar-discover-920")
            NSApp.terminate(nil)
            return
        }
        if only == "installers" {
            // Who installed each skill: the rows, the All Skills filter, an agent's own page, the inspector.
            model.inspectorTab = .overview
            for appearance in [NSAppearance.Name.aqua, .darkAqua] {
                NSApp.appearance = NSAppearance(named: appearance)
                let mode = appearance == .aqua ? "light" : "dark"
                for width in [920.0, 1240] {
                    SnapshotCapture.prepareWindow(width: width, height: 700)
                    func shot(_ name: String) async {
                        await SnapshotCapture.settle(1)
                        SnapshotCapture.capture("installers-\(mode)-\(Int(width))-\(name)")
                    }
                    filter = .all
                    model.selectedSkillID = model.skills.first { $0.installers.contains(.skillsCLI) }?.id
                    await shot("all")
                    installedBy[.all] = .by(.agent(.codex))
                    await shot("filtered")
                    filter = .agent(.codex)
                    await shot("codex")
                    installedBy[.agent(.codex)] = .by(.agent(.codex))
                    await shot("from-codex")
                }
            }
            NSApp.terminate(nil)
            return
        }
        if only == "use" {
            // How to Use It, before and after asking, with every answer an agent can give.
            model.inspectorTab = .overview
            filter = .all
            func inspect(_ name: String, _ shot: String) async {
                model.selectedSkillID = model.skills.first { $0.manifest.name == name }?.id
                await SnapshotCapture.settle(1)
                SnapshotCapture.capture("use-\(shot)")
            }
            for appearance in [NSAppearance.Name.aqua, .darkAqua] {
                NSApp.appearance = NSAppearance(named: appearance)
                let mode = appearance == .aqua ? "light" : "dark"
                model.showSampleLoads([:])
                await inspect("commit-helper", "unasked-\(mode)")
                model.showSampleLoads([.claude: AgentLoadReport(sample: .claude, names: ["commit-helper", "code-review"]),
                                       .codex: AgentLoadReport(sample: .codex)])
                await inspect("commit-helper", "loaded-\(mode)")
                await inspect("code-review", "mixed-\(mode)")
            }
            NSApp.terminate(nil)
            return
        }
        if only == "narrow" {
            // The library reads the fixture on a task after launch. Capturing before it finishes
            // shows the empty first-run Home, which happened on one dark run in five.
            while !model.hasLoaded { try? await Task.sleep(for: .milliseconds(50)) }
            filter = .all
            model.selectedSkillID = model.skills.first?.id
            for width in [1015.0, 1180] {
                SnapshotCapture.prepareWindow(width: width, height: 600)
                for tab in [InspectorTab.overview, .files] {
                    model.inspectorTab = tab
                    await SnapshotCapture.settle(0.8)
                    SnapshotCapture.capture("narrow-\(Int(width))-\(tab.rawValue)")
                }
            }
            // Full-width pages at the narrowest window, with activity scanned so its tables show.
            await model.scanActivity()
            UserDefaults.standard.set(true, forKey: "showHomeActivity")
            SnapshotCapture.prepareWindow(width: 920, height: 700)
            for page in [LibraryFilter.home, .activity, .updates, .health] {
                filter = page
                await SnapshotCapture.settle(page == .health ? 4 : 1)
                SnapshotCapture.capture("narrow-920-\(page.title.lowercased())")
            }
            // Updates again with made-up removed and new skills, so those groups have a baseline.
            UpstreamChangesModel.shared.loadSnapshotSample(model)
            filter = .updates
            await SnapshotCapture.settle(1)
            SnapshotCapture.capture("narrow-920-updates-upstream")
            UpstreamChangesModel.shared.clearSnapshotSample()
            NSApp.terminate(nil)
            return
        }
        if only == "portability" {
            await runPortabilitySnapshots()
            NSApp.terminate(nil)
            return
        }
        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            NSApp.appearance = NSAppearance(named: appearance)
            let mode = appearance == .aqua ? "light" : "dark"
            func shot(_ name: String, wait: Double = 0.7) async {
                await SnapshotCapture.settle(wait)
                SnapshotCapture.capture("\(mode)-\(name)")
            }
            filter = .home
            await shot("01-home")
            if mode == "dark", only == "light" { continue }
            filter = .home
            await shot("02-discover")
            if mode == "light" {
                filter = .activity
                await model.scanActivity()
                await shot("05-activity", wait: 1.5)
                // Home reads the same activity as the Activity screen.
                let showedActivity = UserDefaults.standard.bool(forKey: "showHomeActivity")
                UserDefaults.standard.set(true, forKey: "showHomeActivity")
                filter = .home
                await shot("05-home-activity", wait: 1.2)
                UserDefaults.standard.set(showedActivity, forKey: "showHomeActivity")
                filter = .health
                await shot("06-health", wait: 6)
                filter = .updates
                await shot("07-updates", wait: 1.5)
                // Opt-in: one GitHub tree request for the first repository, then one review download.
                if ProcessInfo.processInfo.environment["ATLAS_SNAPSHOT_NETWORK"] == "1" {
                    let updates = UpdatesStore.shared
                    await updates.checkFirstRepositoryForSnapshot()
                    await shot("07-updates-checked", wait: 1)
                    if let status = updates.candidates.compactMap({ updates.statuses[$0.id] }).first(where: { $0.state == .updateAvailable || $0.state == .upToDate }),
                       let plan = try? await updates.plan(status) {
                        updates.reviewing = .github(plan)
                        await shot("07-updates-review", wait: 1.5)
                        updates.reviewing = nil
                        await SnapshotCapture.settle(0.6)
                    }
                }
                filter = .all
                model.showingMatrix = true
                await shot("08-matrix", wait: 3)
                model.showingMatrix = false
                await SnapshotCapture.settle(0.6)
                model.showingCollections = true
                await shot("09-collections", wait: 1.5)
                model.showingCollections = false
                await SnapshotCapture.settle(0.6)
            }
            if mode == "light" {
                directorySearch.query = "design"
                directorySearch.submit()
                await shot("03-discover-results", wait: 5)
                directorySearch.query = ""
            }
            filter = .all
            let sample = model.skills.filter { !$0.isCacheOnly }
                .max { $0.locations.count < $1.locations.count }
            model.selectedSkillID = sample?.id
            for (index, tab) in InspectorTab.allCases.enumerated() {
                model.inspectorTab = tab
                await shot("1\(index)-all-\(tab.rawValue.lowercased())")
            }
            model.inspectorTab = .overview
            filter = .variants
            await shot("20-variants")
            let savedProject = model.project
            if let fixture = ProcessInfo.processInfo.environment["ATLAS_SNAPSHOT_PROJECT"] {
                model.updateProject(URL(fileURLWithPath: fixture, isDirectory: true))
                await SnapshotCapture.settle(2)
            }
            if let variant = model.skills.first(where: \.hasDifferentInstructions) {
                filter = .all
                model.selectedSkillID = variant.id
                await shot("14-variant-overview")
                let previous = UserDefaults.standard.string(forKey: InstructionView.modeKey)
                UserDefaults.standard.set(InstructionView.Mode.compare.rawValue, forKey: InstructionView.modeKey)
                model.inspectorTab = .instructions
                await shot("15-variant-compare", wait: 1.2)
                UserDefaults.standard.set(InstructionView.Mode.formatted.rawValue, forKey: InstructionView.modeKey)
                await shot("16-variant-formatted")
                UserDefaults.standard.set(previous, forKey: InstructionView.modeKey)
                model.inspectorTab = .overview
            }
            if model.project != savedProject {
                model.updateProject(savedProject)
                await SnapshotCapture.settle(2)
            }
            filter = .agent(.claude)
            await shot("21-agent-claude")
            if mode == "light" {
                filter = .cache
                await shot("23-cache", wait: 3)
                filter = .all
                if let sample {
                    model.reviewImport(folder: sample.locations[0].folder)
                    await shot("30-install-sheet", wait: 1.2)
                    let savedAgents = UserDefaults.standard.string(forKey: "installAgents")
                    UserDefaults.standard.set(Agent.allCases.map(\.rawValue).joined(separator: ","), forKey: "installAgents")
                    await shot("32-install-all-agents", wait: 1.2)
                    UserDefaults.standard.set(savedAgents, forKey: "installAgents")
                    model.importing = nil
                    await SnapshotCapture.settle(0.6)
                    model.reviewRemoval(of: sample)
                    await shot("31-remove-sheet", wait: 1)
                    model.removing = nil
                    await SnapshotCapture.settle(0.6)
                }
                SnapshotCapture.prepareWindow(width: 900, height: 600)
                filter = .home
                await shot("40-narrow-home")
                filter = .all
                await shot("41-narrow-all")
                SnapshotCapture.prepareWindow(width: 920, height: 640)
                filter = .updates
                await shot("42-narrow-updates")
                filter = .home
                if let sample {
                    await SourceBrowser.shared.list(LocalFolderSource(folder: sample.locations[0].folder.deletingLastPathComponent()))
                }
                await shot("43-narrow-discover-source", wait: 1.2)
                filter = .all
                model.selectedSkillID = sample?.id
                model.inspectorTab = .versions
                await shot("44-narrow-versions")
                model.inspectorTab = .overview
                SnapshotCapture.prepareWindow()
            }
        }
        NSApp.terminate(nil)
    }

    /// Curated screens for the landing page video, in both appearances. Run against a demo home.
    private func runPromoSnapshots() async {
        await model.scanActivity()
        let all: [Skill] = model.skills
        func named(_ wanted: String) -> Skill? {
            for skill in all where skill.manifest.name == wanted { return skill }
            return nil
        }
        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            NSApp.appearance = NSAppearance(named: appearance)
            let mode = appearance == .aqua ? "light" : "dark"
            func shot(_ name: String, wait: Double = 1) async {
                await SnapshotCapture.settle(wait)
                SnapshotCapture.capture("\(mode)-\(name)")
            }
            filter = .home
            await shot("p01-home", wait: 1.5)
            filter = .all
            model.selectedSkillID = named("code-review")?.id
            model.inspectorTab = .overview
            await shot("p02-overview")
            let previous = UserDefaults.standard.string(forKey: InstructionView.modeKey)
            UserDefaults.standard.set(InstructionView.Mode.compare.rawValue, forKey: InstructionView.modeKey)
            model.inspectorTab = .instructions
            await shot("p03-compare", wait: 1.2)
            UserDefaults.standard.set(previous, forKey: InstructionView.modeKey)
            model.selectedSkillID = named("deploy-check")?.id
            model.inspectorTab = .security
            await shot("p04-security", wait: 2)
            model.selectedSkillID = named("frontend-design")?.id
            model.inspectorTab = .activity
            await shot("p05-skill-activity", wait: 1.5)
            model.inspectorTab = .overview
            filter = .activity
            await shot("p06-activity", wait: 1.5)
            filter = .health
            await shot("p07-health", wait: 5)
            filter = .agent(.claude)
            model.selectedSkillID = named("figma-handoff")?.id
            await shot("p08-agent")
            filter = .all
            model.showingMatrix = true
            await shot("p09-matrix", wait: 3)
            model.showingMatrix = false
            await SnapshotCapture.settle(0.6)
            if let skill = named("deploy-check") {
                model.reviewImport(folder: skill.locations[0].folder)
                await shot("p10-install", wait: 2.5)
                model.importing = nil
                await SnapshotCapture.settle(0.6)
            }
            filter = .home
            directorySearch.query = "design"
            directorySearch.submit()
            await shot("p11-discover", wait: 5)
            directorySearch.query = ""
        }
    }
}

extension LibraryView {
    /// iCloud sync against a stand-in iCloud Drive in the fixture's home: four skills shared, one
    /// changed here and on "another Mac" (a conflict), one removed from this Mac. Captures the
    /// skills list with sync marks, Home, the popover, Choose Skills, the conflict sheet and the
    /// remove choice, in both appearances. The script gives this mode its own copy of the fixture.
    func runICloudSnapshots() async {
        while !model.hasLoaded { await SnapshotCapture.settle(0.2) }
        try? FileManager.default.createDirectory(at: model.iCloudFolder.deletingLastPathComponent(), withIntermediateDirectories: true)
        await model.enableICloud()
        let shared = Array(await model.iCloudChoices().filter { !$0.isNested }.prefix(4))
        _ = await model.applyICloudChoices(add: shared.map(\.location), stop: [], exclude: [], syncNewSkills: true)
        if let first = shared.first {
            try? await model.library.debugChangeICloudCopy(of: first.name, notes: "Edited on the MacBook Air.\n", hoursAgo: 5)
            try? "Edited on this Mac.\n".write(to: first.location.folder.appending(path: "notes.md"), atomically: true, encoding: .utf8)
        }
        if shared.count == 4, let last = shared.last { try? FileManager.default.removeItem(at: last.location.folder) }
        await model.syncICloud(reloadCatalog: true)
        for _ in 0..<50 where model.iCloudConflicts.isEmpty { await SnapshotCapture.settle(0.2) }

        let synced = shared.dropFirst().first.flatMap { choice in model.skills.first { $0.manifest.name == choice.name } }
        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            NSApp.appearance = NSAppearance(named: appearance)
            let mode = appearance == .aqua ? "light" : "dark"
            SnapshotCapture.prepareWindow(width: 1240, height: 800)
            filter = .all
            model.selectedSkillID = synced?.id
            await SnapshotCapture.settle(1.5)
            SnapshotCapture.capture("icloud-library-\(mode)")
            filter = .home
            await SnapshotCapture.settle(1.5)
            SnapshotCapture.capture("icloud-home-\(mode)")
        }

        // The popover opens from a click on the toolbar, and attached sheets don't capture the same
        // way every run, so each is hosted in a window of its own size.
        NSApp.windows.filter(\.isVisible).forEach { $0.orderOut(nil) }
        func host(_ view: some View, _ name: String, size: NSSize? = nil, wait: Double = 1.2) async {
            for appearance in [NSAppearance.Name.aqua, .darkAqua] {
                NSApp.appearance = NSAppearance(named: appearance)
                let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 400),
                                      styleMask: [.titled], backing: .buffered, defer: false)
                let hosting = NSHostingView(rootView: view)
                window.contentView = hosting
                window.setContentSize(size ?? hosting.fittingSize)
                window.center()
                window.makeKeyAndOrderFront(nil)
                await SnapshotCapture.settle(wait)
                SnapshotCapture.capture("\(name)-\(appearance == .aqua ? "light" : "dark")")
                window.orderOut(nil)
            }
        }
        await host(ICloudSyncPopover(model: model), "icloud-popover")
        await host(ICloudSkillsSheet(model: model), "icloud-choose", size: NSSize(width: 600, height: 640), wait: 2)
        await host(ICloudConflictSheet(model: model), "icloud-conflict", size: NSSize(width: 820, height: 620), wait: 2.5)
        if let skill = synced, let location = skill.locations.first(where: \.isICloudManaged) {
            await host(RemoveSkillSheet(request: RemovalRequest(skill: skill, location: location), model: model), "icloud-remove")
        }
    }
}
#endif
