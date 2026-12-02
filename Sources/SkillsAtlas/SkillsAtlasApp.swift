import AppKit
import OSLog
import AtlasCore
import Sparkle
import SwiftUI

@main
struct SkillsAtlasApp: App {
    @NSApplicationDelegateAdaptor private var appDelegate: AppDelegate
    @State private var library: LibraryModel
    @State private var updater = AppUpdater()
    @AppStorage(MenuBarSetting.key) private var showsMenuBarExtra = true
    @Environment(\.openWindow) private var openWindow

    init() {
        AtlasPerf.mark("app init")
        #if DEBUG
        let library = LibraryModel(library: SnapshotFixture.makeLibrary() ?? Library(allowNotarizationLookup: true))
        #else
        let library = LibraryModel()
        #endif
        _library = State(initialValue: library)
        library.tour.startIfUnseen()
        // The Quick Find shortcut works from any app, so it's registered at launch, not with a window.
        QuickFind.shared.register(model: library)
        RiskySkillNotifications.configure()
    }

    var body: some Scene {
        // Read here rather than from a window, so Quick Find and the Dock icon can open the library
        // window even when none is showing.
        let _ = QuickFind.shared.openWindow = openWindow
        Window("Skills Atlas", id: "library") {
            LibraryView(model: library)
                // Room for the sidebar, the list and the inspector side by side.
                .frame(minWidth: 1015, minHeight: 560)
                // Started once the window is up: a Sparkle prompt shown during launch kept SwiftUI
                // from opening the library window at all.
                .onAppear {
                    AtlasPerf.mark("first window appeared")
                    // Here rather than at launch: with no window to show it, What's New would hold up updates.
                    library.showWhatsNewAfterUpdate()
                    // A prompt would cover the Welcome Tour or What's New, so Sparkle starts when that closes.
                    if !library.holdsUpdatePrompt { AtlasPerf.measure("sparkle start") { updater.start() } }
                }
                .onChange(of: library.holdsUpdatePrompt) { _, holds in
                    if !holds { updater.start() }
                }
                #if DEBUG
                .fixtureStill()
                #endif
        }
        .defaultSize(width: 1180, height: 770)
        .commands {
            CommandGroup(replacing: .newItem) {
                // The menu can stay enabled for a moment after a sheet or the tour opens, so actions check too.
                Button("New Skill…") { if !library.presentsSheet { library.creatingSkill = true } }
                    .keyboardShortcut("n")
                    .disabled(library.presentsSheet)
            }
            CommandGroup(after: .appInfo) {
                Button("Check for Updates…") { if !library.holdsUpdatePrompt { updater.checkForUpdates() } }
                    .disabled(!updater.canCheckForUpdates || library.holdsUpdatePrompt)
            }
            CommandGroup(after: .newItem) {
                Button("Install from a Folder…") { if !library.presentsSheet { library.chooseImport() } }
                    .keyboardShortcut("i", modifiers: [.command, .shift])
                    .disabled(library.presentsSheet)
                Button("Review Plugin Cache…") { if !library.presentsSheet { library.reviewingPluginCache = true } }
                    .disabled(library.presentsSheet)
                Button("Refresh Library") { Task { await library.refresh() } }
                    .keyboardShortcut("r")
                    .disabled(library.loading || library.tour.isPresented)
            }
        }

        .commands { PortabilityCommands(model: library) }
        .commands { WelcomeTourCommands(model: library) }

        Settings {
            SettingsView(model: library)
        }

        // Left out of snapshot runs: they happen on a desktop someone is using, and a click on the
        // orb opens its panel, which then lands in the captures. The menubar mode draws the panel
        // in its own window, so no run needs the real item.
        MenuBarExtra(isInserted: Binding(get: { showsMenuBarExtra && !FixtureMode.isActive },
                                         set: { showsMenuBarExtra = $0 })) {
            MenuBarPanel(model: library, updater: updater)
        } label: {
            MenuBarIcon(model: library)
        }
        .menuBarExtraStyle(.window)
    }
}

/// Keeps Atlas running with the library window closed, so the Quick Find shortcut, the menu bar
/// item, iCloud sync and update checks carry on. Clicking the Dock icon brings the window back.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        guard !flag else { return true }
        QuickFind.shared.showLibrary()
        return false
    }
}

/// Sparkle updates. The feed and public key live in Info.plist (see scripts/build-app.sh).
/// `SUEnableAutomaticChecks` is left unset, so Sparkle asks before checking automatically.
/// Runs only from a packaged app with a feed configured, so `swift run` builds never contact the network.
@MainActor
@Observable
final class AppUpdater {
    private let controller: SPUStandardUpdaterController?
    private(set) var canCheckForUpdates = false
    private var observation: NSKeyValueObservation?

    init() {
        let info = Bundle.main.infoDictionary ?? [:]
        let configured = Bundle.main.bundleURL.pathExtension == "app"
            && (info["SUFeedURL"] as? String)?.isEmpty == false
            && (info["SUPublicEDKey"] as? String)?.isEmpty == false
        guard configured else {
            controller = nil
            return
        }
        let controller = SPUStandardUpdaterController(startingUpdater: false, updaterDelegate: nil, userDriverDelegate: nil)
        self.controller = controller
        // Sparkle's updater lives on the main thread, so its KVO notifications arrive there too.
        observation = controller.updater.observe(\.canCheckForUpdates, options: [.initial, .new]) { [weak self] _, change in
            let value = change.newValue ?? false
            MainActor.assumeIsolated { self?.canCheckForUpdates = value }
        }
    }

    private var started = false

    /// Starts Sparkle once, after the library window appears.
    func start() {
        guard let controller, !started else { return }
        started = true
        controller.startUpdater()
    }

    func checkForUpdates() { controller?.checkForUpdates(nil) }
}

@MainActor
@Observable
final class LibraryModel {
    let library: Library
    let tour = WelcomeTour()
    private(set) var skills: [Skill] = [] { didSet { skillsVersion &+= 1 } }
    /// Changes whenever `skills` is replaced. Views that cache what they work out from the catalog key
    /// on it, and reading it is what tells them to redraw when the catalog changes.
    private(set) var skillsVersion = 0
    private(set) var skillCountsByAgent: [Agent: Int] = [:]
    private(set) var issues: [ScanIssue] = []
    private(set) var loading = false {
        didSet { updateShowsLoading() }
    }
    /// What the toolbar and list footer show. Background rescans (file changes, iCloud sync)
    /// usually finish in a fraction of a second; flashing a spinner for each one made the
    /// toolbar flicker. A scan shows only once it has run for a moment, and then stays long enough to read.
    private(set) var showsLoading = false
    @ObservationIgnored private let loadingIndicator = DelayedIndicator(delay: .milliseconds(400))

