import AtlasCore
import Charts
import SwiftUI

/* ─────────────────────────────────────────────────────────
 * HOME ENTRANCE STORYBOARD   (first visit after launch only)
 *
 *    0ms   orb fades in, rises 10 pt
 *   90ms   title and library summary fade in, rise 8 pt
 *  170ms   search field and suggestions fade in, rise 8 pt
 *  250ms   stat tiles fade in, rise 8 pt
 *  330ms   attention, recents, usage and Discover fade in
 *
 * Later visits show everything at once: Home is opened often, and
 * replaying the sequence every time would only slow people down.
 * Reduce Motion skips straight to the end.
 * ───────────────────────────────────────────────────────── */
private enum Entrance {
    /// Delay of each stage from the start, in milliseconds.
    static let timing = [0, 90, 170, 250, 330]
    static let art = 1, title = 2, search = 3, stats = 4, content = 5
    static let done = 5
    static let rise: CGFloat = 8
    static let artRise: CGFloat = 10
    static let spring = Animation.spring(duration: 0.55, bounce: 0)
}

struct HomeDashboard: View {
    @Environment(\.atlasReduceMotion) private var reduceMotion
    let model: LibraryModel
    /// Skills.sh search, shared with the inspector's "find on Skills.sh" links.
    @Bindable var search: DirectorySearch
    /// A one-shot request from elsewhere in the app, such as the Install menu. Cleared when handled.
    @Binding var request: HomeRequest?
    let browseLibrary: () -> Void
    let openSkill: (String) -> Void
    var searchLibrary: (String) -> Void = { _ in }
    var openICloud: () -> Void = {}
    /// Opens a Library Tools page, such as Health or Updates, from a stat tile.
    var openTool: (LibraryFilter) -> Void = { _ in }

    @MainActor private static var entrancePlayed = false
    @State private var stage = HomeDashboard.entrancePlayed ? Entrance.done : 0
    @State private var query = ""
    @AppStorage("homeSearchScope") private var scope = HomeSearchScope.directory
    @State private var focusField = 0
    /// Bumped when a pasted Skills CLI command goes to Install From a Source.
    @State private var sourcesScrolls = 0
    @State private var orb = OrbState()
    @State private var reviewUnused = false

    private struct DailyCalls: Identifiable {
        let date: Date
        let count: Int
        var id: Date { date }
    }

    private struct SkillEntry: Identifiable {
        let skill: Skill
        let date: Date
        /// Nil when the group title already says what happened ("Recently Opened").
        let detail: String?
        var id: String { skill.id }
    }

    @State private var cache = SkillListCache()

    /// Read several times per render, so it's filtered once per catalog, not once per read.
    private var skills: [Skill] { cache.libraryOnly(model: model) }

