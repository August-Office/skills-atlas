import AppKit
import AtlasCore
import SwiftUI

/// Keeps one copy of every skill whose copies are identical. No version has to be chosen, so the
/// whole set can go at once; skills with different versions stay on their own sheet.
struct KeepOneCopyAllSheet: View {
    @Environment(\.dismiss) private var dismiss
    let plans: [KeepOneCopyPlan]
    let model: LibraryModel
    @State private var selected: Set<String>
    @State private var working = false
    @State private var results: [KeepOneCopyResult]?
    @State private var undone = false
    @State private var problems: [String] = []

    init(plans: [KeepOneCopyPlan], model: LibraryModel) {
        self.plans = plans
        self.model = model
        _selected = State(initialValue: Set(plans.map(\.id)))
    }

    /// Plans for skills whose active copies are all the same package. A skill with a link to the
    /// person's own folder stays on its own sheet: the copy they edit may not be the one kept.
    static func plans(for skills: [Skill]) -> [KeepOneCopyPlan] {
        skills.filter { $0.versionGroups.count == 1 }.compactMap { $0.keepOneCopyPlan() }
            .filter { !$0.leavesOwnFolderLinks }
            .sorted { $0.skillName.localizedStandardCompare($1.skillName) == .orderedAscending }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: AtlasSpace.l) {
            VStack(alignment: .leading, spacing: 4) {
                Text(results == nil ? "Keep One Copy of Each Skill" : undone ? "Copies Restored" : "One Copy Kept")
                    .atlasHeading()
                    .accessibilityAddTraits(.isHeader)
                Text(subtitle).foregroundStyle(AtlasColor.muted)
            }
            if let results {
                outcome(results)
            } else {
                AtlasCard {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 0) {
                            ForEach(plans) { plan in
                                Toggle(isOn: Binding(
                                    get: { selected.contains(plan.id) },
                                    set: { if $0 { selected.insert(plan.id) } else { selected.remove(plan.id) } }
                                )) {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(plan.skillName).font(AtlasFont.label)
                                        Text(summary(plan)).font(AtlasFont.caption).foregroundStyle(AtlasColor.muted)
                                            .fixedSize(horizontal: false, vertical: true)
                                    }
                                }
                                .toggleStyle(.checkbox)
                                .padding(.horizontal, AtlasSpace.m)
                                .padding(.vertical, 8)
                                if plan.id != plans.last?.id { AtlasDivider().padding(.horizontal, AtlasSpace.m) }
                            }
                        }
                    }
                    .frame(maxHeight: 340)
                }
                .disabled(working)
                Text("Each skill’s copies are identical, so nothing about the skill changes. Agents keep finding it where they look: their folder becomes a link to the kept copy, or their copy goes to the Trash when they already read the kept one. Undo puts everything back.")
                    .font(AtlasFont.caption)
                    .foregroundStyle(AtlasColor.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            AtlasDivider()
            HStack {
                if working { AtlasProgress(results == nil ? "Keeping one copy…" : "Restoring…") }
                Spacer()
                if let results {
                    if !undone, results.contains(where: { $0.changedCount > 0 }) {
                        Button("Undo") { Task { await undo(results) } }
                            .buttonStyle(AtlasButtonStyle())
                            .disabled(working)
                    }
                    Button("Done") { dismiss() }
                        .buttonStyle(AtlasButtonStyle(prominent: true))
                        .keyboardShortcut(.defaultAction)
                        .disabled(working)
                } else {
                    Button("Cancel", role: .cancel) { dismiss() }
                        .buttonStyle(AtlasButtonStyle())
                        .keyboardShortcut(.cancelAction)
                        .disabled(working)
                    Button(selected.count == 1 ? "Keep One Copy" : "Keep One Copy of \(selected.count) Skills") { Task { await apply() } }
                        .buttonStyle(AtlasButtonStyle(prominent: true))
                        .keyboardShortcut(.defaultAction)
                        .disabled(selected.isEmpty || working)
                }
            }
        }
        .font(AtlasFont.body)
        .foregroundStyle(AtlasColor.ink)
        .tint(AtlasColor.ink)
        .padding(AtlasSpace.sheet)
        .frame(width: 600)
        .background(AtlasColor.canvas)
        .interactiveDismissDisabled(working)
    }

    private var subtitle: String {
        if let results {
            if undone { return "Every copy is back where it was." }
            let count = results.reduce(0) { $0 + $1.changedCount }
            return "\(count) \(count == 1 ? "copy" : "copies") now point to one folder. Restart running agents to pick up the change."
        }
        let copies = plans.reduce(0) { $0 + $1.steps.count + 1 }
        return "\(plans.count) \(plans.count == 1 ? "skill is" : "skills are") saved \(copies) times in all"
    }

    private func summary(_ plan: KeepOneCopyPlan) -> String {
        let links = plan.steps.filter { $0.action == .link || $0.action == .relink }.count
        let removals = plan.steps.filter { $0.action == .remove }.count
        var parts = ["Keep \((plan.home.path as NSString).abbreviatingWithTildeInPath)"]
        if links > 0 { parts.append("link \(links)") }
        if removals > 0 { parts.append("remove \(removals)") }
        if !plan.untouched.isEmpty { parts.append("leave \(plan.untouched.count)") }
        return parts.joined(separator: " · ")
    }

    private func outcome(_ results: [KeepOneCopyResult]) -> some View {
        let failures = results.flatMap(\.failures)
        return VStack(alignment: .leading, spacing: AtlasSpace.s) {
            ForEach(failures, id: \.path) { failure in
                Label("\((failure.path as NSString).abbreviatingWithTildeInPath): \(failure.message)", systemImage: "exclamationmark.triangle")
                    .foregroundStyle(AtlasColor.warning)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ForEach(problems, id: \.self) { problem in
                Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(AtlasColor.warning)
            }
            if failures.isEmpty, problems.isEmpty, !undone {
                Label("Done. Each skill now lives in one folder.", systemImage: "checkmark.circle.fill")
            }
        }
    }

    private func apply() async {
        working = true
        var done: [KeepOneCopyResult] = []
        for plan in plans where selected.contains(plan.id) {
            let outcome = await model.library.keepOneCopy(plan)
            done.append(outcome)
            if outcome.isReversible, outcome.failures.isEmpty {
                await model.recordKeepOneCopy(skillID: plan.skillID, skillName: plan.skillName, result: outcome)
            }
        }
        results = done
        working = false
        await model.reload()
    }

    private func undo(_ results: [KeepOneCopyResult]) async {
        working = true
        var failures: [String] = []
        for result in results.reversed() {
            failures += await model.library.undoKeepOneCopy(result).map { "\(($0.path as NSString).abbreviatingWithTildeInPath): \($0.message)" }
        }
        problems = failures
        undone = failures.isEmpty
        working = false
        await model.reload()
    }
}
