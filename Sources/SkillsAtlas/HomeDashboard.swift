import AtlasCore
import SwiftUI

/* ─────────────────────────────────────────────────────────
 * HOME ENTRANCE STORYBOARD   (first visit after launch only)
 *
 *  A library with skills
 *    0ms   title and summary fade in, rise 8 pt
 *   80ms   the three readings fade in, rise 8 pt
 *  160ms   Recent and Discover fade in, rise 8 pt
 *
 *  An empty library (the welcome)
 *    0ms   orb fades in, rises 10 pt
 *   80ms   title and introduction fade in, rise 8 pt
 *  160ms   search and topics fade in, rise 8 pt
 *
 * Later visits show everything at once: Home is opened often, and
 * replaying the sequence every time would only slow people down.
 * Reduce Motion skips straight to the end.
 * ───────────────────────────────────────────────────────── */
private enum Entrance {
    /// Delay of each stage from the start, in milliseconds.
    static let timing = [0, 80, 160]
    static let first = 1, second = 2, third = 3
    static let done = 3
    static let rise: CGFloat = 8
    static let artRise: CGFloat = 10
    static let spring = Animation.spring(duration: 0.55, bounce: 0)
}

/// Home answers two questions, in this order:
///   1. Is my library all right?  The three readings that can need you: Health, Updates and Uses.
///      Each opens the page that explains it.
///   2. Where was I?              One list of the skills you last opened, installed or changed.
/// Then, as its own section, Discover: search Skills.sh, collections and other places to install from.
///
/// Searching your own library is the toolbar's universal search (⌥⌘K), and the skill count, the
/// agents, iCloud and folder installs live in the sidebar and toolbar, so Home doesn't repeat them.
struct HomeDashboard: View {
    @Environment(\.atlasReduceMotion) private var reduceMotion
    let model: LibraryModel
    /// Skills.sh search, shared with the inspector's "find on Skills.sh" links.
    @Bindable var search: DirectorySearch
    /// A one-shot request from elsewhere in the app, such as the Install menu. Cleared when handled.
    @Binding var request: HomeRequest?
    let openSkill: (String) -> Void
    /// Opens a Library Tools page, such as Health or Updates, from a reading.
    var openTool: (LibraryFilter) -> Void = { _ in }

    @MainActor private static var entrancePlayed = false
    @State private var stage = HomeDashboard.entrancePlayed ? Entrance.done : 0
    @State private var focusField = 0
    @State private var searchSubmissions = 0
    /// Bumped when a pasted Skills CLI command goes to Install From a Source.
    @State private var sourcesScrolls = 0
    @State private var orb = OrbState()

    private struct DailyCalls: Identifiable {
        let date: Date
        let count: Int
        var id: Date { date }
    }

    private struct SkillEntry: Identifiable {
        let skill: Skill
        let date: Date
        /// What happened: opened, installed or changed.
        let detail: String
        var id: String { skill.id }
    }

    /// How many recent skills Home lists. The full history is one click away in History.
    private static let recentLimit = 5

    @State private var cache = SkillListCache()

    /// Read several times per render, so it's filtered once per catalog, not once per read.
    private var skills: [Skill] { cache.libraryOnly(model: model) }