    var body: some View {
        ScrollViewReader { proxy in
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                if isEmptyLibrary {
                    hero
                } else {
                    header
                    stats
                        .padding(.top, AtlasSpace.xl)
                        .entrance(stage >= Entrance.stats, rise: Entrance.rise)
                }
                VStack(alignment: .leading, spacing: AtlasSpace.xl) {
                    if model.hasLoaded && !skills.isEmpty {
                        attention
                        recents
                        usage
                    }
                    discoverHeading
                    FeaturedCollectionsSection(model: model) { sourcesScrolls += 1 }
                        .id(Section.featured)
                    DirectoryView(search: search, model: model, openLibrarySkill: openSkill)
                        .id(Section.directory)
                    DiscoverSourcesSection(model: model, openLibrarySkill: openSkill)
                        .id(Section.sources)
                }
                .padding(.top, isEmptyLibrary ? 48 : AtlasSpace.xl)
                .entrance(stage >= Entrance.content, rise: Entrance.rise)
            }
            // A dashboard uses the width for side-by-side panels; very wide windows still add margin.
            .frame(maxWidth: 1040)
            .padding(.horizontal, AtlasSpace.page)
            .padding(.top, AtlasSpace.xl)
            .padding(.bottom, AtlasSpace.page)
            .frame(maxWidth: .infinity)
            .animation(reduceMotion ? nil : AtlasMotion.easeOut(0.22), value: model.activitySummary == nil)
        }
        .background(AtlasColor.canvas)
        // Results and the source field sit below the fold: bring them up when they're asked for.
        .onChange(of: search.request?.id) { _, id in
            if id != nil { scroll(proxy, to: .directory) }
        }
        // Again once results arrive: the list above them can still be settling when the search starts.
        .onChange(of: search.hasResults) { _, loaded in
            if loaded { scroll(proxy, to: .directory) }
        }
        .onChange(of: sourcesScrolls) { scroll(proxy, to: .sources) }
        // Initial too: the request often creates Home, so it's already set when Home first appears.
        .onChange(of: request, initial: true) { _, request in
            guard let request else { return }
            self.request = nil
            switch request {
            case .searchSkillsSh:
                scope = .directory
                focusField += 1
            case .showResults:
                scrollSoon(proxy, to: .directory)
            case .showSources:
                scrollSoon(proxy, to: .sources)
            case .showFeatured:
                scrollSoon(proxy, to: .featured)
            }
        }
        }
        .coordinateSpace(name: Self.space)
        .onContinuousHover(coordinateSpace: .named(Self.space), perform: pointerMoved)
        .task { await playEntrance() }
        .sheet(isPresented: $reviewUnused) {
            if let unused = model.unusedSkillsSummary {
                UnusedSkillsReviewSheet(summary: unused, model: model)
            }
        }
    }

    /// A first run, or a library with nothing in it: Home stays a welcome, not a dashboard of zeros.
    private var isEmptyLibrary: Bool { model.hasLoaded && skills.isEmpty }

    private nonisolated static let space = "home"

    private enum Section: Hashable { case featured, directory, sources }

    /// For requests that arrive with Home: waits a moment so the page has laid out before scrolling.
    private func scrollSoon(_ proxy: ScrollViewProxy, to section: Section) {
        Task {
            try? await Task.sleep(for: .milliseconds(150))
            scroll(proxy, to: section)
        }
    }

    private func scroll(_ proxy: ScrollViewProxy, to section: Section) {
        withAnimation(reduceMotion ? nil : .spring(duration: 0.5, bounce: 0)) {
            proxy.scrollTo(section, anchor: .top)
        }
    }

    /// Points the orb's light at the pointer anywhere on Home; turns it back to rest when it leaves.
    private func pointerMoved(_ phase: HoverPhase) {
        guard !reduceMotion else { return }
        switch phase {
        case .active(let location):
            guard let centre = orb.centre else { return }
            let offset = CGVector(dx: location.x - centre.x, dy: location.y - centre.y)
            let distance = hypot(offset.dx, offset.dy)
            guard distance > 1 else { return }
            let toward = CGVector(dx: offset.dx / distance, dy: offset.dy / distance)
            let reach = OrbMotion.maxLean * min(1, distance / OrbMotion.leanDistance)
            withAnimation(OrbMotion.follow) {
                orb.direction = toward
                orb.glow = max(0, 1 - distance / OrbMotion.nearDistance)
                orb.lean = CGVector(dx: toward.dx * reach, dy: toward.dy * reach)
            }
        case .ended:
            withAnimation(OrbMotion.settle) {
                orb.direction = OrbMotion.restDirection
                orb.glow = 0
                orb.lean = .zero
            }
        }
    }

    private func playEntrance() async {
        guard stage < Entrance.done else { return }
        Self.entrancePlayed = true
        if reduceMotion {
            stage = Entrance.done
            return
        }
        var elapsed = 0
        for (index, delay) in Entrance.timing.enumerated() {
            try? await Task.sleep(for: .milliseconds(delay - elapsed))
            elapsed = delay
            withAnimation(Entrance.spring) { stage = index + 1 }
        }
    }

    // MARK: Header

    /// The dashboard's top: a header panel with the orb beside the title, today's date, a summary
    /// of the library and quick ways in; then search, full width, under it.
    private var header: some View {
        VStack(alignment: .leading, spacing: 0) {
            headerPanel

            Group {
                if !model.hasLoaded {
                    AtlasProgress("Looking for skills on this Mac")
                        .frame(height: HomeSearchField.height)
                } else {
                    searchField
                }
            }
            .padding(.top, AtlasSpace.xl)
            .entrance(stage >= Entrance.search, rise: Entrance.rise)

            if model.hasLoaded {
                suggestions
                    .padding(.top, AtlasSpace.m)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .entrance(stage >= Entrance.search, rise: 0)
            }
        }
    }

    private enum HeaderLayout {
        /// One bitmap pixel to one point: two Retina pixels each, so the orb stays crisp. Sizes
        /// between the whole steps (0.5, 1, 1.5) would draw uneven pixels.
        static let orbScale: CGFloat = 1
        /// The aura's empty margin around the orb, pulled in so the orb sits close to the title.
        static let orbBleed: CGFloat = 20
        static let padding = AtlasSpace.xl
    }

    private var headerPanel: some View {
        let shape = RoundedRectangle(cornerRadius: AtlasRadius.card, style: .continuous)
        return HStack(alignment: .center, spacing: AtlasSpace.xl) {
            HomeOrb(state: orb, space: Self.space, scale: HeaderLayout.orbScale)
                .padding(-HeaderLayout.orbBleed)
                .entrance(stage >= Entrance.art, rise: Entrance.artRise)

            VStack(alignment: .leading, spacing: 0) {
                Text(AtlasClock.now.formatted(.dateTime.weekday(.wide).month(.wide).day()))
                    .font(AtlasFont.label)
                    .foregroundStyle(AtlasColor.muted)
                Text("Your Skill Library")
                    .atlasTitle()
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .padding(.top, AtlasSpace.xs)
                    .accessibilityAddTraits(.isHeader)
                Text(librarySummary)
                    .font(AtlasFont.detail)
                    .foregroundStyle(AtlasColor.muted)
                    .contentTransition(.numericText())
                    .lineLimit(1)
                    .padding(.top, 6)
                if model.hasLoaded {
                    headerActions.padding(.top, AtlasSpace.l)
                }
            }
            .entrance(stage >= Entrance.title, rise: Entrance.rise)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, HeaderLayout.padding + HeaderLayout.orbBleed / 2)
        .padding(.vertical, HeaderLayout.padding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(AtlasColor.inset, in: shape)
        .overlay(shape.strokeBorder(AtlasColor.border).allowsHitTesting(false))
    }

    /// Quick ways in from the header: the library itself, a folder install, and iCloud when it's on.
    private var headerActions: some View {
        let browse = Button(action: browseLibrary) { Label("Browse Library", systemImage: "square.grid.2x2") }
            .help("Show every skill on this Mac")
        let install = Button(action: model.chooseImport) { Label("Install from a Folder…", systemImage: "folder") }
            .help("Install a skill you already have on disk")
        let iCloud = Button(action: openICloud) {
            Label(iCloudStatus, systemImage: iCloudNeedsReview ? "exclamationmark.icloud" : "icloud")
        }
        .help("Show iCloud sync")
        // Narrow windows drop the folder install first (it's also in the Install menu), then iCloud
        // (also in the toolbar). Browse Library always stays.
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: AtlasSpace.s) { browse; install; if model.iCloudEnabled { iCloud } }
            HStack(spacing: AtlasSpace.s) { browse; if model.iCloudEnabled { iCloud } }
            browse
        }
        .buttonStyle(AtlasButtonStyle())
        .lineLimit(1)
    }

    /// "8 skills · 3 agents · 1 project", leaving out what's zero.
    private var librarySummary: String {
        guard model.hasLoaded else { return "Looking for skills on this Mac…" }
        func count(_ value: Int, _ noun: String) -> String? {
            value == 0 ? nil : "\(value.formatted()) \(noun)\(value == 1 ? "" : "s")"
        }
        return [count(skills.count, "skill"), count(model.relevantAgents.count, "agent"), count(model.projects.count, "project")]
            .compactMap { $0 }.joined(separator: " · ")
    }

    private var searchField: some View {
        HomeSearchField(scope: effectiveScope, libraryCount: skills.count,
                        text: effectiveScope.wrappedValue == .library ? $query : $search.query,
                        canSubmit: effectiveScope.wrappedValue == .library ? !query.trimmingCharacters(in: .whitespaces).isEmpty : search.canSubmit,
                        focusTrigger: focusField, submit: submit)
    }

    // MARK: Stats

    /// Four numbers that answer "is everything all right?" at a glance. Each opens the page that explains it.
    private var stats: some View {
        let tiles = [skillsTile, healthTile, updatesTile, usesTile]
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: AtlasSpace.m) {
                ForEach(tiles) { DashboardTile(tile: $0).frame(minWidth: 150) }
            }
            Grid(horizontalSpacing: AtlasSpace.m, verticalSpacing: AtlasSpace.m) {
                GridRow { DashboardTile(tile: tiles[0]); DashboardTile(tile: tiles[1]) }
                GridRow { DashboardTile(tile: tiles[2]); DashboardTile(tile: tiles[3]) }
            }
        }
    }

    private var skillsTile: DashboardTile.Model {
        let agents = model.relevantAgents.count
        return .init(id: "skills", title: "Skills", icon: "square.grid.2x2",
                     value: model.hasLoaded ? skills.count.formatted() : "–",
                     detail: agents == 0 ? "On this Mac" : "Across \(agents) \(agents == 1 ? "agent" : "agents")",
                     help: "Browse every skill on this Mac", action: browseLibrary)
    }

    private var healthTile: DashboardTile.Model {
        let count = model.healthAttentionCount
        let counts = model.healthReport?.countsBySeverity ?? [:]
        let critical = counts[.critical] ?? 0, warnings = counts[.warning] ?? 0
        let detail = if model.healthReport == nil { "Checking…" }
                     else if count == 0 { "All clear" }
                     else {
                         [critical > 0 ? "\(critical) critical" : nil,
                          warnings > 0 ? "\(warnings) \(warnings == 1 ? "warning" : "warnings")" : nil]
                             .compactMap { $0 }.joined(separator: ", ")
                     }
        return .init(id: "health", title: "Health", icon: "stethoscope",
                     value: model.healthReport == nil ? "–" : count.formatted(), detail: detail,
                     attention: count > 0, help: "Open Health") { openTool(.health) }
    }

    private var updatesTile: DashboardTile.Model {
        let count = model.outdatedSkillIDs.count
        return .init(id: "updates", title: "Updates", icon: "arrow.down.circle",
                     value: count.formatted(), detail: count == 0 ? "None found" : "Ready to install",
                     quiet: count == 0, help: "Open Updates") { openTool(.updates) }
    }

    private var usesTile: DashboardTile.Model {
        guard let summary = model.activitySummary else {
            return .init(id: "uses", title: "Uses · 14 Days", icon: "chart.bar", value: "–",
                         detail: "Not scanned yet", quiet: true, help: "Open Activity") { openTool(.activity) }
        }
        let total = recentCalls(summary).reduce(0) { $0 + $1.count }
        return .init(id: "uses", title: "Uses · 14 Days", icon: "chart.bar", value: total.formatted(),
                     detail: total == 0 ? "No confirmed uses" : "Confirmed in agent history",
                     quiet: total == 0, help: "Open Activity") { openTool(.activity) }
    }

    // MARK: Attention

    /// What Atlas suggests doing next, in one place. Hidden when there's nothing to do.
    @ViewBuilder
    private var attention: some View {
        let conflicts = model.iCloudConflicts
        let tidy = model.tidyUpPlan.flatMap { $0.isEmpty ? nil : $0 }
        let unused = model.unusedSkillsSummary
        if !conflicts.isEmpty || tidy != nil || unused != nil {
            DetailGroup(title: "Suggested", icon: "sparkles") {
                VStack(alignment: .leading, spacing: 0) {
                    // Most urgent first: a conflict holds back sync for that skill until it's settled.
                    let rows: [AnyView] = [
                        conflicts.isEmpty ? nil : AnyView(
                            attentionRow(title: conflicts.count == 1 ? "1 skill changed here and on another Mac"
                                                                      : "\(conflicts.count) skills changed here and on another Mac",
                                         detail: "Atlas kept both copies and stopped syncing \(conflicts.count == 1 ? "it" : "them") until you choose one.",
                                         action: "Resolve…", help: "Compare this Mac’s copy with iCloud’s and keep one") {
                                model.resolvingICloudConflicts = true
                            }
                            .disabled(model.presentsSheet)),
                        tidy.map { tidy in AnyView(
                            attentionRow(title: "Your library could be tidier", detail: tidy.summary,
                                         action: "Tidy Up…", help: "Review the fixes and identical copies Atlas can sort out, then apply them together") {
                                model.tidyingUp = true
                            }
                            .disabled(model.presentsSheet)) },
                        unused.map { unused in AnyView(
                            attentionRow(title: "\(unused.count) \(unused.count == 1 ? "skill hasn’t" : "skills haven’t") been used in 90 days",
                                         detail: unused.explanation, action: "Review…",
                                         help: "Choose which unused skills to keep") { reviewUnused = true }) },
                    ].compactMap { $0 }
                    ForEach(rows.indices, id: \.self) { index in
                        if index > 0 { AtlasDivider().padding(.vertical, AtlasSpace.s) }
                        rows[index]
                    }
                }
            }
            .transition(.opacity)
        }
    }

    private func attentionRow(title: String, detail: String, action: String, help: String, perform: @escaping () -> Void) -> some View {
        HStack(alignment: .center, spacing: AtlasSpace.m) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(AtlasFont.label)
                Text(detail).font(AtlasFont.caption).foregroundStyle(AtlasColor.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: AtlasSpace.s)
            Button(action, action: perform)
                .buttonStyle(AtlasButtonStyle())
                .fixedSize()
                .help(help)
        }
        .accessibilityElement(children: .contain)
    }

    // MARK: Discover

    private var discoverHeading: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(isEmptyLibrary ? "Start Here" : "Discover")
                .atlasHeading()
                .accessibilityAddTraits(.isHeader)
            Text("Collections, popular skills and other places to install from.")
                .font(AtlasFont.caption)
                .foregroundStyle(AtlasColor.muted)
        }
        .padding(.top, isEmptyLibrary ? 0 : AtlasSpace.l)
    }

    // MARK: Hero

    /// The welcome for an empty library: the orb at full size, centred, with search below.
    private var hero: some View {
        VStack(spacing: 0) {
            HomeOrb(state: orb, space: Self.space)
                .entrance(stage >= Entrance.art, rise: Entrance.artRise)
                .padding(.bottom, AtlasSpace.xl)

            VStack(spacing: 6) {
                Text("Find Your First Skill")
                    .atlasTitle()
                    .multilineTextAlignment(.center)
                    .accessibilityAddTraits(.isHeader)
                Text("Skills give your coding agents instructions for specific tasks. Browse the directory or install a skill you already have.")
                    .font(AtlasFont.detail)
                    .foregroundStyle(AtlasColor.muted)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .entrance(stage >= Entrance.title, rise: Entrance.rise)

            searchField
                .padding(.top, AtlasSpace.xl)
                .entrance(stage >= Entrance.search, rise: Entrance.rise)

            suggestions
                .padding(.top, AtlasSpace.l)
                .entrance(stage >= Entrance.search, rise: 0)
        }
        .frame(maxWidth: .infinity)
    }

    /// The chosen scope, except that an empty library can only search Skills.sh.
    private var effectiveScope: Binding<HomeSearchScope> {
        Binding(get: { skills.isEmpty ? .directory : scope }, set: { scope = $0 })
    }

    private func submit() {
        switch effectiveScope.wrappedValue {
        case .library:
            let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return }
            searchLibrary(text)
        case .directory:
            if search.submitFromField() { sourcesScrolls += 1 }
        }
    }

    /// Starting points under the search field, like a chat app's suggestions: topics on Skills.sh,
    /// or ways into the library.
    @ViewBuilder
    private var suggestions: some View {
        Group {
            if effectiveScope.wrappedValue == .directory {
                let topics = DirectorySearch.topics
                // One row when it fits, otherwise two rows of three.
                ViewThatFits(in: .horizontal) {
                    topicRow(topics)
                    VStack(spacing: AtlasSpace.s) {
                        topicRow(Array(topics.prefix(3)))
                        topicRow(Array(topics.dropFirst(3)))
                    }
                }
            }
            // Library search needs no suggestions: the header already offers Browse Library and a folder install.
        }
        .buttonStyle(AtlasButtonStyle())
        .foregroundStyle(AtlasColor.muted)
    }

    private func topicRow(_ topics: [String]) -> some View {
        HStack(spacing: AtlasSpace.s) {
            ForEach(topics, id: \.self) { topic in
                Button(topic) {
                    search.query = topic
                    search.submit()
                }
                .help("Search Skills.sh for \(topic.lowercased()) skills")
            }
        }
    }

    private var iCloudNeedsReview: Bool {
        model.iCloudError != nil || model.iCloudReport?.issues.isEmpty == false || !model.iCloudConflicts.isEmpty
    }

    private var iCloudStatus: String {
        if iCloudNeedsReview { return "Review iCloud Sync" }
        guard let report = model.iCloudReport else { return "Checking iCloud…" }
        return "\(report.count) in iCloud"
    }

    private var usage: some View {
        DetailGroup(title: "Skill Usage", icon: "chart.bar.xaxis") {
            if let summary = model.activitySummary {
                HStack(spacing: AtlasSpace.m) {
                    ForEach(Library.activityAgents.filter(summary.scannedAgents.contains)) { agent in
                        AgentLabel(agent: agent)
                    }
                }
                .font(AtlasFont.caption)
                .foregroundStyle(AtlasColor.muted)
                .transition(.opacity)
                usageBreakdown(summary)
                    .transition(.opacity)
                AtlasDivider()
            } else {
                VStack(alignment: .leading, spacing: AtlasSpace.xs) {
                    Text("Last 14 Days").font(AtlasFont.label).accessibilityAddTraits(.isHeader)
                    emptyText("Scan local agent history to see daily skill uses and your most-used skills.")
                }
                .transition(.opacity)
            }
            ActivityScanButton(model: model)
        }
    }

    private func usageBreakdown(_ summary: ActivitySummary) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .top, spacing: AtlasSpace.xl) {
                usageChart(summary).frame(minWidth: 310)
                mostUsed(summary).frame(minWidth: 220, idealWidth: 250, maxWidth: 270)
            }
            VStack(alignment: .leading, spacing: AtlasSpace.l) {
                usageChart(summary)
                AtlasDivider()
                mostUsed(summary)
            }
        }
    }

    private func usageChart(_ summary: ActivitySummary) -> some View {
        let days = recentCalls(summary)
        let peak = days.map(\.count).max() ?? 0
        return VStack(alignment: .leading, spacing: 8) {
            Text("Last 14 Days").font(AtlasFont.label).accessibilityAddTraits(.isHeader)
            if peak == 0 {
                emptyText("No confirmed skill uses in the last 14 days.")
            } else {
                Chart(days) { day in
                    BarMark(x: .value("Day", day.date, unit: .day), y: .value("Confirmed uses", day.count))
                        .foregroundStyle(AtlasColor.ink)
                        .cornerRadius(4)
                }
                .chartXAxis {
                    AxisMarks(values: .stride(by: .day, count: 4)) {
                        AxisValueLabel(format: .dateTime.month(.abbreviated).day())
                            .font(AtlasFont.metadata)
                    }
                }
                .chartYAxis {
                    AxisMarks(position: .leading, values: peak > 1 ? [0, peak / 2, peak] : [0, peak]) {
                        AxisGridLine().foregroundStyle(AtlasColor.border)
                        AxisValueLabel().font(AtlasFont.metadata)
                    }
                }
                .frame(height: 140)
                .accessibilityLabel("Confirmed skill uses per day over the last 14 days")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// Confirmed uses per day, like the Activity screen's default chart.
    private func recentCalls(_ summary: ActivitySummary) -> [DailyCalls] {
        let totals = Dictionary(summary.daily().map { ($0.day, $0.counts.observed) }, uniquingKeysWith: +)
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: AtlasClock.now)
        return (-13...0).compactMap { offset in
            calendar.date(byAdding: .day, value: offset, to: today).map { DailyCalls(date: $0, count: totals[$0, default: 0]) }
        }
    }

    private func mostUsed(_ summary: ActivitySummary) -> some View {
        let ranked = summary.mostUsed(limit: 3).compactMap { usage -> SkillEntry? in
            guard let skill = skills.first(where: { $0.id == usage.id }), let lastUsed = usage.counts.lastUsed else { return nil }
            let count = usage.counts.observed
            return SkillEntry(skill: skill, date: lastUsed, detail: "\(count.formatted()) \(count == 1 ? "use" : "uses")")
        }
        return VStack(alignment: .leading, spacing: 8) {
            Text("Most Used").font(AtlasFont.label).accessibilityAddTraits(.isHeader)
            if ranked.isEmpty {
                emptyText("No confirmed uses of skills in your library.")
            } else {
                entryRows(ranked)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var recents: some View {
        let opened = skills.compactMap { skill in
            model.recentlyOpened[skill.id].map { SkillEntry(skill: skill, date: $0, detail: nil) }
        }
        let changed = skills.compactMap { skill -> SkillEntry? in
            let locations = skill.locations.filter { $0.scope != .cache }
            let installed = locations.compactMap(\.installedAt).max()
            let edited = locations.compactMap(\.modifiedAt).max()
            if let installed, installed >= (edited ?? .distantPast) {
                return SkillEntry(skill: skill, date: installed, detail: "Installed")
            }
            return edited.map { SkillEntry(skill: skill, date: $0, detail: "Instructions changed") }
        }
        let groups = [
            opened.isEmpty ? nil : recentGroup("Recently Opened", icon: "clock", entries: opened),
            changed.isEmpty ? nil : recentGroup("Recent Changes", icon: "clock.arrow.circlepath", entries: changed),
        ].compactMap { $0 }
        // Side by side when both fit at a readable width, stacked otherwise.
        return ViewThatFits(in: .horizontal) {
            HStack(alignment: .top, spacing: AtlasSpace.l) {
                ForEach(groups.indices, id: \.self) { groups[$0].frame(minWidth: 320, maxHeight: .infinity, alignment: .top) }
            }
            .fixedSize(horizontal: false, vertical: true)
            VStack(alignment: .leading, spacing: AtlasSpace.xl) {
                ForEach(groups.indices, id: \.self) { groups[$0] }
            }
        }
    }

    private func recentGroup(_ title: String, icon: String, entries: [SkillEntry]) -> AnyView {
        AnyView(DetailGroup(title: title, icon: icon) {
            entryRows(Array(entries.sorted(by: newestFirst).prefix(4)))
        })
    }

    private func newestFirst(_ lhs: SkillEntry, _ rhs: SkillEntry) -> Bool {
        lhs.date == rhs.date ? lhs.id < rhs.id : lhs.date > rhs.date
    }

    private func entryRows(_ entries: [SkillEntry]) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(entries) { entry in
                if entry.id != entries.first?.id { AtlasDivider().padding(.horizontal, AtlasSpace.s) }
                Button {
                    openSkill(entry.id)
                } label: {
                    HStack(spacing: 8) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(entry.skill.displayName).font(AtlasFont.rowTitle).lineLimit(1)
                            let detail = [entry.skill.author?.byline, entry.detail].compactMap { $0 }
                            if !detail.isEmpty {
                                Text(detail.joined(separator: " · "))
                                    .font(AtlasFont.caption)
                                    .foregroundStyle(AtlasColor.muted)
                                    .lineLimit(1)
                            }
                        }
                        Spacer(minLength: 2)
                        Text(AtlasClock.relative(entry.date))
                            .font(AtlasFont.caption)
                            .foregroundStyle(AtlasColor.muted)
                            .fixedSize()
                            .help(entry.date.formatted(date: .abbreviated, time: .shortened))
                        Image(systemName: "chevron.right")
                            .font(AtlasIcon.chevron)
                            .foregroundStyle(AtlasColor.muted)
                            .accessibilityHidden(true)
                    }
                    .padding(.vertical, AtlasSpace.s)
                    .contentShape(Rectangle())
                }
                .buttonStyle(AtlasRowButtonStyle())
                .help("Open \(entry.skill.displayName)")
            }
        }
    }

    private func emptyText(_ text: String) -> some View {
        Text(text)
            .foregroundStyle(AtlasColor.muted)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// The orb's pointer-driven state. An object rather than Home's own state, so a pointer move or a
/// scroll frame redraws only the orb, not the whole page.
@MainActor
@Observable
final class OrbState {
    var direction = OrbMotion.restDirection
    var glow: CGFloat = 0
    var lean: CGVector = .zero
    /// Where the orb's centre is in Home's coordinate space. Read only by the hover handler.
    @ObservationIgnored var centre: CGPoint?
}

private struct HomeOrb: View {
    let state: OrbState
    let space: String
    /// Points per bitmap pixel. 0.5 maps one pixel to one Retina pixel, so the small mark stays crisp.
    var scale: CGFloat = 1.5
    var body: some View {
        // The breath runs in Core Animation (see AtlasOrbLayer); Reduce Motion turns it off there.
        AtlasOrbLayer(direction: state.direction, glow: state.glow, lean: state.lean)
            .frame(width: CGFloat(AtlasOrb.grid) * scale, height: CGFloat(AtlasOrb.grid) * scale)
            .onGeometryChange(for: CGPoint.self) { proxy in
                let frame = proxy.frame(in: .named(space))
                return CGPoint(x: frame.midX, y: frame.midY)
            } action: { state.centre = $0 }
    }
}

/// One stat on Home: a caption with an icon, a large figure and a short line under it. The whole
/// tile is a button that opens the page behind the number.
private struct DashboardTile: View {
    struct Model: Identifiable {
        let id: String
        let title: String
        let icon: String
        let value: String
        let detail: String
        /// Marks the figure as needing attention: warning colour on the figure and the line under it.
        var attention = false
        /// Draws the figure muted, for a zero that shouldn't weigh as much as a real count.
        var quiet = false
        let help: String
        let action: () -> Void
    }

    let tile: Model

    var body: some View {
        Button(action: tile.action) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Image(systemName: tile.icon).accessibilityHidden(true)
                    Text(tile.title).lineLimit(1)
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right")
                        .font(AtlasIcon.chevron)
                        .accessibilityHidden(true)
                }
                .font(AtlasFont.caption)
                .foregroundStyle(AtlasColor.muted)
                Text(tile.value)
                    .font(AtlasFont.stat)
                    .tracking(-0.6)
                    .monospacedDigit()
                    .contentTransition(.numericText())
                    .foregroundStyle(tile.attention ? AtlasColor.warning : tile.quiet ? AtlasColor.muted : AtlasColor.ink)
                Text(tile.detail)
                    .font(AtlasFont.caption)
                    .foregroundStyle(tile.attention ? AtlasColor.warning : AtlasColor.muted)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, AtlasSpace.l)
            .padding(.vertical, AtlasSpace.l - 2)
        }
        .buttonStyle(TileButtonStyle())
        .help(tile.help)
        .accessibilityLabel("\(tile.title): \(tile.value), \(tile.detail)")
    }

    private struct TileButtonStyle: ButtonStyle {
        func makeBody(configuration: Configuration) -> some View {
            Tile(label: configuration.label, pressed: configuration.isPressed)
        }

        private struct Tile: View {
            @Environment(\.atlasReduceMotion) private var reduceMotion
            @State private var hovered = false
            let label: ButtonStyle.Configuration.Label
            let pressed: Bool

            var body: some View {
                let shape = RoundedRectangle(cornerRadius: AtlasRadius.tile, style: .continuous)
                label
                    .background(hovered ? AtlasColor.fill : AtlasColor.inset, in: shape)
                    .overlay(shape.strokeBorder(hovered ? AtlasColor.border : .clear).allowsHitTesting(false))
                    .contentShape(shape)
                    .atlasPressScale(pressed && !reduceMotion, to: 0.98)
                    .animation(AtlasMotion.hover(hovered), value: hovered)
                    .onHover { hovered = $0 }
            }
        }
    }
}

