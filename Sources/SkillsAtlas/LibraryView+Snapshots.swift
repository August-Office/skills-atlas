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
                    let lockfile = await model.library.generateLockfile(project: fixture.url)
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
    /// picks one mode: promo, health, command, cache-review, bulk, sidebar, narrow, portability or
    /// light. Quits when done.
    func runSnapshots() async {
        guard SnapshotCapture.folder != nil else { return }
        let only = ProcessInfo.processInfo.environment["ATLAS_SNAPSHOT_ONLY"]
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
        if only == "health" {
            await runHealthSnapshots()
            NSApp.terminate(nil)
            return
        }
        if only == "command", let command = ProcessInfo.processInfo.environment["ATLAS_SNAPSHOT_COMMAND"] {
            // Pastes a Skills CLI command into Discover. Lists the source over the network once.
            filter = .discover
            SourceBrowser.shared.address = command
            await SourceBrowser.shared.listAddress()
            await SnapshotCapture.settle(1.5)
            SnapshotCapture.capture("command-discover")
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
        if only == "bulk" {
            // Shows the selection panel and the review sheet. Never presses Move to Trash.
            filter = .agent(.codex)
            await SnapshotCapture.settle(1)
            selectAllSkills()
            await SnapshotCapture.settle(0.8)
            SnapshotCapture.capture("bulk-selection")
            reviewBulkRemoval(visibleSortedSkills)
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
                SnapshotCapture.scrollLeadingScrollView(toBottom: true)
                await SnapshotCapture.settle(1)
                SnapshotCapture.capture("sidebar-\(Int(height))-scrolled")
                SnapshotCapture.scrollLeadingScrollView(toBottom: false)
                // The row under the pointer must be the one that gets selected.
                await SnapshotCapture.settle(0.5)
                SnapshotCapture.click(x: 100, yFromTop: 165)
                await SnapshotCapture.settle(1)
                SnapshotCapture.capture("sidebar-\(Int(height))-clicked-discover")
                filter = .agent(.claude)
            }
            SnapshotCapture.prepareWindow(width: 920, height: 600)
            filter = .discover
            await SnapshotCapture.settle(1)
            SnapshotCapture.capture("sidebar-discover-920")
            NSApp.terminate(nil)
            return
        }
        if only == "narrow" {
            filter = .all
            model.selectedSkillID = model.skills.first?.id
            for width in [920.0, 1000] {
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
            for page in [LibraryFilter.home, .discover, .activity, .updates, .health] {
                filter = page
                await SnapshotCapture.settle(page == .health ? 4 : 1)
                SnapshotCapture.capture("narrow-920-\(page.title.lowercased())")
            }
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
            filter = .discover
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
                        updates.reviewing = plan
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
            search = "zzzz-no-match"
            await shot("22-search-empty")
            search = ""
            await shot("24-agent-claude-cleared")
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
                filter = .discover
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
            filter = .discover
            directorySearch.query = "design"
            directorySearch.submit()
            await shot("p11-discover", wait: 5)
            directorySearch.query = ""
        }
    }
}
#endif
