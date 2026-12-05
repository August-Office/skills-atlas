import AppKit
import AtlasCore
import KeyboardShortcuts
import SwiftUI

/// The Welcome Tour: whether it's up, and which step it's on. It opens once for everyone, new or
/// updating, and from the Help menu after that. Its views are in WelcomeTourView.swift.
@MainActor
@Observable
final class WelcomeTour {
    enum Step: Int, CaseIterable, Identifiable {
        case welcome, sources, agents, find, ready

        var id: Int { rawValue }
        var position: String { "Step \(rawValue + 1) of \(Self.allCases.count)" }
    }

    static let recordKey = "welcomeTour"

    private(set) var isPresented = false
    private(set) var step = Step.welcome
    /// Which way the last move went, so the text enters from the side it's coming from.
    private(set) var movesForward = true
    /// The person pressed the Quick Find shortcut on the Quick Find step.
    private(set) var triedQuickFind = false
    /// Runs when the tour closes, for work that waited so it wouldn't prompt over it.
    @ObservationIgnored var onEnd: (() -> Void)?

    /// The person has finished or skipped the tour before.
    static var isSeen: Bool { saved == .seen }

    private static var saved: WelcomeTourRecord? {
        UserDefaults.standard.string(forKey: recordKey).flatMap(WelcomeTourRecord.init)
    }

    func startIfUnseen() {
        guard WelcomeTourRecord.opensAtLaunch(saved: Self.saved, isAutomated: Self.isAutomatedRun) else { return }
        save(.pending)
        start()
    }

    func start() {
        step = .welcome
        movesForward = true
        triedQuickFind = false
        isPresented = true
    }

    /// Finishing and skipping are the same: either way the person has seen it.
    func end() {
        guard isPresented else { return }
        save(.seen)
        leave()
    }

    /// Closes the tour without counting it as seen, for someone who went to do something else. One
    /// that opened on its own opens again at the next launch.
    func leave() {
        guard isPresented else { return }
        isPresented = false
        onEnd?()
    }

    func go(to next: Step) {
        guard next != step else { return }
        movesForward = next.rawValue > step.rawValue
        step = next
    }

    func advance() { Step(rawValue: step.rawValue + 1).map(go(to:)) }
    func goBack() { Step(rawValue: step.rawValue - 1).map(go(to:)) }

    /// Quick Find's shortcut, while the tour has the keyboard: it lights the keys instead of opening
    /// the panel over the tour. False leaves it to Quick Find, such as when another app is in front.
    func takesQuickFindShortcut() -> Bool {
        guard isPresented, NSApp.isActive,
              NSApp.keyWindow?.identifier?.rawValue.hasPrefix("library") == true else { return false }
        noteQuickFindTried()
        return true
    }

    func noteQuickFindTried() {
        if step == .find { triedQuickFind = true }
    }

    private func save(_ record: WelcomeTourRecord) {
        guard !Self.isAutomatedRun else { return }
        UserDefaults.standard.set(record.rawValue, forKey: Self.recordKey)
    }

    /// Screenshot, fixture and timing runs, which show the screens as they are.
    static var isAutomatedRun: Bool {
        #if DEBUG
        FixtureMode.isActive || SnapshotCapture.folder != nil || ProcessInfo.processInfo.environment["ATLAS_PERF"] != nil
        #else
        false
        #endif
    }
}

extension View {
    /// Shows the Welcome Tour over the library while it's up. The library and its toolbar leave the
    /// window meanwhile, so nothing under the tour can be clicked, focused, reached by a shortcut or
    /// read by VoiceOver. `findSkill` opens Home's search.
    func welcomeTour(_ model: LibraryModel, findSkill: @escaping () -> Void) -> some View {
        modifier(WelcomeTourCover(model: model, findSkill: findSkill))
    }
}

private struct WelcomeTourCover: ViewModifier {
    @Environment(\.atlasReduceMotion) private var reduceMotion
    let model: LibraryModel
    let findSkill: () -> Void

    func body(content: Content) -> some View {
        let tour = model.tour
        // The library comes and goes at once: animating a split view in or out of the window also
        // animates the window's size limits. Only the tour over it fades.
        Group {
            if tour.isPresented { Color.clear } else { content }
        }
        .overlay {
            ZStack {
                if tour.isPresented {
                    WelcomeTourView(model: model, tour: tour, findSkill: findSkill)
                        .toolbarBackground(.hidden, for: .windowToolbar)
                        .transition(.opacity)
                }
            }
            .animation(AtlasMotion.easeOut(reduceMotion ? 0.2 : 0.35), value: tour.isPresented)
        }
        // Asking for something in the library, from Quick Find, the menu bar or a notification, is
        // leaving the tour.
        .onChange(of: model.revealSkillID) { _, id in if id != nil { tour.leave() } }
        .onChange(of: model.revealFilter) { _, filter in if filter != nil { tour.leave() } }
        .onReceive(NotificationCenter.default.publisher(for: RiskySkillNotifications.openSkillNotification)) { _ in tour.leave() }
    }
}