/// Something another part of the app asks Home to do as it shows.
enum HomeRequest: Equatable {
    /// Install → Find on Skills.sh: search Skills.sh, with the field focused.
    case searchSkillsSh
    /// A Skills.sh skill opened from the inspector: scroll to it.
    case showResults
    /// Install → From a Link or ZIP: scroll to Install From a Source.
    case showSources
    /// Scroll to Featured Collections.
    case showFeatured
}

/// Where Home's search looks: Skills.sh, or the skills already on this Mac.
enum HomeSearchScope: String, CaseIterable {
    case directory, library

    var title: String {
        switch self {
        case .directory: "Skills.sh"
        case .library: "My Library"
        }
    }

    var icon: String {
        switch self {
        case .directory: "globe"
        case .library: "square.grid.2x2"
        }
    }
}

/// Home's search: a tall rounded field with a scope menu on the left and a send-style button,
/// in the manner of a chat composer. Return or the arrow searches.
private struct HomeSearchField: View {
    static let height: CGFloat = 52
    @Binding var scope: HomeSearchScope
    let libraryCount: Int
    @Binding var text: String
    let canSubmit: Bool
    let focusTrigger: Int
    let submit: () -> Void
    @FocusState private var focused: Bool

    private var prompt: String {
        switch scope {
        case .directory: "Search Skills.sh, or paste a link or npx skills add command"
        case .library: "Search \(libraryCount.formatted()) skills on this Mac"
        }
    }