    private func updateShowsLoading() {
        loadingIndicator.update(busy: loading, shown: showsLoading) { [weak self] in self?.showsLoading = $0 }
    }
    private(set) var hasLoaded = false
    private(set) var hasLoadedPluginCache = false
    private(set) var recentlyOpened = UserDefaults.standard.dictionary(forKey: "recentSkillViews") as? [String: Date] ?? [:]
    private(set) var project: URL?
    /// The project represented by the published skills while another project is being scanned.
    private var scannedProject: URL?
    var hasLoadedProject: Bool { hasLoaded && scannedProject == project }
    private(set) var iCloudEnabled = UserDefaults.standard.bool(forKey: "iCloudSyncEnabled")
    private(set) var iCloudWorking = false { didSet { updateICloudSyncing() } }
    /// What the interface shows as "Syncing…": a pass that has run for half a second. Most passes
    /// finish well before that, and showing each one would make the popover and menu flicker.
    private(set) var iCloudSyncing = false
    @ObservationIgnored private let iCloudSyncingIndicator = DelayedIndicator(delay: .milliseconds(500))
    private(set) var iCloudReport: ICloudSyncReport?
    /// Each synced skill's state, by name. Kept apart from the report and written only when it
    /// changes, so list rows don't redraw for every report.
    private(set) var iCloudStates: [String: ICloudSkillState] = [:]
    private(set) var iCloudError: String?
    /// Sync New Skills Automatically: every sync also shares personal skills that aren't in iCloud
    /// yet and that nobody left out, including ones added later. (Stored under its earlier name.)
    private(set) var iCloudSyncsEverything = UserDefaults.standard.bool(forKey: "iCloudSyncEverything")
    /// What sync did on its own this session that the person should hear about: skills moved to
    /// the Trash because another Mac removed them everywhere, and skills two Macs wrote at once.
    private(set) var iCloudNotices: [ICloudNotice] = []
    /// Personal skills the last sync couldn't share, with why.
    private(set) var iCloudSkipped: [String] = []
    var importing: ImportRequest?
    var removing: RemovalRequest?
    var bulkRemoval: BulkRemovalRequest?
    var removalSummary: String?
    var notification: String?
    var selectedSkillID: String? {
        didSet {
            if oldValue != selectedSkillID, inspectorLocationID != nil { inspectorLocationID = nil }
        }
    }
    /// Two or more skills chosen with ⌘A, ⇧- or ⌘-click. One skill uses `selectedSkillID`.
    var multiSelection: Set<String> = []
    /// Skills with a newer version, from the last update check in the Updates tab. Empty until one runs.
    var outdatedSkillIDs: Set<String> = []
    var inspectorTab: InspectorTab = .overview
    var inspectorLocationID: String?
    var installedSkillID: String?
    /// Set by Quick Find: the library window shows All Skills with this skill selected, then clears it.
    var revealSkillID: String?
    /// Set by the menu bar item: the library window shows this section, then clears it.
    var revealFilter: LibraryFilter?
    var creatingSkill = false
    var planRequest: PlanRequest?
    #if DEBUG
    /// Debug builds open the cache review at launch with `--review-plugin-cache`.
    var reviewingPluginCache = CommandLine.arguments.contains("--review-plugin-cache")
    #else
    var reviewingPluginCache = false
    #endif
    var showingCollections = false
    var showingMatrix = false
    /// Opens Tidy Up from Home or the menu bar.
    var tidyingUp = false
    /// Shows the sheet for settling skills that changed on this Mac and in iCloud.
    var resolvingICloudConflicts = false
    /// Shows the list of skills to sync.
    var choosingICloudSkills = false
    /// The release notes on show, after an update or from the Help menu.
    var whatsNew: WhatsNew? {
        // Risky skills found meanwhile weren't announced over it; see handleRiskyNewSkills.
        didSet { if oldValue != nil, whatsNew == nil { refreshHealth() } }
    }
    private var lookedForWhatsNew = false

    /// Opens What's New once after an update, when the library window first appears.
    func showWhatsNewAfterUpdate() {
        guard !lookedForWhatsNew else { return }
        lookedForWhatsNew = true
        whatsNew = WhatsNew.atLaunch(tourSeen: WelcomeTour.isSeen, isAutomated: WelcomeTour.isAutomatedRun)
    }
    var portabilitySheet: PortabilitySheet?
    /// Opens the next sheet once the current one has gone. A window shows one sheet at a time, so
    /// setting the next one while the first is still up is ignored.
    var afterSheet: (() -> Void)?

    /// True while one of the library window's sheets, or the Welcome Tour, is up. Menu commands that open another sheet
    /// are disabled meanwhile, so the same sheet can't be asked for twice.
    var presentsSheet: Bool {
        importing != nil || removing != nil || bulkRemoval != nil || editing != nil || creatingSkill
            || planRequest != nil || reviewingPluginCache || showingCollections || showingMatrix || portabilitySheet != nil
            || tidyingUp || resolvingICloudConflicts || choosingICloudSkills || whatsNew != nil || tour.isPresented
    }

    /// Sparkle starts after the Welcome Tour or What's New closes.
    var holdsUpdatePrompt: Bool { tour.isPresented || whatsNew != nil }

    /// Skills that changed both here and in iCloud since they last matched, from the last sync pass.
    var iCloudConflicts: [ICloudConflict] { iCloudEnabled ? iCloudReport?.conflicts ?? [] : [] }

    /// Something about iCloud sync needs the person: an error, a skill that couldn't sync or be
    /// shared, or a conflict. The toolbar, Home, the popover and the menu bar all read this.
    var iCloudNeedsAttention: Bool {
        iCloudEnabled && (iCloudError != nil || iCloudReport?.issues.isEmpty == false || !iCloudSkipped.isEmpty || !iCloudConflicts.isEmpty)
    }

