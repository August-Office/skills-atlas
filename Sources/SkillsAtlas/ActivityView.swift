import AtlasCore
import Charts
import SwiftUI

/// Skill usage read from local agent history. Everything here is computed on this Mac.
struct ActivityView: View {
    let model: LibraryModel
    let openSkill: (String) -> Void
    @State private var dimension = DimensionChoice.agent
    @State private var showInferred = false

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

    private var summary: ActivitySummary? { model.activity?.summary(for: model.skills) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: AtlasSpace.xl) {
                header
                if let summary {
                    totals(summary)
                    usageChart(summary)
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
                        .padding(.top, 8)
                    }
                } else if model.activityWorking {
                    ProgressView("Reading local agent history…")
                } else {
                    ContentUnavailableView {
                        Label("Which skills have you used?", systemImage: "chart.bar")
                    } description: {
                        Text("Atlas can count skill uses in the history your agents keep on this Mac. Your history stays here.")
                    } actions: {
                        Button("Scan Local History") { Task { await model.scanActivity() } }
                            .buttonStyle(AtlasButtonStyle(prominent: true))
                    }
                    .frame(maxWidth: .infinity, minHeight: 320)
                }
            }
            .frame(maxWidth: 1050, alignment: .leading)
            .padding(AtlasSpace.page)
            .frame(maxWidth: .infinity)
        }
        .background(AtlasColor.canvas)
        .foregroundStyle(AtlasColor.ink)
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Activity").atlasTitle().accessibilityAddTraits(.isHeader)
                Text(model.activity.map { "Updated \($0.generatedAt.formatted(date: .abbreviated, time: .shortened))" }
                     ?? "Counts cover only the history available on this Mac.")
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
        return HStack(spacing: 0) {
            metric("Confirmed Uses", counts.observed, "Successful uses recorded by the agent")
            Divider()
            metric("Possible Uses", counts.inferred, "A model read the skill’s SKILL.md")
            Divider()
            metric("Failed", counts.failures, "Activations that returned an error")
            Divider()
            metric("Skills Used", summary.usage.values.count { $0.counts.observed > 0 }, "Skills with at least one confirmed use")
        }
        .fixedSize(horizontal: false, vertical: true)
        .background(AtlasColor.inset, in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(AtlasColor.border))
    }

    private func metric(_ title: String, _ value: Int, _ help: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(AtlasFont.caption).foregroundStyle(AtlasColor.muted)
            Text(value, format: .number).atlasHeading().monospacedDigit()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(AtlasSpace.l)
        .help(help)
        .accessibilityElement(children: .combine)
    }

    private func usageChart(_ summary: ActivitySummary) -> some View {
        let days = summary.daily().suffix(60)
        return DetailGroup(title: "Usage Over Time") {
            if days.isEmpty {
                Text("No dated activity in the scanned history.").foregroundStyle(AtlasColor.muted)
            } else {
                Chart(days) { day in
                    BarMark(x: .value("Day", day.day, unit: .day), y: .value("Confirmed", day.counts.observed))
                        .foregroundStyle(AtlasColor.ink)
                    if showInferred {
                        BarMark(x: .value("Day", day.day, unit: .day), y: .value("Possible", day.counts.inferred))
                            .foregroundStyle(AtlasColor.muted.opacity(0.5))
                    }
                }
                .frame(height: 160)
                .accessibilityLabel("Skill uses per day")
                Toggle("Include possible uses", isOn: $showInferred).toggleStyle(.checkbox)
                    .font(AtlasFont.caption)
            }
        }
    }

    @ViewBuilder
    private func usageRows(_ rows: [ActivitySummary.SkillUsage], showFailures: Bool = false) -> some View {
        if rows.isEmpty {
            Text("Nothing in the scanned history.").foregroundStyle(AtlasColor.muted)
        }
        ForEach(rows) { row in
            Button { openSkill(row.id) } label: {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(model.skills.first { $0.id == row.id }?.displayName ?? row.id).font(AtlasFont.rowTitle)
                        Text(rowDetail(row)).font(AtlasFont.caption).foregroundStyle(AtlasColor.muted)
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

    private func rowDetail(_ row: ActivitySummary.SkillUsage) -> String {
        var parts: [String] = []
        if let last = row.counts.lastUsed { parts.append("Last \(last.formatted(.relative(presentation: .named)))") }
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
                        RoundedRectangle(cornerRadius: 3).fill(AtlasColor.ink.opacity(0.8))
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
        case .model: return row.id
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
                Text("The scanned history shows no confirmed successful calls for \(ids.count) \(ids.count == 1 ? "skill" : "skills").")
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
        var parts = ["\(item.files) files"]
        if item.skippedTooLarge > 0 { parts.append("\(item.skippedTooLarge) too large") }
        if item.unreadable > 0 { parts.append("\(item.unreadable) unreadable") }
        if item.malformedLines > 0 { parts.append("\(item.malformedLines) unreadable lines") }
        return parts.joined(separator: " · ")
    }
}
