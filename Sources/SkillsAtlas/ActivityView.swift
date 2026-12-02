import AtlasCore
import Charts
import SwiftUI

/// Skill usage read from local agent history. Everything here is computed on this Mac.
struct ActivityView: View {
    let model: LibraryModel
    let openSkill: (String) -> Void
    var unusedSummary: UnusedSkillsSummary?
    @State private var dimension = DimensionChoice.agent
    @State private var reviewUnused = false
    @State private var showInferred = false
    /// DEBUG snapshots only: a day to show as hovered, since a capture can't move the pointer.
    @MainActor static var snapshotHoveredDay: Date?

    enum DimensionChoice: String, CaseIterable, Identifiable {
        case agent = "Agent", model = "Model", project = "Project"
        var id: Self { self }
        var value: ActivitySummary.Dimension {
            switch self {
            case .agent: .agent
            case .model: .model
            case .project: .project
            }
        }
    }

    private var summary: ActivitySummary? { model.activitySummary }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: AtlasSpace.xl) {
                header
                if let summary {
                    if let unused = unusedSummary {
                        unusedSkillsCard(unused)
                    }
                    totals(summary)
                    UsageChart(days: Array(summary.daily().suffix(60)), summary: summary, showInferred: $showInferred)
                    HStack(alignment: .top, spacing: 16) {
                        DetailGroup(title: "Most Used") { usageRows(summary.mostUsed(limit: 8, includingInferred: showInferred)) }
                        DetailGroup(title: "Recently Used") { usageRows(summary.recentlyUsed(limit: 8)) }
                    }
                    if !summary.failedActivations.isEmpty {
                        DetailGroup(title: "Failed Uses", icon: "exclamationmark.triangle") {
                            usageRows(summary.failedActivations, showFailures: true)
                        }
                    }
                    insights(summary)
                    DisclosureGroup("Scan Details") {
                        VStack(alignment: .leading, spacing: 16) {
                            breakdown(summary)
                            unused(summary)
                            coverage(summary)
                        }
                        .padding(.top, AtlasSpace.s)
                    }
                } else if model.activityWorking {
                    AtlasProgress("Reading local agent history…")
                } else {
                    ContentUnavailableView {
                        Label("No Activity Scan Yet", systemImage: "chart.bar")
                    } description: {
                        Text("See which skills your agents use. Your history stays on this Mac.")
                    } actions: {
                        Button("Scan Local History") { Task { await model.scanActivity() } }
                            .buttonStyle(AtlasButtonStyle(prominent: true))
                    }
                    .frame(maxWidth: .infinity, minHeight: 320)
                }
            }
            .frame(maxWidth: AtlasSpace.pageWidth, alignment: .leading)
            .padding(AtlasSpace.page)
            .frame(maxWidth: .infinity)
            .atlasPageEnd()
        }
        .background(AtlasColor.canvas)
        .foregroundStyle(AtlasColor.ink)
        .sheet(isPresented: $reviewUnused) {
            if let unusedSummary {
                UnusedSkillsReviewSheet(summary: unusedSummary, model: model)
            }
        }
    }

    private func unusedSkillsCard(_ unused: UnusedSkillsSummary) -> some View {
        AtlasCard(fill: AtlasColor.inset) {
            VStack(alignment: .leading, spacing: AtlasSpace.s) {
                Text("\(unused.count) \(unused.count == 1 ? "skill" : "skills") with no confirmed use in 90 days")
                    .font(AtlasFont.label)
                Text(unused.explanation).font(AtlasFont.caption).foregroundStyle(AtlasColor.muted)
                    .fixedSize(horizontal: false, vertical: true)
                Button("Review…") { reviewUnused = true }
                    .buttonStyle(AtlasButtonStyle())
            }
            .padding(AtlasSpace.m)
        }
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Activity").atlasTitle().accessibilityAddTraits(.isHeader)
                Text(model.activity.map { "Updated \($0.generatedAt.formatted(date: .abbreviated, time: .shortened))" }
                     ?? "Based on the history on this Mac")
                    .font(AtlasFont.caption).foregroundStyle(AtlasColor.muted)
            }
            Spacer()
            Toggle("Keep Between Launches", isOn: Binding(
                get: { model.activityPersistent },
                set: { value in Task { await model.setActivityPersistence(value) } }
            ))
            .toggleStyle(.checkbox)
            .help("Save activity counts and scan progress on this Mac. Prompts and messages stay out of the index.")
            if model.activity != nil {
                Button("Clear") { Task { await model.clearActivity() } }
                    .help("Forget these counts. Your agents’ history isn’t touched.")
                    .disabled(model.activityWorking)
                Button { Task { await model.scanActivity() } } label: {
                    Label(model.activityWorking ? "Scanning…" : "Scan", systemImage: "arrow.clockwise")
                }
                .buttonStyle(AtlasButtonStyle(prominent: true))
                .disabled(model.activityWorking)
            }
        }
        .buttonStyle(AtlasButtonStyle())
    }

    private func totals(_ summary: ActivitySummary) -> some View {
        let counts = summary.totals
        return HStack(spacing: AtlasSpace.s) {
            metric("Confirmed Uses", counts.observed, "Times an agent recorded using a skill")
            metric("Possible Uses", counts.inferred, "An agent opened the skill’s SKILL.md, so it probably used it")
            metric("Failed", counts.failures, "Times an agent tried a skill and got an error")
            metric("Skills Used", summary.usage.values.count { $0.counts.observed > 0 }, "Skills with at least one confirmed use")
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private func metric(_ title: String, _ value: Int, _ help: String) -> some View {
        AtlasStatTile(value: value) { Text(title) }
            .help(help)
    }

    @ViewBuilder
    private func usageRows(_ rows: [ActivitySummary.SkillUsage], showFailures: Bool = false) -> some View {
        if rows.isEmpty {
            Text("No uses recorded here.").foregroundStyle(AtlasColor.muted)
        }
        ForEach(rows) { row in
            Button { openSkill(row.id) } label: {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(model.skills.first { $0.id == row.id }?.displayName ?? row.id).font(AtlasFont.rowTitle)
                        Text(rowDetail(row)).font(AtlasFont.caption).foregroundStyle(AtlasColor.muted)
                            .lineLimit(1)
                            .help(modelsHelp(row))
                    }
                    Spacer()
                    Text(showFailures ? "\(row.counts.failures) failed" : "\(row.counts.observed)")
                        .font(AtlasFont.metadata).monospacedDigit()
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(AtlasRowButtonStyle())
        }
    }

    /// Models that used a skill, most uses first. Unknown models are left out.
    private func models(for row: ActivitySummary.SkillUsage) -> [String] {
        summary?.breakdown(by: .model, skill: row.id).filter { !$0.isUnknown }.map { ModelName.display($0.id) } ?? []
    }

    private func modelsHelp(_ row: ActivitySummary.SkillUsage) -> String {
        let names = models(for: row)
        return names.isEmpty ? "The history didn’t record which model used it" : "Used by " + names.formatted(.list(type: .and))
    }

    private func rowDetail(_ row: ActivitySummary.SkillUsage) -> String {
        var parts: [String] = []
        if let last = row.counts.lastUsed { parts.append("Last \(AtlasClock.relative(last))") }
        // The model that used it most, with a count of the rest; hover lists them all.
        let names = models(for: row)
        if let first = names.first { parts.append(names.count > 1 ? "\(first) +\(names.count - 1)" : first) }
        if row.counts.inferred > 0 { parts.append("\(row.counts.inferred) inferred") }
        if row.confidence < .invocationName { parts.append("matched by name") }
        return parts.joined(separator: " · ")
    }

    private func breakdown(_ summary: ActivitySummary) -> some View {
        DetailGroup(title: "Breakdown") {
            AtlasSegmentedControl(title: "By", options: DimensionChoice.allCases, selection: $dimension, label: \.rawValue)
            let rows = summary.breakdown(by: dimension.value)
            let maximum = max(1, rows.map(\.counts.observed).max() ?? 1)
            ForEach(rows.prefix(10)) { row in
                HStack {
                    Text(label(for: row)).lineLimit(1).truncationMode(.middle)
                        .frame(width: 220, alignment: .leading)
                    GeometryReader { proxy in
                        RoundedRectangle(cornerRadius: 3, style: .continuous).fill(AtlasColor.ink.opacity(0.8))
                            .frame(width: proxy.size.width * CGFloat(row.counts.observed) / CGFloat(maximum))
                    }
                    .frame(height: 8)
                    Text(row.counts.observed, format: .number).font(AtlasFont.metadata).monospacedDigit()
                        .frame(width: 48, alignment: .trailing)
                }
                .accessibilityElement(children: .combine)
            }
        }
    }

    private func label(for row: ActivitySummary.Breakdown) -> String {
        if row.isUnknown { return "Unknown" }
        switch dimension {
        case .agent: return Agent(rawValue: row.id)?.name ?? row.id
        case .project: return (row.id as NSString).abbreviatingWithTildeInPath
        case .model: return ModelName.display(row.id)
        }
    }

    @ViewBuilder
    private func insights(_ summary: ActivitySummary) -> some View {
        let items = ActivityInsights.generate(skills: model.skills, summary: summary)
            .filter { $0.kind != .noObservedUsage }
        if !items.isEmpty {
            DetailGroup(title: "Insights", icon: "lightbulb") {
                ForEach(items.prefix(12)) { insight in
                    Button { openSkill(insight.skillID) } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(model.skills.first { $0.id == insight.skillID }?.displayName ?? insight.skillID).font(AtlasFont.rowTitle)
                            Text(insight.message).font(AtlasFont.caption).foregroundStyle(AtlasColor.muted)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(AtlasRowButtonStyle())
                }
            }
        }
    }

    @ViewBuilder
    private func unused(_ summary: ActivitySummary) -> some View {
        let ids = summary.skillsWithoutObservedUsage
        if !ids.isEmpty {
            DetailGroup(title: ActivitySummary.noObservedUsageLabel) {
                Text("The scanned history has no confirmed uses for \(ids.count) \(ids.count == 1 ? "skill" : "skills").")
                    .font(AtlasFont.caption).foregroundStyle(AtlasColor.muted)
                    .fixedSize(horizontal: false, vertical: true)
                Text(ids.prefix(40).joined(separator: ", ") + (ids.count > 40 ? " …" : ""))
                    .font(AtlasFont.metadata).copyable(ids.joined(separator: ", "))
            }
        }
    }

    private func coverage(_ summary: ActivitySummary) -> some View {
        DetailGroup(title: "What Atlas Read") {
            ForEach(summary.coverage.values.sorted { $0.agent < $1.agent }, id: \.agent) { item in
                HStack {
                    AgentLabel(agent: item.agent)
                    Spacer()
                    Text(coverageText(item)).font(AtlasFont.caption).foregroundStyle(AtlasColor.muted)
                }
            }
        }
    }

    private func coverageText(_ item: ActivityCoverage) -> String {
        guard item.foundHistory else { return "No history on this Mac" }
        var parts = ["\(item.files) \(item.files == 1 ? "file" : "files")"]
        if item.skippedTooLarge > 0 { parts.append("\(item.skippedTooLarge) too large") }
        if item.unreadable > 0 { parts.append("\(item.unreadable) unreadable") }
        if item.malformedLines > 0 { parts.append("\(item.malformedLines) unreadable \(item.malformedLines == 1 ? "line" : "lines")") }
        return parts.joined(separator: " · ")
    }
}

/// The usage chart. It owns the hovered day, so moving the pointer across the bars redraws this view
/// and not the whole Activity page, which would total, rank and group every bucket on each move.
private struct UsageChart: View {
    /// The last 60 days, worked out by the page, not on every pointer move.
    let days: [ActivitySummary.Day]
    let summary: ActivitySummary
    @Binding var showInferred: Bool
    /// The day under the pointer in the chart, for its tooltip.
    @State private var hoveredDay: Date? = ActivityView.snapshotHoveredDay

    var body: some View {
        DetailGroup(title: "Usage Over Time") {
            if days.isEmpty {
                Text("No dated activity in the scanned history.").foregroundStyle(AtlasColor.muted)
            } else {
                let midpoint = days.count > 1 ? days[days.index(days.startIndex, offsetBy: days.count / 2)].day : .distantFuture
                Chart(days) { day in
                    // Other days dim while one is hovered, so the tooltip's bar stands out.
                    let dimmed = hoveredDay != nil && hoveredDay != day.day
                    BarMark(x: .value("Day", day.day, unit: .day), y: .value("Confirmed", day.counts.observed))
                        .foregroundStyle(AtlasColor.ink.opacity(dimmed ? 0.25 : 1))
                        .cornerRadius(4)
                        // Beside the bar, on the side with room, so the tooltip never covers the bar it describes.
                        .annotation(position: day.day >= midpoint ? .leading : .trailing, alignment: .top, spacing: 8,
                                    overflowResolution: .init(x: .fit(to: .chart), y: .fit(to: .chart))) {
                            if hoveredDay == day.day { dayTooltip(day, summary: summary) }
                        }
                    if showInferred {
                        BarMark(x: .value("Day", day.day, unit: .day), y: .value("Possible", day.counts.inferred))
                            .foregroundStyle(AtlasColor.muted.opacity(dimmed ? 0.15 : 0.5))
                            .cornerRadius(4)
                    }
                }
                .chartOverlay { proxy in
                    GeometryReader { geometry in
                        Rectangle().fill(.clear).contentShape(Rectangle())
                            .onContinuousHover { phase in
                                switch phase {
                                case .active(let location):
                                    guard let plot = proxy.plotFrame else { return }
                                    let x = location.x - geometry[plot].origin.x
                                    guard let date: Date = proxy.value(atX: x) else { hoveredDay = nil; return }
                                    let start = Calendar.current.startOfDay(for: date)
                                    hoveredDay = days.contains { $0.day == start } ? start : nil
                                case .ended:
                                    hoveredDay = nil
                                }
                            }
                    }
                }
                // Faint horizontal guides only: the bars carry the data, not the grid.
                .chartYAxis {
                    AxisMarks(position: .trailing) {
                        AxisGridLine().foregroundStyle(AtlasColor.hairline)
                        AxisValueLabel().font(AtlasFont.metadata)
                    }
                }
                .chartXAxis {
                    AxisMarks {
                        AxisValueLabel(format: .dateTime.month(.abbreviated).day()).font(AtlasFont.metadata)
                    }
                }
                .frame(height: 160)
                .accessibilityLabel("Skill uses per day")
                Toggle("Include Possible Uses", isOn: $showInferred).toggleStyle(.checkbox)
                    .font(AtlasFont.caption)
            }
        }
    }

    /// What happened on one day: how many uses, and which models made them.
    private func dayTooltip(_ day: ActivitySummary.Day, summary: ActivitySummary) -> some View {
        let models = summary.breakdown(by: .model, day: day.day)
            .filter { $0.counts.observed + (showInferred ? $0.counts.inferred : 0) > 0 }
        return VStack(alignment: .leading, spacing: 6) {
            Text(day.day, format: .dateTime.weekday(.wide).month(.abbreviated).day())
                .font(AtlasFont.label)
            Text(useCount(day.counts))
                .font(AtlasFont.caption)
                .foregroundStyle(AtlasColor.muted)
            if !models.isEmpty {
                AtlasDivider()
                ForEach(models.prefix(4)) { row in
                    HStack(spacing: AtlasSpace.m) {
                        Text(row.isUnknown ? "Unknown model" : ModelName.display(row.id))
                            .lineLimit(1)
                        Spacer(minLength: AtlasSpace.s)
                        Text(row.counts.observed + (showInferred ? row.counts.inferred : 0), format: .number)
                            .monospacedDigit()
                            .foregroundStyle(AtlasColor.muted)
                    }
                    .font(AtlasFont.caption)
                }
                if models.count > 4 {
                    Text("\(models.count - 4) more").font(AtlasFont.caption).foregroundStyle(AtlasColor.muted)
                }
            }
        }
        .padding(AtlasSpace.m)
        .frame(minWidth: 180, maxWidth: 240, alignment: .leading)
        .background(AtlasColor.canvas, in: RoundedRectangle(cornerRadius: AtlasRadius.tile, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: AtlasRadius.tile, style: .continuous).strokeBorder(AtlasColor.ring))
        .shadow(color: .black.opacity(0.08), radius: 8, y: 3)
        .allowsHitTesting(false)
    }

    private func useCount(_ counts: ActivitySummary.Counts) -> String {
        var parts = ["\(counts.observed) confirmed \(counts.observed == 1 ? "use" : "uses")"]
        if showInferred, counts.inferred > 0 { parts.append("\(counts.inferred) possible") }
        if counts.failures > 0 { parts.append("\(counts.failures) failed") }
        return parts.joined(separator: " · ")
    }
}