    /// Keeps one side of a conflict, then syncs. Returns what went wrong, for the sheet to show.
    func resolveICloudConflict(_ conflict: ICloudConflict, keep choice: ICloudConflictChoice) async -> String? {
        guard iCloudEnabled else { return "Turn on iCloud sync first." }
        let message = await withICloudAction {
            do {
                try await library.resolveICloudConflict(conflict, keep: choice)
                return nil as String?
            } catch {
                return error.localizedDescription
            }
        }
        await refresh()
        return message
    }

    /// This Mac's copy against the iCloud copy, for the conflict sheet.
    func compareICloudConflict(_ conflict: ICloudConflict) async throws -> PackageDifference {
        try await library.compareICloudConflict(conflict)
    }

    func runAfterSheet() {
        let next = afterSheet
        afterSheet = nil
        next?()
    }
    private(set) var projects: [ProjectStatus] = []
    private(set) var activeProjectID: UUID?
    /// Activity counts from local agent history. Home, Activity and the inspector all read this.
    private(set) var activity: ActivitySnapshot? {
        didSet { updateActivitySummary() }
    }
    /// `activity` matched to the current skills. Kept here so views don't re-match on every render.
    private(set) var activitySummary: ActivitySummary?
    /// Personal skills unused for 90+ days, when activity history spans at least 30 days.
    private(set) var unusedSkillsSummary: UnusedSkillsSummary?
    private(set) var changeLog = ChangeLog()
    /// Install paths to skip on the next risky-new-skill pass (Atlas just installed them).
    private var suppressRiskyLocationIDs: Set<String> = []
    /// The last scan, for whole-library analysis such as Health.
    private(set) var catalog: Catalog? { didSet { catalogVersion &+= 1 } }
    private(set) var catalogVersion = 0
    /// The latest health pass, run in the background after each load so the sidebar can badge
    /// the Health row. Nil until the first pass finishes.
    private(set) var healthReport: HealthReport?
    @ObservationIgnored private var healthTask: Task<Void, Never>?
    /// What Tidy Up would do for the latest health pass, worked out after it on a background
    /// thread. Home and the menu bar offer Tidy Up only when it isn't empty.
    private(set) var tidyUpPlan: TidyUpPlan?

    /// Critical and warning findings, the number the Health row badges.
    var healthAttentionCount: Int {
        let counts = healthReport?.countsBySeverity ?? [:]
        return (counts[.critical] ?? 0) + (counts[.warning] ?? 0)
    }