    var body: some View {
        let shape = Capsule()
        HStack(spacing: AtlasSpace.s) {
            scopeMenu
            TextField(prompt, text: $text)
                .textFieldStyle(.plain)
                .font(AtlasFont.detail)
                .focused($focused)
                .onSubmit { if canSubmit { submit() } }
                .onExitCommand { text = "" }
                .accessibilityLabel(scope == .directory ? "Search Skills.sh" : "Search Library")
            Button(action: submit) {
                Image(systemName: "arrow.up")
                    .font(AtlasFont.system(.body, weight: .semibold))
                    .foregroundStyle(AtlasColor.canvas)
                    .frame(width: 34, height: 34)
                    .background(AtlasColor.ink, in: Circle())
                    .contentShape(Circle())
            }
            .buttonStyle(SendButtonStyle())
            .disabled(!canSubmit)
            .opacity(canSubmit ? 1 : 0.25)
            .animation(AtlasMotion.press, value: canSubmit)
            .help(scope == .directory ? "Search Skills.sh" : "Search the library")
            .accessibilityLabel("Search")
        }
        .padding(.leading, 8)
        .padding(.trailing, 9)
        .frame(height: Self.height)
        .background(AtlasColor.canvas, in: shape)
        .overlay(shape.strokeBorder(focused ? AtlasColor.focus.opacity(0.6) : AtlasColor.border).allowsHitTesting(false))
        // One soft, low shadow lifts the field off the page the way a composer sits above a chat.
        .shadow(color: .black.opacity(focused ? 0.09 : 0.05), radius: focused ? 16 : 10, y: 4)
        .animation(AtlasMotion.press, value: focused)
        .contentShape(shape)
        .onTapGesture { focused = true }
        // Initial too: a request can arrive while the library is loading, before the field exists.
        .onChange(of: focusTrigger, initial: true) { if focusTrigger > 0 { focused = true } }
    }

