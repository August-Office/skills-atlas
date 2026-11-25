import AtlasCore
import Charts
import SwiftUI

struct HomeDashboard: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage("showHomeActivity") private var showActivity = false
    let model: LibraryModel
    let browseLibrary: () -> Void
    let discover: () -> Void
    let openSkill: (String) -> Void
    var openICloud: () -> Void = {}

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

    private var skills: [Skill] { model.skills.filter { !$0.isCacheOnly } }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: AtlasSpace.xl) {
                Text("Your Skill Library")
                    .atlasTitle()
                    .accessibilityAddTraits(.isHeader)

                if !model.hasLoaded {
                    ProgressView("Looking for skills on this Mac…")
                        .controlSize(.small)
                } else if skills.isEmpty {
                    ContentUnavailableView {
                        Label("Find Your First Skill", systemImage: "square.grid.2x2")
                    } description: {
                        Text("Skills give your coding agents instructions for specific tasks. Browse the directory or install a skill you already have.")
                    } actions: {
                        Button("Discover Skills", action: discover)
                            .buttonStyle(AtlasButtonStyle(prominent: true))
                        Button("Install from Folder…", action: model.chooseImport)
                            .buttonStyle(AtlasButtonStyle())
                    }
                    .frame(maxWidth: .infinity, minHeight: 260)
                } else {
                    librarySummary
                    recents
                    DisclosureGroup("Skill Activity", isExpanded: $showActivity) {
                        usage.padding(.top, AtlasSpace.m)
                    }
                    .font(AtlasFont.label)
                }
                if model.iCloudEnabled {
                    Button(action: openICloud) {
                        Label(iCloudStatus, systemImage: "icloud")
                    }
                    .buttonStyle(AtlasButtonStyle())
                }
            }
            .frame(maxWidth: 1050, alignment: .leading)
            .padding(AtlasSpace.page)
            .frame(maxWidth: .infinity)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.22), value: model.activitySummary == nil)
        }
        .background(AtlasColor.canvas)
    }

    private var librarySummary: some View {
        AtlasCard(fill: AtlasColor.inset) {
            // Heading and sentence read as one unit; the actions sit apart from them.
            VStack(alignment: .leading, spacing: AtlasSpace.l + AtlasSpace.xs) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("\(skills.count.formatted()) \(skills.count == 1 ? "skill" : "skills") on this Mac")
                        .atlasHeading()
                        .contentTransition(.numericText())
                        .accessibilityAddTraits(.isHeader)
                    Text("Open a skill to read its instructions and see which agents can use it.")
                        .foregroundStyle(AtlasColor.muted)
                }
                HStack(spacing: AtlasSpace.s) {
                    Button("Browse Library", action: browseLibrary)
                        .buttonStyle(AtlasButtonStyle(prominent: true))
                    Button("Discover Skills", action: discover)
                        .buttonStyle(AtlasButtonStyle())
                }
            }
            .padding(AtlasSpace.xl)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var iCloudStatus: String {
        if model.iCloudError != nil || model.iCloudReport?.issues.isEmpty == false { return "Review iCloud Sync" }
        guard let report = model.iCloudReport else { return "Checking iCloud Drive…" }
        return "\(report.count) \(report.count == 1 ? "copy" : "copies") shared in iCloud"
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
        let today = calendar.startOfDay(for: .now)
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
        return VStack(alignment: .leading, spacing: AtlasSpace.xl) {
            if !opened.isEmpty {
                recentGroup("Recently Opened", icon: "clock", entries: opened)
            }
            if !changed.isEmpty {
                recentGroup("Recent Changes", icon: "clock.arrow.circlepath", entries: changed)
            }
        }
    }

    private func recentGroup(_ title: String, icon: String, entries: [SkillEntry]) -> some View {
        DetailGroup(title: title, icon: icon) {
            entryRows(Array(entries.sorted(by: newestFirst).prefix(4)))
        }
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
                        Text(entry.date, format: .relative(presentation: .named))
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