    var body: some View {
        ScrollViewReader { proxy in
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                if isEmptyLibrary {
                    welcome
                    discover
                        .padding(.top, AtlasSpace.l)
                        .entrance(stage >= Entrance.third, rise: Entrance.rise)
                } else {
                    header
                        .entrance(stage >= Entrance.first, rise: Entrance.rise)
                    if model.hasLoaded {
                        readings
                            .padding(.top, AtlasSpace.xl)
                            .entrance(stage >= Entrance.second, rise: Entrance.rise)
                    }
                    VStack(alignment: .leading, spacing: AtlasSpace.l) {
                        if model.hasLoaded { recent }
                        discover.padding(.top, AtlasSpace.s)
                    }
                    .padding(.top, AtlasSpace.l)
                    .entrance(stage >= Entrance.third, rise: Entrance.rise)
                }
            }
            // The same width and outer margin as every other page.
            .frame(maxWidth: AtlasSpace.pageWidth)
            .padding(AtlasSpace.page)
            .frame(maxWidth: .infinity)
            .atlasPageEnd()
        }
        .background(AtlasColor.canvas)
        // Keep the query in view after an explicit search, including when the network answers later.
        .onChange(of: searchSubmissions) { scroll(proxy, to: .search) }
        .onChange(of: sourcesScrolls) { scroll(proxy, to: .sources) }
        // Initial too: the request often creates Home, so it's already set when Home first appears.
        .onChange(of: request, initial: true) { _, request in
            guard let request else { return }
            self.request = nil
            switch request {
            case .searchSkillsSh:
                focusField += 1
                scrollSoon(proxy, to: .search)
            case .showResults:
                scrollSoon(proxy, to: .search)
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
    }

    /// A first run, or a library with nothing in it: Home stays a welcome, not a dashboard of zeros.
    private var isEmptyLibrary: Bool { model.hasLoaded && skills.isEmpty }

    private nonisolated static let space = "home"

    private enum Section: Hashable { case search, featured, sources }

    /// For requests that arrive with Home: waits a moment so the page has laid out before scrolling.
    private func scrollSoon(_ proxy: ScrollViewProxy, to section: Section) {
        Task {
            try? await Task.sleep(for: .milliseconds(150))
            scroll(proxy, to: section)
        }
    }

    private func scroll(_ proxy: ScrollViewProxy, to section: Section) {
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) {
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

    /// The orb beside the page's title and one line about the library. No card and no buttons:
    /// the sidebar and toolbar already hold the ways in.
    private var header: some View {
        HStack(alignment: .center, spacing: AtlasSpace.xl) {
            // One bitmap pixel to one point, so the dither stays crisp. The aura's empty margin is
            // pulled in, so the orb sits close to the title.
            HomeOrb(state: orb, space: Self.space, scale: 1)
                .padding(-Self.orbBleed)
            VStack(alignment: .leading, spacing: AtlasSpace.xs) {
                Text("Your Skill Library")
                    .atlasTitle()
                    .accessibilityAddTraits(.isHeader)
                if model.hasLoaded {
                    Text(librarySummary)
                        .font(AtlasFont.body)
                        .foregroundStyle(AtlasColor.muted)
                        .contentTransition(.numericText())
                        .lineLimit(1)
                } else {
                    AtlasProgress("Looking for skills on this Mac")
                }
            }
            Spacer(minLength: 0)
        }
    }

    /// The aura's empty margin round the orb's bitmap, in points at scale 1.
    private static let orbBleed: CGFloat = 20

    /// "8 skills · 3 agents · 1 project", leaving out what's zero.
    private var librarySummary: String {
        func count(_ value: Int, _ noun: String) -> String? {
            value == 0 ? nil : "\(value.formatted()) \(noun)\(value == 1 ? "" : "s")"
        }
        return [count(skills.count, "skill"), count(model.relevantAgents.count, "agent"), count(model.projects.count, "project")]
            .compactMap { $0 }.joined(separator: " · ")
    }

    // MARK: Readings

    /// The three numbers that can need you. Each opens the page behind it. One row; the tiles share
    /// the tallest one's height, since Uses grows a sparkline.
    private var readings: some View {
        let tiles = [healthTile, updatesTile, usesTile]
        return HStack(alignment: .top, spacing: AtlasSpace.s) {
            ForEach(tiles) { DashboardTile(tile: $0).frame(maxWidth: .infinity, maxHeight: .infinity) }
        }
        .fixedSize(horizontal: false, vertical: true)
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
        let tone: DashboardTile.Tone = model.healthReport == nil ? .quiet : count > 0 ? .attention : .normal
        return .init(id: "health", title: "Health", icon: "stethoscope",
                     value: model.healthReport == nil ? "–" : count.formatted(), detail: detail,
                     tone: tone, help: "Open Health") { openTool(.health) }
    }

    private var updatesTile: DashboardTile.Model {
        let count = model.outdatedSkillIDs.count
        let store = UpdatesStore.shared
        let currentLibrary = store.matchesLibrary(model)
        let detail: String
        var value = "–"
        if store.checking {
            detail = "Checking…"
        } else if !currentLibrary {
            detail = "Check for updates"
        } else if count > 0 {
            value = count.formatted()
            detail = "Ready to review"
        } else if store.candidates.isEmpty {
            detail = "No eligible skills"
        } else if store.checkedAt == nil {
            detail = "Check for updates"
        } else if store.candidates.allSatisfy({ candidate in
            // A pinned copy has nothing to update.
            switch store.status(for: candidate)?.state {
            case .upToDate?, .pinned?: true
            default: store.wasUpdated(candidate)
            }
        }) {
            value = "0"
            detail = "Up to date"
        } else {
            detail = "Check incomplete"
        }
        return .init(id: "updates", title: "Updates", icon: "arrow.down.circle",
                     value: value, detail: detail, tone: currentLibrary && count > 0 ? .normal : .quiet,
                     help: "Open Updates") { openTool(.updates) }
    }

    private var usesTile: DashboardTile.Model {
        guard let summary = model.activitySummary else {
            return .init(id: "uses", title: "Uses · 14 Days", icon: "chart.bar", value: "–",
                         detail: "Scan agent history", tone: .quiet, help: "Open Activity") { openTool(.activity) }
        }
        let days = recentCalls(summary)
        let total = days.reduce(0) { $0 + $1.count }
        return .init(id: "uses", title: "Uses · 14 Days", icon: "chart.bar", value: total.formatted(),
                     detail: total == 0 ? "No confirmed uses" : "Confirmed in agent history",
                     tone: total == 0 ? .quiet : .normal,
                     trend: total == 0 ? nil : days.map { Double($0.count) },
                     help: "Open Activity") { openTool(.activity) }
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

    // MARK: Recent

    /// One list of where you were: each skill once, at its latest event (opened, installed or
    /// changed), newest first. Hidden when there's nothing yet.
    @ViewBuilder
    private var recent: some View {
        let entries = recentEntries
        if !entries.isEmpty {
            DetailGroup(title: "Recent", icon: "clock") {
                entryRows(entries)
            }
        }
    }

    private var recentEntries: [SkillEntry] {
        var latest: [String: SkillEntry] = [:]
        func keep(_ entry: SkillEntry) {
            if let current = latest[entry.id], current.date >= entry.date { return }
            latest[entry.id] = entry
        }
        for skill in skills {
            if let opened = model.recentlyOpened[skill.id] {
                keep(SkillEntry(skill: skill, date: opened, detail: "Opened"))
            }
            let locations = skill.locations.filter { $0.scope != .cache }
            if let installed = locations.compactMap(\.installedAt).max() {
                keep(SkillEntry(skill: skill, date: installed, detail: "Installed"))
            }
            if let edited = locations.compactMap(\.modifiedAt).max() {
                keep(SkillEntry(skill: skill, date: edited, detail: "Instructions changed"))
            }
        }
        return Array(latest.values.sorted(by: newestFirst).prefix(Self.recentLimit))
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
                    HStack(spacing: AtlasSpace.m) {
                        ViewThatFits(in: .horizontal) {
                            HStack(spacing: AtlasSpace.m) {
                                Text(entry.skill.displayName).font(AtlasFont.rowTitle).fixedSize()
                                Spacer(minLength: AtlasSpace.s)
                                Text(entry.detail).font(AtlasFont.caption).foregroundStyle(AtlasColor.muted)
                                    .fixedSize()
                            }
                            VStack(alignment: .leading, spacing: 2) {
                                Text(entry.skill.displayName).font(AtlasFont.rowTitle).lineLimit(1)
                                Text(entry.detail).font(AtlasFont.caption).foregroundStyle(AtlasColor.muted)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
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
                    .frame(minHeight: 36)
                    .contentShape(Rectangle())
                }
                .buttonStyle(AtlasRowButtonStyle())
                .help("Open \(entry.skill.displayName)")
            }
        }
        // The row style insets its label by 8 pt for the hover highlight. Pull the rows out by the
        // same amount, so their text lines up with the card's label and the highlight uses the padding.
        .padding(.horizontal, -AtlasSpace.s)
    }

    // MARK: Discover

    /// The second job, as its own section: find something new. Search Skills.sh first, then the
    /// results, the curated collections and the other places to install from.
    private var discover: some View {
        VStack(alignment: .leading, spacing: AtlasSpace.l) {
            if !isEmptyLibrary {
                VStack(alignment: .leading, spacing: AtlasSpace.m) {
                    Text("Discover")
                        .atlasHeading()
                        .accessibilityAddTraits(.isHeader)
                    searchField
                    topics
                }
                .padding(.top, AtlasSpace.s)
                .id(Section.search)
            }
            DirectoryView(search: search, model: model, openLibrarySkill: openSkill)
            FeaturedCollectionsSection(model: model) { sourcesScrolls += 1 }
                .id(Section.featured)
            DiscoverSourcesSection(model: model, openLibrarySkill: openSkill)
                .id(Section.sources)
        }
    }

    private var searchField: some View {
        HomeSearchField(text: $search.query, canSubmit: search.canSubmit, focusTrigger: focusField) {
            if search.submitFromField() { sourcesScrolls += 1 } else { searchSubmissions += 1 }
        }
    }

    /// Skills.sh topics to start from: one row when it fits, otherwise two rows of three.
    private var topics: some View {
        let topics = DirectorySearch.topics
        return ViewThatFits(in: .horizontal) {
            topicRow(topics)
            VStack(alignment: .leading, spacing: AtlasSpace.s) {
                topicRow(Array(topics.prefix(3)))
                topicRow(Array(topics.dropFirst(3)))
            }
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
                    searchSubmissions += 1
                }
                .help("Search Skills.sh for \(topic.lowercased()) skills")
            }
        }
    }

    // MARK: Welcome

    /// The welcome for an empty library: the orb at full size, centred, with search below.
    private var welcome: some View {
        VStack(spacing: 0) {
            HomeOrb(state: orb, space: Self.space)
                .entrance(stage >= Entrance.first, rise: Entrance.artRise)
                .padding(.bottom, AtlasSpace.xl)

            VStack(spacing: AtlasSpace.xs) {
                Text("Find Your First Skill")
                    .atlasTitle()
                    .multilineTextAlignment(.center)
                    .accessibilityAddTraits(.isHeader)
                Text("Skills teach your agents how to do a job well. Search for one to start.")
                    .font(AtlasFont.body)
                    .foregroundStyle(AtlasColor.muted)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .entrance(stage >= Entrance.second, rise: Entrance.rise)

            VStack(spacing: AtlasSpace.m) {
                searchField
                topics
            }
            .padding(.top, AtlasSpace.xl)
            .id(Section.search)
            .entrance(stage >= Entrance.third, rise: Entrance.rise)
        }
        .frame(maxWidth: .infinity)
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

/// One reading on Home: a mono label with an icon, a large figure, a line of detail and, for some,
/// a sparkline. The whole tile is a button that opens the page behind the number.
private struct DashboardTile: View {
    /// How the figure and its status are drawn.
    enum Tone: Equatable {
        /// Ordinary reading in ink.
        case normal
        /// A zero that shouldn't weigh as much as a real count: muted.
        case quiet
        /// Needs a look: warning colour on the figure and its detail.
        case attention
    }

    struct Model: Identifiable {
        let id: String
        let title: String
        let icon: String
        let value: String
        let detail: String
        var tone: Tone = .normal
        /// Daily values for a sparkline under the figure. Nil draws none.
        var trend: [Double]? = nil
        let help: String
        let action: () -> Void
    }

    let tile: Model

    var body: some View {
        Button(action: tile.action) {
            VStack(alignment: .leading, spacing: 0) {
                // The same caption-over-figure header as the app's other stat tiles, with the
                // row chevron every navigable item uses.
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

                Spacer(minLength: AtlasSpace.m)

                Text(tile.value)
                    .atlasStatFigure()
                    .foregroundStyle(figureColor)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                Text(tile.detail)
                    .font(AtlasFont.caption)
                    .foregroundStyle(detailColor)
                    .fixedSize(horizontal: false, vertical: true)

                if let trend = tile.trend {
                    Sparkline(values: trend)
                        .frame(height: 34)
                        .padding(.top, AtlasSpace.s)
                }
            }
            .padding(AtlasSpace.l)
            .frame(maxWidth: .infinity, minHeight: 112, maxHeight: .infinity, alignment: .topLeading)
            .contentShape(Rectangle())
        }
        .buttonStyle(TileButtonStyle())
        .help(tile.help)
        .accessibilityLabel(tile.value == "–" ? "\(tile.title), \(tile.detail)" : "\(tile.title): \(tile.value), \(tile.detail)")
    }

    private var figureColor: Color {
        switch tile.tone {
        case .attention: AtlasColor.warning
        case .quiet: AtlasColor.muted
        case .normal: AtlasColor.ink
        }
    }

    private var detailColor: Color {
        tile.tone == .attention ? AtlasColor.warning : AtlasColor.muted
    }

    /// The tile surface; hover brightens the fill and press shrinks it a touch, like every Atlas
    /// button. No lift on hover: the hover area would move with the tile, so a pointer resting on
    /// the bottom edge would make it bob up and down.
    private struct TileButtonStyle: ButtonStyle {
        func makeBody(configuration: Configuration) -> some View {
            Tile(label: configuration.label, pressed: configuration.isPressed)
        }

        private struct Tile: View {
            @Environment(\.atlasReduceMotion) private var reduceMotion
            @Environment(\.isFocused) private var focused
            @State private var hovered = false
            let label: ButtonStyle.Configuration.Label
            let pressed: Bool

            var body: some View {
                let shape = RoundedRectangle(cornerRadius: AtlasRadius.tile, style: .continuous)
                label
                    .background {
                        shape.fill(hovered ? AtlasColor.fill : Deck.surface).animation(AtlasMotion.hover(hovered), value: hovered)
                    }
                    .overlay(shape.strokeBorder(focused ? AtlasColor.focus : AtlasColor.border).allowsHitTesting(false))
                    .atlasPressScale(pressed && !reduceMotion, to: 0.98)
                    .contentShape(shape)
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

/// Home's Skills.sh search. Return searches; Escape clears. A link or `npx skills add` command
/// pasted here goes to Install From a Source.
private struct HomeSearchField: View {
    @Binding var text: String
    let canSubmit: Bool
    let focusTrigger: Int
    let submit: () -> Void
    @FocusState private var focused: Bool

    var body: some View {
        let shape = Capsule()
        HStack(spacing: AtlasSpace.s) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(AtlasColor.muted)
                .accessibilityHidden(true)
            TextField("Search Skills.sh", text: $text)
                .textFieldStyle(.plain)
                .font(AtlasFont.body)
                .focused($focused)
                .onSubmit { if canSubmit { submit() } }
                .onExitCommand { text = "" }
                .accessibilityLabel("Search Skills.sh")
                .help("Search by name or topic, or paste a Skills.sh link or skills add command.")
            if !text.isEmpty {
                Button {
                    text = ""
                    focused = true
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(AtlasColor.muted)
                .accessibilityLabel("Clear search")
                .help("Clear search (Esc)")
            }
            Button("Search", action: submit)
                .buttonStyle(AtlasButtonStyle(prominent: canSubmit))
                .disabled(!canSubmit)
                .accessibilityLabel("Submit Skills.sh search")
        }
        .padding(.leading, AtlasSpace.l)
        .padding(.trailing, AtlasSpace.xs)
        .frame(height: 40)
        .background(AtlasColor.canvas, in: shape)
        .overlay(shape.strokeBorder(focused ? AtlasColor.focus : AtlasColor.border).allowsHitTesting(false))
        .animation(AtlasMotion.press, value: focused)
        .contentShape(shape)
        // Initial too: a request can arrive while the library is loading, before the field exists.
        .onChange(of: focusTrigger, initial: true) { if focusTrigger > 0 { focused = true } }
    }
}

private extension View {
    /// One entrance step: fades in and rises into place. The space is held, so nothing below moves.
    func entrance(_ shown: Bool, rise: CGFloat) -> some View {
        opacity(shown ? 1 : 0)
            .offset(y: shown ? 0 : rise)
    }
}