    /// A pill naming the scope; choosing the other one keeps the field focused.
    private var scopeMenu: some View {
        Menu {
            Picker("Search In", selection: $scope) {
                ForEach(HomeSearchScope.allCases, id: \.self) { scope in
                    Label(scope.title, systemImage: scope.icon).tag(scope)
                }
            }
            .pickerStyle(.inline)
        } label: {
            HStack(spacing: 5) {
                Image(systemName: scope.icon)
                Text(scope.title)
                Image(systemName: "chevron.down").font(AtlasIcon.disclosure)
            }
            .font(AtlasFont.label)
            .foregroundStyle(AtlasColor.ink)
            .padding(.horizontal, 12)
            .frame(height: 36)
            .background(AtlasColor.fill, in: Capsule())
            .contentShape(Capsule())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Choose where to search")
        .accessibilityLabel("Search In")
        .accessibilityValue(scope.title)
        .onChange(of: scope) { focused = true }
    }

    private struct SendButtonStyle: ButtonStyle {
        func makeBody(configuration: Configuration) -> some View {
            configuration.label.atlasPressScale(configuration.isPressed, to: 0.95)
        }
    }
}

private extension View {
    /// One entrance step: fades in and rises into place. The space is held, so nothing below moves.
    func entrance(_ shown: Bool, rise: CGFloat) -> some View {
        opacity(shown ? 1 : 0)
            .offset(y: shown ? 0 : rise)
    }
}