    /// Runs one health pass for the current catalog, off the main actor. A newer request cancels
    /// the one waiting or running, so bursts of reloads (file changes, iCloud) cost one pass. The
    /// package results come from the health cache, so an unchanged library is cheap to check again.
    func refreshHealth() {
        healthTask?.cancel()
        guard let catalog else { return }
        let context = healthContext
        let library = library
        healthTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(500))
            guard !Task.isCancelled else { return }
            guard let report = try? await AtlasPerf.measure("health pass", { try await library.health(for: catalog, context: context) }),
                  !Task.isCancelled else { return }
            self?.healthReport = report
            await self?.handleRiskyNewSkills(report: report)
            // Trial fixes copy packages, so they stay off the main thread. Unchanged packages reuse their last trial.
            let tidy = await Task.detached(priority: .utility) { library.tidyUpPlan(report: report, catalog: catalog) }.value
            guard !Task.isCancelled else { return }
            self?.tidyUpPlan = tidy
        }
    }

    /// Applies the chosen parts of Tidy Up, rescanning between the fixes and Keep One Copy with
    /// the library's own scan options, then reloads.
    func applyTidyUp(fixes: [HealthFix], copySkillIDs: Set<String>) async -> TidyUpOutcome {
        let outcome = await library.applyTidyUp(fixes: fixes, copySkillIDs: copySkillIDs, project: project,
                                                includePluginCache: includesPluginCache, iCloudEnabled: iCloudEnabled)
        // The old plan describes work that's done; the next health pass works out a new one.
        tidyUpPlan = nil
        await reload()
        return outcome
    }
    private(set) var activityWorking = false
    private(set) var activityPersistent = false
    var editing: EditorRequest?
    private(set) var agentStatuses: [AgentStatus] = []
    private(set) var favourites = Set(UserDefaults.standard.stringArray(forKey: "favouriteSkills") ?? [])
    /// Review keys of the Health items the person marked as reviewed. A key changes with the
    /// content behind its item, so a reviewed item comes back when its skill changes.
    private(set) var reviewedHealthKeys = Set(UserDefaults.standard.stringArray(forKey: "reviewedHealthKeys") ?? [])

    private(set) var trustedHealthSources = Set(UserDefaults.standard.stringArray(forKey: "trustedHealthSources") ?? [])

    var healthContext: HealthContext {
        HealthContext(outdatedSkillIDs: outdatedSkillIDs, reviewedKeys: reviewedHealthKeys, trustedSources: trustedHealthSources,
                      installedAgents: Set(relevantAgents))
    }

    func setHealthSource(_ source: String, trusted: Bool) {
        if trusted { trustedHealthSources.insert(source) } else { trustedHealthSources.remove(source) }
        UserDefaults.standard.set(trustedHealthSources.sorted(), forKey: "trustedHealthSources")
        refreshHealth()
    }

    func setHealthItems(_ items: [HealthItem], reviewed: Bool) {
        let keys = items.map(\.reviewKey)
        if reviewed { reviewedHealthKeys.formUnion(keys) } else { reviewedHealthKeys.subtract(keys) }
        UserDefaults.standard.set(reviewedHealthKeys.sorted(), forKey: "reviewedHealthKeys")
        refreshHealth()
    }

    /// Agents worth showing by default: the ones found on this Mac, plus custom agents the person
    /// added. Most agents read the shared ~/.agents/skills folder, so "has skills" would list nearly
    /// all of them. Agents that are only supported stay behind More Agents.
    var relevantAgents: [Agent] {
        agentStatuses.filter { $0.state != .supported }.map(\.definition.agent)
    }

    /// Agents Atlas supports that weren't found on this Mac.
    var hiddenAgents: [AgentStatus] {
        agentStatuses.filter { $0.state == .supported }
    }

    func agentState(_ agent: Agent) -> AgentState? {
        agentStatuses.first { $0.definition.agent == agent }?.state
    }

    func toggleFavourite(_ id: String) {
        if favourites.contains(id) { favourites.remove(id) } else { favourites.insert(id) }
        UserDefaults.standard.set(favourites.sorted(), forKey: "favouriteSkills")
    }

    func edit(_ location: SkillLocation) {
        edit(file: location.file, name: location.manifest.name)
    }

    func edit(file: URL, name: String) {
        Task {
            do { editing = EditorRequest(file: file, name: name, document: try await library.edit(file)) }
            catch { notification = error.localizedDescription }
        }
    }

    func refreshAgentStatuses() async {
        agentStatuses = await library.agentStatuses()
        await refreshAskableAgents()
    }

    /// Looks for the agents' commands again, so one installed while Atlas is open can be asked.
    func refreshAskableAgents() async {
        #if DEBUG
        if SnapshotCapture.folder != nil { return } // showSampleLoads decides
        #endif
        let found = await library.askableAgents()
        if found != askableAgents { askableAgents = found }
    }

    /// Agents Atlas can ask which skills they loaded, and what they last said. Kept for this launch:
    /// an answer is about the moment it was given.
    private(set) var askableAgents: [Agent] = []
    private(set) var agentLoads: [Agent: AgentLoadReport] = [:]
    private(set) var agentLoadErrors: [Agent: String] = [:]
    private(set) var askingAgents = false

    /// Starts each agent for a moment and asks. Only ever from a button.
    func askAgents(_ agents: [Agent]) async {
        guard !askingAgents else { return }
        askingAgents = true
        defer { askingAgents = false }
        let shell = await ShellEnvironment.values()
        for agent in agents {
            do {
                agentLoads[agent] = try await library.askLoadedSkills(agent, shell: shell)
                agentLoadErrors[agent] = nil
            } catch {
                agentLoads[agent] = nil
                agentLoadErrors[agent] = error.localizedDescription
            }
        }
    }

    #if DEBUG
    /// Screenshots don't start agents.
    func showSampleLoads(_ loads: [Agent: AgentLoadReport]) {
        askableAgents = Array(loads.keys).sorted()
        agentLoads = loads
    }
    #endif
    private var reloadRequested = false
    private var settingsLoaded = false
    private var includesPluginCache = false

    /// iCloud Drive's Skills Atlas folder, from the library's home (a snapshot fixture's own home in fixture runs).
    var iCloudFolder: URL { library.defaultICloudFolder }

    init(library: Library = Library(allowNotarizationLookup: true)) {
        self.library = library
        if let path = UserDefaults.standard.string(forKey: "projectFolder"),
           FileManager.default.fileExists(atPath: path) {
            project = URL(fileURLWithPath: path, isDirectory: true)
        }
        // Risky skills found during the tour weren't announced over it; see handleRiskyNewSkills.
        tour.onEnd = { [weak self] in self?.refreshHealth() }
    }

    func reload() async {
        if loading {
            reloadRequested = true
            return
        }
        loading = true
        let reloadStart = ContinuousClock.now
        defer { AtlasPerf.mark("reload total \(ContinuousClock.now - reloadStart)") }
        if !settingsLoaded {
            let settingsStart = ContinuousClock.now
            // A damaged agents.json leaves only the built-in agents; the alert says why.
            if let problem = await library.loadAgentSettings() { notification = problem.localizedDescription }
            await loadProjects()
            await loadSavedActivity()
            await refreshChangeLog()
            settingsLoaded = true
            AtlasPerf.mark("reload: settings, projects, saved activity \(ContinuousClock.now - settingsStart)")
        }
        repeat {
            reloadRequested = false
            let snapshot = project
            let includePluginCache = includesPluginCache
            let includeICloud = iCloudEnabled
            let catalog = await AtlasPerf.measure("reload: scan") {
                await library.scan(project: snapshot, includePluginCache: includePluginCache, iCloudEnabled: includeICloud)
            }
            guard snapshot == project, includeICloud == iCloudEnabled else {
                reloadRequested = true
                continue
            }
            // Fetched before anything is published, so the sidebar's Agents list doesn't appear a
            // moment after the skills do.
            let statuses = await AtlasPerf.measure("reload: agentStatuses") { await library.agentStatuses() }
            guard snapshot == project, includeICloud == iCloudEnabled else {
                reloadRequested = true
                continue
            }
            let publishStart = ContinuousClock.now
            // An idle rescan usually finds the same library. Assigning equal values still tells SwiftUI
            // the model changed, so each property is written only when it differs, and the derived
            // counts and the health pass only run when the catalog did change.
            let agentsChanged = statuses != agentStatuses
            if agentsChanged { agentStatuses = statuses }
            if catalog != self.catalog {
                let counts = catalog.skills.reduce(into: [Agent: Int]()) { counts, skill in
                    let agents = Set(skill.locations.filter { $0.scope != .cache }.flatMap(\.agents))
                    for agent in agents { counts[agent, default: 0] += 1 }
                }
                if counts != skillCountsByAgent { skillCountsByAgent = counts }
                if catalog.skills != skills {
                    skills = catalog.skills
                    updateActivitySummary()
                }
                if catalog.issues != issues { issues = catalog.issues }
                self.catalog = catalog
                refreshHealth()
            } else {
                // Health depends on which agents are here.
                if agentsChanged { refreshHealth() }
                AtlasPerf.mark("reload: catalog unchanged, nothing published")
            }
            if scannedProject != snapshot { scannedProject = snapshot }
            if !hasLoaded {
                AtlasPerf.mark("hasLoaded")
                hasLoaded = true
            }
            if hasLoadedPluginCache != includePluginCache { hasLoadedPluginCache = includePluginCache }
            AtlasPerf.mark("reload: publish \(ContinuousClock.now - publishStart)")
        } while reloadRequested
        loading = false
        await AtlasPerf.measure("reload: watchForChanges") { await watchForChanges() }
    }

    private static let log = Logger(subsystem: "com.augustoffice.SkillsAtlas", category: "library")
    private var watchTargets: [URL] = []
    private var watchTask: Task<Void, Never>?

    /// Rescans when skill folders change on disk. Restarts only when the set of watched paths
    /// changes, such as after choosing a project or when a linked skill appears.
    private func watchForChanges() async {
        let linked = skills.flatMap(\.locations).filter(\.linked).map(\.resolvedFolder)
        let targets = library.watchTargets(project: project, includePluginCache: includesPluginCache, linkedFolders: linked)
        guard targets != watchTargets || watchTask == nil else { return }
        watchTargets = targets
        watchTask?.cancel()
        watchTask = Task { [weak self] in
            for await changed in FileWatcher.changes(in: targets) {
                guard !Task.isCancelled else { return }
                Self.log.debug("Rescanning after changes in \(changed.count) watched folders")
                AtlasPerf.mark("fsevents: \(changed.count) folders changed")
                await self?.reload()
                await self?.syncICloud(after: changed)
            }
        }
    }

    /// After a rescan: a change in a synced folder goes up now rather than on the timer. With new
    /// skills syncing automatically, any change may be a new skill, so any change syncs.
    private func syncICloud(after changed: Set<String>) async {
        guard iCloudEnabled else { return }
        let synced = skills.flatMap(\.locations).filter(\.isICloudCopy).map { $0.folder.resolvingSymlinksInPath().path }
        let touched = changed.contains { root in synced.contains { $0 == root || $0.hasPrefix(root + "/") } }
        if iCloudSyncsEverything || touched { await syncICloud() }
    }

    func refresh() async {
        // The first refresh scans before it syncs, so the library shows without waiting for an iCloud
        // pass. The sync that follows reloads again only when it changed something.
        if !hasLoaded {
            await reload()
            await syncICloud()
            return
        }
        await syncICloud(reloadCatalog: true)
    }

    func enableICloud() async {
        guard !iCloudWorking else { return }
        iCloudWorking = true
        iCloudError = nil
        do {
            try await library.prepareICloudFolder()
            iCloudEnabled = true
            UserDefaults.standard.set(true, forKey: "iCloudSyncEnabled")
        } catch {
            iCloudError = error.localizedDescription
        }
        iCloudWorking = false
        if iCloudEnabled { await refresh() }
    }

    /// Turns iCloud on, then opens the list of skills to sync so nothing is shared without a choice.
    func turnOnICloud() async {
        await enableICloud()
        if iCloudEnabled { choosingICloudSkills = true }
    }

    /// The list of skills to sync, for the chooser.
    func iCloudChoices() async -> [ICloudSyncChoice] {
        (try? await library.iCloudChoices(skills)) ?? []
    }

    /// Saves the chooser: shares, stops and leaves out the given skills, sets automatic sharing,
    /// then syncs. Returns what couldn't be done.
    func applyICloudChoices(add: [SkillLocation], stop: [String], exclude: [String], syncNewSkills: Bool) async -> [String] {
        guard iCloudEnabled else { return ["Turn on iCloud sync first."] }
        let failures = await withICloudAction {
            await library.applyICloudChoices(add: add, stop: stop, exclude: exclude)
        }
        iCloudSyncsEverything = syncNewSkills
        UserDefaults.standard.set(syncNewSkills, forKey: "iCloudSyncEverything")
        await syncICloud(reloadCatalog: true)
        return failures
    }

    /// Where a skill stands in iCloud on this Mac, or nil when it doesn't sync.
    func iCloudState(for skill: Skill) -> ICloudSkillState? {
        iCloudEnabled ? iCloudStates[skill.manifest.name] : nil
    }

    func dismissICloudNotice(_ notice: ICloudNotice) { iCloudNotices.removeAll { $0 == notice } }

    func disableICloud() async {
        guard !iCloudWorking else { return }
        iCloudEnabled = false
        iCloudSyncsEverything = false
        iCloudSkipped = []
        UserDefaults.standard.set(false, forKey: "iCloudSyncEverything")
        UserDefaults.standard.set(false, forKey: "iCloudSyncEnabled")
        iCloudReport = nil
        iCloudStates = [:]
        iCloudError = nil
        await reload()
    }

    /* ─────────────────────────────────────────────────────────
     * WHEN iCLOUD SYNCS
     *
     *   iCloud folder changes      FSEvents, ~1 s after iCloud writes there
     *                              (a download lands, another Mac's change arrives)
     *   synced folder changes      after the library rescan the change causes
     *   app becomes active         once
     *   transfers in progress      every 15 s until uploads and downloads finish,
     *                              since iCloud may finish an upload without touching the file
     *   otherwise                  every 5 min, in case an event was missed
     *
     * A request while a pass runs isn't dropped: one more pass follows. Most passes find
     * nothing changed and return from the library's cache without reading any skill.
     * ───────────────────────────────────────────────────────── */
    private enum ICloudSchedule {
        static let eventLatency: TimeInterval = 1.0
        static let tick: Duration = .seconds(15)
        static let idleInterval: TimeInterval = 5 * 60
    }

    /// Set when a sync is asked for while one runs, so another pass follows it.
    @ObservationIgnored private var iCloudSyncRequested = false
    @ObservationIgnored private var iCloudLastSync = Date.distantPast

    /// True while files are still moving between this Mac and iCloud.
    var iCloudTransfersPending: Bool {
        guard let report = iCloudReport else { return false }
        return report.downloading > 0 || report.states.values.contains(.uploading)
    }

    /// Keeps iCloud in step while sync is on: on changes in the iCloud folder, and on a timer that
    /// runs fast while transfers are pending and slow otherwise. Ends when the task is cancelled.
    func keepICloudInStep() async {
        await withTaskGroup(of: Void.self) { group in
            group.addTask { [weak self, iCloudFolder] in
                for await _ in FileWatcher.changes(in: [iCloudFolder], latency: ICloudSchedule.eventLatency) {
                    guard !Task.isCancelled else { return }
                    AtlasPerf.mark("fsevents: iCloud folder changed")
                    await self?.syncICloud()
                }
            }
            group.addTask { [weak self] in
                while !Task.isCancelled {
                    do { try await Task.sleep(for: ICloudSchedule.tick) } catch { return }
                    guard let self else { return }
                    if await self.iCloudSyncDue { await self.syncICloud() }
                }
            }
        }
    }

    private func updateICloudSyncing() {
        iCloudSyncingIndicator.update(busy: iCloudWorking, shown: iCloudSyncing) { [weak self] in self?.iCloudSyncing = $0 }
    }

    /// Whether the timer should sync now: transfers are pending, or the idle interval has passed.
    private var iCloudSyncDue: Bool {
        iCloudTransfersPending || Date().timeIntervalSince(iCloudLastSync) >= ICloudSchedule.idleInterval
    }

    /// Runs a person's iCloud change on its own: after any pass in progress, with sync marked busy
    /// until it's done.
    private func withICloudAction<T>(_ body: () async -> T) async -> T {
        while iCloudWorking { try? await Task.sleep(for: .milliseconds(100)) }
        iCloudWorking = true
        defer { iCloudWorking = false }
        return await body()
    }

    func syncICloud(reloadCatalog: Bool = false) async {
        guard iCloudEnabled else {
            if reloadCatalog { await reload() }
            return
        }
        guard !iCloudWorking else {
            iCloudSyncRequested = true
            if reloadCatalog { await reload() }
            return
        }
        iCloudWorking = true
        defer { iCloudWorking = false }
        var reloadNeeded = reloadCatalog
        repeat {
            iCloudSyncRequested = false
            if await syncICloudPass() { reloadNeeded = true }
        } while iCloudSyncRequested && iCloudEnabled
        if reloadNeeded { await reload() }
    }

    /// One pass. Returns whether the library needs rescanning.
    private func syncICloudPass() async -> Bool {
        let syncStart = ContinuousClock.now
        defer { AtlasPerf.mark("icloud sync \(ContinuousClock.now - syncStart)") }
        iCloudLastSync = Date()
        var shared = 0
        // Most passes end the way the last one did. Each result is written only when it differs,
        // so a quiet pass doesn't tell SwiftUI that anything changed.
        var error: String?
        var skipped = iCloudSkipped
        var report = iCloudReport
        do {
            if iCloudSyncsEverything {
                let summary = try await library.addAllToICloud(skills)
                shared = summary.added
                skipped = summary.skipped
            }
            report = try await library.syncICloud()
        } catch let failure {
            error = failure.localizedDescription
            // The last pass's skipped list no longer describes anything; the error says what happened.
            skipped = []
        }
        if iCloudError != error { iCloudError = error }
        if iCloudSkipped != skipped { iCloudSkipped = skipped }
        if iCloudReport != report { iCloudReport = report }
        if let states = report?.states, iCloudStates != states { iCloudStates = states }
        if let removed = report?.removedElsewhere, !removed.isEmpty { addICloudNotice(.removedElsewhere, removed) }
        if let settled = report?.settledFileConflicts, !settled.isEmpty { addICloudNotice(.settledConflict, settled) }
        return shared > 0 || report?.libraryChanged == true
    }

    func updateICloud(_ action: ICloudSkillAction) async {
        guard iCloudEnabled else { return }
        await withICloudAction {
            do {
                switch action {
                case .add(let location): try await library.addToICloud(location)
                case .stop(let location): try await library.stopSyncing(location)
                case .restore(let copy): try await library.restoreICloudCopy(copy)
                }
            } catch {
                notification = error.localizedDescription
            }
        }
        await refresh()
    }

    func loadPluginCache() async {
        guard !includesPluginCache else { return }
        includesPluginCache = true
        await reload()
    }

    func chooseProject() {
        let panel = folderPanel(title: "Add a project", prompt: "Add Project")
        panel.message = "Choose a project folder. Atlas reads its skill folders and changes nothing without asking."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task {
            do {
                let added = try await library.addProject(folder: url)
                await loadProjects()
                activateProject(added.id)
            } catch {
                notification = error.localizedDescription
            }
        }
    }

    /// Saved projects with whether each folder is still there. Migrates the old single-project setting once.
    func loadProjects() async {
        do {
            _ = try await library.migrateLegacyProjectFolder(UserDefaults.standard.string(forKey: "projectFolder"))
            projects = try await library.projectStatuses()
        } catch {
            notification = error.localizedDescription
        }
        if let id = UserDefaults.standard.string(forKey: "activeProject").flatMap(UUID.init),
           let status = projects.first(where: { $0.id == id }), status.availability.isAvailable, activeProjectID == nil {
            activeProjectID = id
            project = status.project.url
        }
    }

    func activateProject(_ id: UUID?) {
        let status = projects.first { $0.id == id }
        guard id == nil || status?.availability.isAvailable == true else { return }
        activeProjectID = id
        UserDefaults.standard.set(id?.uuidString, forKey: "activeProject")
        updateProject(status?.project.url)
    }

    func renameProject(_ id: UUID, to name: String) async {
        do { try await library.renameProject(id, to: name) } catch { notification = error.localizedDescription }
        await loadProjects()
    }

    func removeProject(_ id: UUID) async {
        do { try await library.removeProject(id) } catch { notification = error.localizedDescription }
        if activeProjectID == id { activateProject(nil) }
        await loadProjects()
    }

    func recover(_ status: ProjectStatus, _ action: ProjectRecovery) async {
        do {
            switch action {
            case .useMovedLocation(let url):
                try await library.relocateProject(status.id, to: url)
            case .locate:
                let panel = folderPanel(title: "Locate \(status.project.name)", prompt: "Use Folder")
                guard panel.runModal() == .OK, let url = panel.url else { return }
                try await library.relocateProject(status.id, to: url)
            case .connectVolume:
                break
            case .remove:
                try await library.removeProject(status.id)
            }
        } catch {
            notification = error.localizedDescription
        }
        await loadProjects()
    }

    func updateProject(_ url: URL?) {
        project = url?.resolvingSymlinksInPath().standardizedFileURL
        UserDefaults.standard.set(project?.path, forKey: "projectFolder")
        Task { await reload() }
    }

    func chooseImport() {
        let panel = folderPanel(title: "Choose a skill folder", prompt: "Review Skill")
        panel.message = "Choose the folder with SKILL.md and any supporting files."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        reviewImport(folder: url)
    }

    func reviewImport(folder: URL, reinstalling location: SkillLocation? = nil) {
        Task {
            do {
                let manifest = try await library.inspect(folder: folder)
                let inventory = try await library.inventory(folder: folder)
                if let location, inventory.fingerprint != location.fingerprint {
                    notification = "This copy changed on disk. Refresh the library and try again."
                    return
                }
                importing = ImportRequest(folder: folder, manifest: manifest, inventory: inventory, reinstallLocation: location)
            } catch {
                notification = error.localizedDescription
            }
        }
    }

    private func updateActivitySummary() {
        activitySummary = activity?.summary(for: skills)
        if let activity, let summary = activitySummary {
            unusedSkillsSummary = UnusedSkillSuggestions.summarize(skills: skills, summary: summary, scannedAt: activity.generatedAt)
        } else {
            unusedSkillsSummary = nil
        }
    }

    func refreshChangeLog() async {
        changeLog = (try? await library.loadChangeLog()) ?? ChangeLog()
    }

    func noteAtlasInstall(locationIDs: [String]) {
        suppressRiskyLocationIDs.formUnion(locationIDs)
    }

    func recordHealthFixes(_ outcome: HealthFixOutcome, skills: [Skill]) async {
        guard !outcome.applied.isEmpty else { return }
        for applied in outcome.applied {
            let skillID = skills.first { $0.locations.contains { $0.folder.path == applied.fix.folder.path } }?.id
                ?? applied.fix.skillName
            let record = ChangeRecord(
                kind: .healthFix, skillID: skillID, skillName: applied.fix.skillName,
                payload: .healthFix(HealthFixRecord(applied: applied))
            )
            try? await library.recordChange(record)
        }
        await refreshChangeLog()
    }

    func recordKeepOneCopy(skillID: String, skillName: String, result: KeepOneCopyResult) async {
        guard result.isReversible else { return }
        let payload = KeepOneCopyRecord(skillID: skillID, skillName: skillName, result: result)
        let record = ChangeRecord(kind: .keepOneCopy, skillID: skillID, skillName: skillName, payload: .keepOneCopy(payload))
        try? await library.recordChange(record)
        await refreshChangeLog()
    }

    func recordInstall(folder: URL, skillName: String, fingerprint: String, skillID: String, otherFolders: [URL] = []) async {
        let payload = InstallRecord(folder: folder, skillName: skillName, fingerprint: fingerprint, otherFolders: otherFolders)
        let record = ChangeRecord(kind: .install, skillID: skillID, skillName: skillName, payload: .install(payload))
        try? await library.recordChange(record)
        await refreshChangeLog()
    }

    private func handleRiskyNewSkills(report: HealthReport) async {
        guard RiskySkillNotifications.isEnabled, let catalog else { return }
        let current = RiskyNewSkillDetector.knownCopies(from: catalog.skills)
        let known = (try? await library.loadKnownCopies()) ?? []
        // Suppression ends only for copies this pass saw; a pass that started before an install
        // keeps it for the next one.
        let seen = Set(catalog.skills.flatMap(\.locations).map(\.id))
        if known.isEmpty {
            try? await library.saveKnownCopies(current)
            try? await library.saveReadRoots()
            suppressRiskyLocationIDs.subtract(seen)
            return
        }
        // Announcing one can ask for permission to send notifications. Leave it for the pass that
        // runs when the Welcome Tour or What's New closes.
        guard !holdsUpdatePrompt else { return }
        // Old skills in a folder Atlas has only now started reading aren't news. Without a record of
        // the folders, after an update from a version that kept none, nothing counts as new once.
        let candidates = ((try? await library.loadReadRoots()) ?? nil).map {
            RiskyNewSkillDetector.candidates(
                known: known,
                skills: catalog.skills,
                locationFindings: report.locationFindings,
                atlasInstalledLocationIDs: suppressRiskyLocationIDs,
                readBefore: $0
            )
        } ?? []
        try? await library.saveReadRoots()
        suppressRiskyLocationIDs.subtract(seen)
        try? await library.saveKnownCopies(current)
        var notified = (try? await library.loadRiskyNotified()) ?? []
        let fresh = candidates.filter { !notified.contains($0.id) }
        guard !fresh.isEmpty else { return }
        notified.formUnion(fresh.map(\.id))
        try? await library.saveRiskyNotified(notified)
        await RiskySkillNotifications.post(fresh)
    }

    func clearActivity() async {
        activity = nil
        do { try await library.clearActivity() } catch { notification = error.localizedDescription }
        activityPersistent = await library.isActivityPersistent()
    }

    /// Reads new local history for every agent Atlas understands. Only changed files are re-read.
    func scanActivity() async {
        guard !activityWorking else { return }
        activityWorking = true
        defer { activityWorking = false }
        do { activity = try await library.refreshActivity() }
        catch { notification = error.localizedDescription }
    }

    func setActivityPersistence(_ enabled: Bool) async {
        do { try await library.setActivityPersistence(enabled) } catch { notification = error.localizedDescription }
        activityPersistent = await library.isActivityPersistent()
    }

    /// Restores saved counts at launch when the person chose to keep them.
    func loadSavedActivity() async {
        activityPersistent = await library.isActivityPersistent()
        if activityPersistent { activity = await library.activitySnapshot() }
    }

    func recordOpening(_ id: String) {
        #if DEBUG
        if SnapshotCapture.folder != nil { return }
        #endif
        recentlyOpened[id] = Date()
        if recentlyOpened.count > 24 {
            recentlyOpened = Dictionary(uniqueKeysWithValues: recentlyOpened.sorted { $0.value > $1.value }.prefix(24).map { ($0.key, $0.value) })
        }
        UserDefaults.standard.set(recentlyOpened, forKey: "recentSkillViews")
    }

    func reviewRemoval(of skill: Skill, location: SkillLocation? = nil) {
        removing = RemovalRequest(skill: skill, location: location)
    }

    /// Moves copies to the Trash. With `everyMac`, synced copies also leave iCloud, with a marker
    /// that has the other Macs remove theirs; History's Undo shares them again.
    func remove(_ locations: [SkillLocation], everyMac: Bool = false) async -> [SkillRemovalFailure] {
        if everyMac, iCloudEnabled, locations.contains(where: \.isICloudManaged) {
            return await withICloudAction { await removeCopies(locations, everyMac: true) }
        }
        return await removeCopies(locations, everyMac: false)
    }

    private func removeCopies(_ locations: [SkillLocation], everyMac: Bool) async -> [SkillRemovalFailure] {
        let all = skills.flatMap(\.locations)
        let chosen = Set(locations.map(\.id))
        // A real copy that other agents read through links isn't trashed: it moves into one of the
        // links' places. That goes through the library's hand-off; everything else is recorded so
        // History can undo it.
        let handOffs = locations.filter { !$0.linksLeftBehind(removing: chosen, among: all).isEmpty }
        let handOffIDs = Set(handOffs.map(\.id))
        let trashed = locations.filter { !handOffIDs.contains($0.id) }
        let ordered = trashed.filter { $0.removalKind == .link } + trashed.filter { $0.removalKind != .link }
        var failures: [SkillRemovalFailure] = []
        var removedIDs: Set<String> = []
        for location in ordered {
            let skill = skills.first { $0.locations.contains { $0.id == location.id } }
            do {
                let (_, record) = try await library.recordedMoveToTrash(location, everyMac: everyMac)
                removedIDs.insert(location.id)
                if let skill {
                    let change = ChangeRecord(
                        kind: .removal, skillID: skill.id, skillName: skill.displayName,
                        payload: .removal(record)
                    )
                    try? await library.recordChange(change)
                }
            } catch {
                failures.append(SkillRemovalFailure(location: location, message: error.localizedDescription))
            }
        }
        var handedOff = 0
        if !handOffs.isEmpty {
            // A handed-off copy stays on this Mac for its linked agents, but still leaves the others.
            if everyMac {
                for location in handOffs where location.isICloudManaged {
                    do { try await library.removeFromICloudEverywhere(location) }
                    catch { failures.append(SkillRemovalFailure(location: location, message: error.localizedDescription)) }
                }
            }
            // Links already in the Trash can't take the copy.
            let handOffFailures = await library.moveToTrash(handOffs, among: all.filter { !removedIDs.contains($0.id) })
            handedOff = handOffs.count - handOffFailures.count
            failures += handOffFailures
        }
        let count = locations.count - failures.count
        if count > 0 {
            await refresh()
            // A handed-off copy didn't go to the Trash: agents that link to it still read it.
            let trashed = count - handedOff
            var parts: [String] = []
            if trashed > 0 { parts.append("\(trashed) \(trashed == 1 ? "copy" : "copies") moved to Trash") }
            if handedOff > 0 { parts.append("\(handedOff) kept for agents that link to \(handedOff == 1 ? "it" : "them")") }
            removalSummary = parts.joined(separator: " · ")
            await refreshChangeLog()
        }
        return failures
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

struct EditorRequest: Identifiable {
    var id: String { file.path }
    let file: URL
    let name: String
    let document: EditableSkill
}

/// Shows a busy state only once work has run for `delay`, then keeps it on screen for at least
/// half a second, so quick background passes never flash a spinner and real ones don't blink.
@MainActor
final class DelayedIndicator {
    private let delay: Duration
    private var task: Task<Void, Never>?
    private var shownAt = Date.distantPast

    init(delay: Duration) { self.delay = delay }

    /// Call whenever the work starts or stops. `set` receives the new visible state.
    func update(busy: Bool, shown: Bool, set: @escaping @MainActor (Bool) -> Void) {
        task?.cancel()
        if busy {
            guard !shown else { return }
            task = Task { [delay] in
                try? await Task.sleep(for: delay)
                guard !Task.isCancelled else { return }
                self.shownAt = .now
                set(true)
            }
        } else if shown {
            let remaining = 0.5 - Date.now.timeIntervalSince(shownAt)
            task = Task {
                if remaining > 0 { try? await Task.sleep(for: .milliseconds(Int(remaining * 1000))) }
                guard !Task.isCancelled else { return }
                set(false)
            }
        }
    }
}

/// Something sync did on its own, listed in the iCloud popover until dismissed.
struct ICloudNotice: Identifiable, Equatable {
    enum Kind { case removedElsewhere, settledConflict }
    let id = UUID()
    let kind: Kind
    var names: [String]
}

extension LibraryModel {
    /// Adds names to the notice of that kind, starting one if there isn't one yet.
    fileprivate func addICloudNotice(_ kind: ICloudNotice.Kind, _ names: [String]) {
        if let index = iCloudNotices.firstIndex(where: { $0.kind == kind }) {
            iCloudNotices[index].names = Array(Set(iCloudNotices[index].names + names)).sorted()
        } else {
            iCloudNotices.append(ICloudNotice(kind: kind, names: names.sorted()))
        }
    }
}

enum ICloudSkillAction {
    case add(SkillLocation)
    case stop(SkillLocation)
    case restore(ICloudSkillCopy)
}

struct RemovalRequest: Identifiable {
    var id: String { skill.id }
    let skill: Skill
    let location: SkillLocation?
}

struct ImportRequest: Identifiable {
    enum Source {
        case folder(URL)
        case directory(DirectoryPackage)
        case staged(StagedPackage)
    }

    let id = UUID()
    let source: Source
    let manifest: SkillManifest
    /// Everything that will be copied. Installation is checked against `fingerprint`.
    let entries: [PackageEntry]
    let excluded: [PackageEntry]
    let fingerprint: String?
    /// Why this package can't be installed, if it can't.
    let blocker: String?
    /// Starting agent choices, such as the `--agent` list of a pasted Skills CLI command.
    var suggestedAgents: [Agent] = []
    /// Starting location: true for personal folders, false for the current project, nil to keep the default.
    var suggestedPersonal: Bool?
    let reinstallLocation: SkillLocation?

    init(folder: URL, manifest: SkillManifest, inventory: PackageInventory, reinstallLocation: SkillLocation? = nil) {
        source = .folder(folder)
        self.manifest = manifest
        self.reinstallLocation = reinstallLocation
        entries = inventory.entries
        excluded = inventory.excluded
        fingerprint = inventory.fingerprint
        if let limit = inventory.limitMessage {
            blocker = limit
        } else if let entry = inventory.blockingEntries.first {
            blocker = "\(entry.path) is a link or special file. Atlas installs regular files and folders only. Replace it with a regular file, then review again."
        } else {
            blocker = nil
        }
    }

    init(staged: StagedPackage) {
        source = .staged(staged)
        reinstallLocation = nil
        manifest = staged.manifest
        entries = staged.inventory.entries
        excluded = staged.inventory.excluded
        fingerprint = staged.inventory.fingerprint
        if let limit = staged.inventory.limitMessage {
            blocker = limit
        } else if let entry = staged.inventory.blockingEntries.first {
            blocker = "\(entry.path) is a link or special file. Atlas installs regular files and folders only."
        } else {
            blocker = nil
        }
    }

    init(package: DirectoryPackage) {
        source = .directory(package)
        reinstallLocation = nil
        manifest = package.manifest
        entries = package.entries
        excluded = []
        fingerprint = nil
        blocker = nil
    }
}