/// Hides the window's title while the tour is up, so its canvas fills the window, and puts it back after.
struct WelcomeTitleBar: NSViewRepresentable {
    func makeNSView(context: Context) -> TitleBarView { TitleBarView() }
    func updateNSView(_ view: TitleBarView, context: Context) {}

    final class TitleBarView: NSView {
        private var previous: (visibility: NSWindow.TitleVisibility, separator: NSTitlebarSeparatorStyle)?
        private var observation: NSKeyValueObservation?

        override func viewWillMove(toWindow next: NSWindow?) {
            super.viewWillMove(toWindow: next)
            observation = nil
            guard let window, let previous else { return }
            window.titleVisibility = previous.visibility
            window.titlebarSeparatorStyle = previous.separator
            self.previous = nil
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window else { return }
            previous = (window.titleVisibility, window.titlebarSeparatorStyle)
            window.titleVisibility = .hidden
            window.titlebarSeparatorStyle = .none
            // SwiftUI shows the title again whenever it works out the title bar.
            observation = window.observe(\.titleVisibility) { window, _ in
                MainActor.assumeIsolated {
                    if window.titleVisibility != .hidden { window.titleVisibility = .hidden }
                }
            }
        }
    }
}

/// Help → What’s New and Help → Welcome Tour.
struct WelcomeTourCommands: Commands {
    let model: LibraryModel

    var body: some Commands {
        CommandGroup(before: .help) {
            Button("What’s New") {
                QuickFind.shared.showLibrary()
                model.whatsNew = .all()
            }
            .disabled(model.presentsSheet)
            Button("Welcome Tour") {
                QuickFind.shared.showLibrary()
                model.tour.start()
            }
            .disabled(model.presentsSheet)
        }
    }
}

// MARK: - What the tour shows

/// The person's own library, worked out once per scan for the tour's illustrations.
struct WelcomeLibrary: Equatable {
    /// Someone who put skills on this Mac, with how many.
    struct Source: Identifiable, Equatable {
        enum Mark: Equatable { case agent(Agent), atlas, symbol(String) }

        let id: String
        let name: String
        let mark: Mark
        /// "38 built in" or "6 skills". Empty when there's nothing to count yet.
        let detail: String
        let count: Int
        let help: String
    }

    /// A skill to show in full, with the agents on this Mac that can read it.
    struct Sample: Identifiable, Equatable {
        let id: String
        let name: String
        let readers: [Agent]
    }

    /// One pixel in the sky for one skill.
    struct Star: Equatable {
        let skillID: String
        /// Index into `sources`.
        let source: Int
    }

    var skillCount = 0
    /// Agents on this Mac.
    var agents: [Agent] = []
    /// Agents on this Mac that can read at least one skill.
    var agentsWithSkills: [Agent] = []
    var sources: [Source] = []
    var samples: [Sample] = []
    var stars: [Star] = []

    /// Past this the sky is full, and every pixel stands for several skills.
    static let starLimit = 540
    static let sourceLimit = 6
    static let sampleLimit = 4

    init() {}

    @MainActor
    init(_ model: LibraryModel) {
        let skills = model.skills.filter { !$0.isCacheOnly }
        skillCount = skills.count
        agents = model.relevantAgents
        agentsWithSkills = agents.filter { model.skillCountsByAgent[$0, default: 0] > 0 }
        samples = Self.samples(skills, agents: agents)

        let groups = Self.groups(skills)
        // Nothing to count yet: where skills will come from, without numbers.
        sources = groups.isEmpty ? Self.possibleSources(agents) : groups.map(\.source)
        var sourceOfSkill: [String: Int] = [:]
        for (index, group) in groups.enumerated() {
            for id in group.skillIDs where sourceOfSkill[id] == nil { sourceOfSkill[id] = index }
        }
        stars = skills.map { Star(skillID: $0.id, source: sourceOfSkill[$0.id] ?? 0) }.sorted { $0.source < $1.source }
        if stars.count > Self.starLimit {
            let all = stars
            stars = (0..<Self.starLimit).map { all[$0 * all.count / Self.starLimit] }
        }
    }

    /// Step one's result, in one line.
    var summary: String {
        let skills = Self.skillsText(skillCount)
        let agentCount = skillCount > 0 ? agentsWithSkills.count : agents.count
        let agentText = "\(agentCount) \(agentCount == 1 ? "agent" : "agents")"
        return switch (skillCount > 0, agentCount > 0) {
        case (true, true): "Found \(skills) in \(agentText)"
        case (true, false): "Found \(skills)"
        case (false, true): "Found \(agentText) and no skills yet"
        case (false, false): "No skills on this Mac yet"
        }
    }

