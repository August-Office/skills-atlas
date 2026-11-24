import AtlasCore
import Charts
import SwiftUI

struct HomeDashboard: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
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
        let detail: String
        var id: String { skill.id }
    }

    private var skills: [Skill] { model.skills.filter { !$0.isCacheOnly } }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                HStack(alignment: .firstTextBaseline) {
                    Text("Home")
                        .font(AtlasFont.title)
                        .tracking(-0.7)
                        .accessibilityAddTraits(.isHeader)
                    Spacer()
                    Button(action: browseLibrary) {
                        HStack(spacing: 6) {
                            Text("Browse Library")
                            Image(systemName: "arrow.right").accessibilityHidden(true)
                        }
                    }
                    .buttonStyle(AtlasButtonStyle())
                    Button(action: discover) {
                        Label("Discover Skills", systemImage: "globe")
                    }
                    .buttonStyle(AtlasButtonStyle())
                }
                metrics
                usage
                recents
            }
            .frame(maxWidth: 1050)
            .padding(28)
            .frame(maxWidth: .infinity)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.22), value: model.reports.isEmpty)
        }
        .background(AtlasColor.canvas)
    }

    private var metrics: some View {
        let callCount = model.reports.values.reduce(0) { $0 + $1.totalCalls }
        return AtlasCard(fill: AtlasColor.inset) {
            HStack(spacing: 0) {
                metric("Skills on This Mac", icon: "square.grid.2x2", count: model.hasLoaded ? skills.count : nil,
                       detail: model.hasLoaded ? "In your library" : "Scanning library…", action: browseLibrary)
                metricDivider
                metric("Skill Calls", icon: "chart.bar", count: model.reports.isEmpty ? nil : callCount,
                       detail: model.reports.isEmpty ? "Awaiting scan" : "In scanned history")
                metricDivider
                metric("Shared in iCloud", icon: "icloud", count: model.iCloudError == nil ? model.iCloudReport?.count : nil,
                       detail: iCloudStatus, action: openICloud)
            }
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityElement(children: .contain)
        }
    }

    private var metricDivider: some View {
        Rectangle().fill(AtlasColor.border).frame(width: 1).accessibilityHidden(true)
    }

    private var iCloudStatus: String {
        if !model.iCloudEnabled { return "Sync is off" }
        if model.iCloudError != nil || model.iCloudReport?.issues.isEmpty == false { return "Check iCloud Sync" }
        if model.iCloudReport == nil { return "Checking iCloud Drive…" }
        return "Across your Macs"
    }

    @ViewBuilder
    private func metric(_ title: String, icon: String, count: Int?, detail: String, action: (() -> Void)? = nil) -> some View {
        let content = metricContent(title, icon: icon, count: count, detail: detail, showsChevron: action != nil)
        if let action {
            Button(action: action) { content }
                .buttonStyle(MetricButtonStyle())
        } else {
            content
        }
    }

    private func metricContent(_ title: String, icon: String, count: Int?, detail: String, showsChevron: Bool) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Label {
                Text(title)
            } icon: {
                Image(systemName: icon)
                    .frame(width: 16)
                    .foregroundStyle(AtlasColor.muted)
                    .accessibilityHidden(true)
            }
            .font(AtlasFont.label)
            .frame(maxWidth: .infinity, alignment: .leading)
            .overlay(alignment: .trailing) {
                if showsChevron {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(AtlasColor.muted)
                        .accessibilityHidden(true)
                }
            }
            Text(count.map { $0.formatted() } ?? "—")
                .font(AtlasFont.title)
                .monospacedDigit()
                .contentTransition(reduceMotion ? .opacity : .numericText())
                .animation(.easeOut(duration: 0.15), value: count)
                .accessibilityHidden(count == nil)
            Text(detail)
                .font(AtlasFont.caption)
                .foregroundStyle(AtlasColor.muted)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding(16)
        .accessibilityElement(children: .combine)
    }

    private var usage: some View {
        DetailGroup(title: "Skill Usage", icon: "chart.bar.xaxis") {
            if model.reports.isEmpty {
                VStack(alignment: .leading, spacing: 5) {
                    Text("Last 14 Days").font(AtlasFont.label).accessibilityAddTraits(.isHeader)
                    emptyText("Scan Claude Code or Gemini CLI history to see daily skill calls and your most-used skills.")
                }
                .transition(.opacity)
            } else {
                HStack(spacing: 12) {
                    ForEach(ActivityScanControls.sources.filter { model.reports[$0] != nil }) { agent in
                        AgentLabel(agent: agent, logoSize: 12)
                    }
                }
                .font(AtlasFont.caption)
                .foregroundStyle(AtlasColor.muted)
                .transition(.opacity)
                usageBreakdown
                    .transition(.opacity)
                AtlasDivider()
            }
            ActivityScanControls(model: model)
        }
    }

    private var usageBreakdown: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .top, spacing: 24) {
                usageChart.frame(minWidth: 310)
                mostUsed.frame(minWidth: 220, idealWidth: 250, maxWidth: 270)
            }
            VStack(alignment: .leading, spacing: 14) {
                usageChart
                AtlasDivider()
                mostUsed
            }
        }
    }

    private var usageChart: some View {
        let days = recentCalls()
        let peak = days.map(\.count).max() ?? 0
        return VStack(alignment: .leading, spacing: 8) {
            Text("Last 14 Days").font(AtlasFont.label).accessibilityAddTraits(.isHeader)
            if peak == 0 {
                emptyText("No skill calls in the last 14 days.")
            } else {
                Chart(days) { day in
                    BarMark(x: .value("Day", day.date, unit: .day), y: .value("Skill calls", day.count))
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
                .accessibilityLabel("Daily skill calls over the last 14 days")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func recentCalls() -> [DailyCalls] {
        let totals = model.reports.values.reduce(into: [Date: Int]()) { counts, report in
            counts.merge(report.callsByDay, uniquingKeysWith: +)
        }
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: .now)
        return (-13...0).compactMap { offset in
            calendar.date(byAdding: .day, value: offset, to: today).map { DailyCalls(date: $0, count: totals[$0, default: 0]) }
        }
    }

    private var mostUsed: some View {
        let ranked = skills.compactMap { skill -> (entry: SkillEntry, count: Int)? in
            let matches = model.reports.values.flatMap { $0.activity(for: skill) }
            guard let lastUsed = matches.map(\.lastUsed).max() else { return nil }
            let count = matches.reduce(0) { $0 + $1.count }
            return (SkillEntry(skill: skill, date: lastUsed,
                               detail: "\(count.formatted()) \(count == 1 ? "call" : "calls")"), count)
        }.sorted { lhs, rhs in
            lhs.count == rhs.count ? newestFirst(lhs.entry, rhs.entry) : lhs.count > rhs.count
        }
        return VStack(alignment: .leading, spacing: 8) {
            Text("Most Used").font(AtlasFont.label).accessibilityAddTraits(.isHeader)
            if ranked.isEmpty {
                emptyText("No calls matched skills in your library.")
            } else {
                entryRows(ranked.prefix(3).map(\.entry))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var recents: some View {
        let opened = skills.compactMap { skill in
            model.recentlyOpened[skill.id].map { SkillEntry(skill: skill, date: $0, detail: "Opened") }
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
        let openedGroup = recentGroup("Recently Opened", icon: "clock", entries: opened, empty: "Skills you open will appear here.")
        let changedGroup = recentGroup("Recent Changes", icon: "clock.arrow.circlepath", entries: changed, empty: "New installs and instruction changes will appear here.")

        return ViewThatFits(in: .horizontal) {
            HStack(alignment: .top, spacing: 12) {
                openedGroup.frame(minWidth: 260)
                changedGroup.frame(minWidth: 260)
            }
            VStack(spacing: 12) {
                openedGroup
                changedGroup
            }
        }
    }

    private func recentGroup(_ title: String, icon: String, entries: [SkillEntry], empty: String) -> some View {
        DetailGroup(title: title, icon: icon) {
            if entries.isEmpty {
                emptyText(model.hasLoaded ? empty : "Scanning library…")
            } else {
                entryRows(Array(entries.sorted(by: newestFirst).prefix(5)))
            }
        }
    }

    private func newestFirst(_ lhs: SkillEntry, _ rhs: SkillEntry) -> Bool {
        lhs.date == rhs.date ? lhs.id < rhs.id : lhs.date > rhs.date
    }

    private func entryRows(_ entries: [SkillEntry]) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(entries) { entry in
                if entry.id != entries.first?.id { AtlasDivider().padding(.horizontal, 8) }
                Button {
                    openSkill(entry.id)
                } label: {
                    HStack(spacing: 8) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(entry.skill.manifest.name).font(AtlasFont.rowTitle).lineLimit(1)
                            Text(entry.detail)
                                .font(AtlasFont.caption)
                                .foregroundStyle(AtlasColor.muted)
                                .lineLimit(1)
                        }
                        Spacer(minLength: 2)
                        Text(entry.date, format: .relative(presentation: .named))
                            .font(AtlasFont.caption)
                            .foregroundStyle(AtlasColor.muted)
                            .fixedSize()
                            .help(entry.date.formatted(date: .abbreviated, time: .shortened))
                        Image(systemName: "chevron.right")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(AtlasColor.muted)
                            .accessibilityHidden(true)
                    }
                    .padding(.vertical, 7)
                    .contentShape(Rectangle())
                }
                .buttonStyle(AtlasRowButtonStyle())
                .help("Open \(entry.skill.manifest.name)")
            }
        }
    }

    private func emptyText(_ text: String) -> some View {
        Text(text)
            .foregroundStyle(AtlasColor.muted)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// Whole-card hit target for dashboard metrics. Hover tints the card; no motion, it's a click target.
private struct MetricButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        MetricCard(configuration: configuration)
    }

    private struct MetricCard: View {
        @Environment(\.isFocused) private var focused
        @State private var hovered = false
        let configuration: Configuration

        var body: some View {
            configuration.label
                .contentShape(Rectangle())
                .background(configuration.isPressed ? AtlasColor.selected : (hovered ? AtlasColor.fill : .clear))
                .overlay(Rectangle().strokeBorder(focused ? AtlasColor.focus : .clear))
                .onHover { hovered = $0 }
        }
    }
}