    static func skillsText(_ count: Int) -> String { "\(count.formatted()) \(count == 1 ? "skill" : "skills")" }

    // MARK: Sources

    private struct Group {
        let source: Source
        let skillIDs: [String]
    }

    /// The installers with the most skills, the rest together, and skills nothing recorded, last.
    private static func groups(_ skills: [Skill]) -> [Group] {
        var ids: [SkillInstaller: [String]] = [:]
        var kinds: [SkillInstaller: Set<String>] = [:]
        var unrecorded: [String] = []
        for skill in skills {
            let installers = skill.installers
            if installers.isEmpty { unrecorded.append(skill.id) }
            for installer in installers { ids[installer, default: []].append(skill.id) }
            for attribution in skill.activeLocations.compactMap(\.attribution) {
                kinds[attribution.installer, default: []].insert(kind(attribution))
            }
        }
        var groups = ids.sorted { $0.value.count == $1.value.count ? $0.key < $1.key : $0.value.count > $1.value.count }
            .map { installer, ids in
                // "38 built in" when they all came the same way, and a plain count when they didn't.
                let how = kinds[installer].flatMap { $0.count == 1 ? $0.first : nil } ?? ""
                return Group(source: Source(id: installer.id, name: installer.name, mark: mark(installer),
                                            detail: how.isEmpty ? skillsText(ids.count) : "\(ids.count.formatted()) \(how)",
                                            count: ids.count, help: help(installer)),
                             skillIDs: ids)
            }
        let room = sourceLimit - (unrecorded.isEmpty ? 0 : 1)
        if groups.count > room {
            let rest = Array(Set(groups[(room - 1)...].flatMap(\.skillIDs)))
            groups = groups.prefix(room - 1) + [Group(source: Source(id: "others", name: "Others", mark: .symbol("ellipsis"),
                                                                     detail: skillsText(rest.count), count: rest.count,
                                                                     help: "Added in other ways"),
                                                      skillIDs: rest)]
        }
        if !unrecorded.isEmpty {
            groups.append(Group(source: Source(id: "unrecorded", name: "No Record", mark: .symbol("folder"),
                                               detail: skillsText(unrecorded.count), count: unrecorded.count,
                                               help: "Nothing on this Mac says who added these."),
                                skillIDs: unrecorded))
        }
        return groups
    }

    private static func possibleSources(_ agents: [Agent]) -> [Source] {
        (agents.prefix(3).map(SkillInstaller.agent) + [.skillsCLI, .atlas]).map {
            Source(id: $0.id, name: $0.name, mark: mark($0), detail: "", count: 0, help: help($0))
        }
    }

    private static func mark(_ installer: SkillInstaller) -> Source.Mark {
        switch installer {
        case .agent(let agent): .agent(agent)
        case .atlas: .atlas
        case .skillsCLI: .symbol("terminal")
        case .githubCLI: .symbol("chevron.left.forwardslash.chevron.right")
        case .iCloud: .symbol("icloud")
        }
    }

    private static func help(_ installer: SkillInstaller) -> String {
        switch installer {
        case .agent(let agent): "Came with \(agent.name) or its plugins"
        case .atlas: "Installed with Skills Atlas"
        case .skillsCLI: "Installed with the Skills CLI"
        case .githubCLI: "Installed with GitHub CLI"
        case .iCloud: "Synced from another Mac"
        }
    }

    private static func kind(_ attribution: SkillInstallAttribution) -> String {
        switch attribution {
        case .builtIn: "built in"
        case .plugin, .cache: "from plugins"
        case .account: "synced"
        case .atlas, .atlasManaged, .skillsCLI, .githubCLI, .iCloud: ""
        }
    }

    // MARK: Samples

    /// Skills that reach the most agents first, preferring ones that reach a different set, so
    /// choosing another row lights different agents.
    private static func samples(_ skills: [Skill], agents: [Agent]) -> [Sample] {
        var all = skills.map { skill -> Sample in
            let found = Set(skill.activeLocations.flatMap(\.agents))
            return Sample(id: skill.id, name: skill.displayName, readers: agents.filter(found.contains))
        }
        all.sort { a, b in
            if a.readers.count != b.readers.count { return a.readers.count > b.readers.count }
            return a.name.localizedStandardCompare(b.name) == .orderedAscending
        }
        var seen = Set<[Agent]>()
        let distinct: [Sample] = Array(all.filter { seen.insert($0.readers).inserted }.prefix(sampleLimit))
        var chosen = Set(distinct.map(\.id))
        for sample in all where chosen.count < sampleLimit { chosen.insert(sample.id) }
        return all.filter { chosen.contains($0.id) }
    }
}
