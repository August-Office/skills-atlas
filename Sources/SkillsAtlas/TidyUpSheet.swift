import AppKit
import AtlasCore
import SwiftUI

/// Everything safe at once: Health fixes Atlas has tried on a copy, and Keep One Copy for skills
/// whose copies are identical. Lists both with checkboxes, applies the chosen ones, shows what
/// happened and offers Undo.
struct TidyUpSheet: View {
    @Environment(\.dismiss) private var dismiss
    let model: LibraryModel
    @State private var plan: TidyUpPlan?
    @State private var planError: String?
    @State private var fixes: Set<String> = []
    @State private var copies: Set<String> = []
    @State private var working = false
    @State private var outcome: TidyUpOutcome?
    @State private var undone = false
    /// Undo runs once: running it again would restore what's already restored.
    @State private var undoTried = false
    @State private var undoProblems: [String] = []
    /// Agents that read anything Tidy Up changed, for the restart reminder.
    @State private var affected: Set<Agent> = []

    private var selectedCount: Int { fixes.count + copies.count }

    var body: some View {
        VStack(alignment: .leading, spacing: AtlasSpace.l) {
            VStack(alignment: .leading, spacing: 4) {
                Text(outcome == nil ? "Tidy Up" : undone ? "Tidy Up Undone" : "Tidied Up")
                    .atlasHeading()
                    .accessibilityAddTraits(.isHeader)
                    .infoTip("Atlas tries each fix on a copy first. For identical copies, it keeps one folder and links your agents to it.")
                Text(subtitle).foregroundStyle(AtlasColor.muted)
            }
            if let outcome {
                result(outcome)
            } else if let plan {
                if plan.isEmpty {
                    AtlasCard(fill: AtlasColor.inset) {
                        Text("All tidy. There’s nothing to fix or combine.")
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(AtlasSpace.l)
                    }
                } else {
                    list(plan)
                    Text("Extra copies go to the Trash. Every change is backed up and can be undone.")
                        .font(AtlasFont.caption)
                        .foregroundStyle(AtlasColor.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } else if let planError {
                Label(planError, systemImage: "exclamationmark.triangle").fixedSize(horizontal: false, vertical: true)
            } else {
                AtlasProgress("Checking for fixes and identical copies…")
                    .frame(maxWidth: .infinity, minHeight: 160)
            }
            AtlasDivider()
            buttons
        }
        .font(AtlasFont.body)
        .foregroundStyle(AtlasColor.ink)
        .tint(AtlasColor.ink)
        .padding(AtlasSpace.sheet)
        .frame(width: 640)
        .background(AtlasColor.canvas)
        .interactiveDismissDisabled(working)
        .task { await makePlan() }
    }

    private var subtitle: String {
        if let outcome {
            if undone { return "Everything is back the way it was." }
            let count = outcome.changedCount
            return "\(count) \(count == 1 ? "change" : "changes") made"
        }
        guard let plan else { return "Review Health fixes and duplicate copies" }
        return plan.isEmpty ? "No changes needed" : plan.summary
    }

    // MARK: Review

    private func list(_ plan: TidyUpPlan) -> some View {
        AtlasCard {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    if !plan.fixes.isEmpty {
                        header("Problems to Fix", count: plan.fixes.count)
                        ForEach(plan.fixes) { fix in
                            row(isOn: binding(fix.id, in: $fixes), title: fix.skillName,
                                path: fix.folder.path, detail: fix.changes.joined(separator: " · "))
                            if fix.id != plan.fixes.last?.id { AtlasDivider().padding(.horizontal, AtlasSpace.m) }
                        }
                    }
                    if !plan.copies.isEmpty {
                        if !plan.fixes.isEmpty { AtlasDivider() }
                        header("Saved More Than Once", count: plan.copies.count)
                        ForEach(plan.copies) { copy in
                            row(isOn: binding(copy.id, in: $copies), title: copy.skillName, path: nil,
                                detail: copy.shortSummary)
                            if copy.id != plan.copies.last?.id { AtlasDivider().padding(.horizontal, AtlasSpace.m) }
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: 380)
        }
        .disabled(working)
    }

    private func header(_ title: String, count: Int) -> some View {
        Text("\(title) (\(count))")
            .font(AtlasFont.section)
            .padding(.horizontal, AtlasSpace.m)
            .padding(.top, AtlasSpace.m)
            .padding(.bottom, AtlasSpace.xs)
            .accessibilityAddTraits(.isHeader)
    }

    private func row(isOn: Binding<Bool>, title: String, path: String?, detail: String) -> some View {
        Toggle(isOn: isOn) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(AtlasFont.label)
                if let path {
                    Text((path as NSString).abbreviatingWithTildeInPath)
                        .font(AtlasFont.mono).foregroundStyle(AtlasColor.muted)
                        .lineLimit(1).truncationMode(.middle)
                }
                Text(atlasMessage: detail).font(AtlasFont.caption).foregroundStyle(AtlasColor.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .toggleStyle(.checkbox)
        .padding(.horizontal, AtlasSpace.m)
        .padding(.vertical, 8)
    }

    private func binding(_ id: String, in set: Binding<Set<String>>) -> Binding<Bool> {
        Binding(get: { set.wrappedValue.contains(id) },
                set: { if $0 { set.wrappedValue.insert(id) } else { set.wrappedValue.remove(id) } })
    }

    // MARK: Result

    private func result(_ outcome: TidyUpOutcome) -> some View {
        VStack(alignment: .leading, spacing: AtlasSpace.s) {
            if !undone {
                let fixed = outcome.fixes.applied.count
                let linked = outcome.copies.filter { $0.changedCount > 0 }.count
                if fixed > 0 {
                    Label("\(fixed) \(fixed == 1 ? "skill" : "skills") fixed", systemImage: "checkmark.circle.fill")
                }
                if linked > 0 {
                    Label("\(linked) \(linked == 1 ? "skill now lives" : "skills now live") in one folder", systemImage: "checkmark.circle.fill")
                }
            }
            ForEach(outcome.failures, id: \.self) { failure in
                Label(failure, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(AtlasColor.warning)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ForEach(undoProblems, id: \.self) { problem in
                Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(AtlasColor.warning)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !undone, outcome.changedCount > 0 {
                RestartReminder(agents: affected, model: model)
            }
        }
    }

    // MARK: Buttons

    private var buttons: some View {
        HStack {
            if working { AtlasProgress(outcome == nil ? "Tidying up…" : "Undoing…") }
            Spacer()
            if let outcome {
                if !undoTried, outcome.changedCount > 0 {
                    Button("Undo") { Task { await undo(outcome) } }
                        .help("Put everything back as it was")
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
                if let plan, !plan.isEmpty {
                    Button(selectedCount == 1 ? "Tidy Up 1 Item" : "Tidy Up \(selectedCount) Items") { Task { await apply(plan) } }
                        .buttonStyle(AtlasButtonStyle(prominent: true))
                        .keyboardShortcut(.defaultAction)
                        .disabled(selectedCount == 0 || working)
                }
            }
        }
    }

    // MARK: Work

    /// Checks Health again for the current scan and plans from it, so the list matches the files now.
    private func makePlan() async {
        guard plan == nil else { return }
        guard let catalog = model.catalog else { plan = TidyUpPlan(fixes: [], copies: []); return }
        let library = model.library
        // The same context as Home and the menu bar, so trusted sources and reviews match their counts.
        let context = model.healthContext
        do {
            let report = try await library.health(for: catalog, context: context)
            // Trial fixes copy and re-check packages, so planning runs off the main thread.
            let planned = await Task.detached(priority: .userInitiated) { library.tidyUpPlan(report: report, catalog: catalog) }.value
            plan = planned
            fixes = Set(planned.fixes.map(\.id))
            copies = Set(planned.copies.map(\.id))
        } catch {
            planError = error.localizedDescription
        }
    }

    private func apply(_ plan: TidyUpPlan) async {
        working = true
        let chosenFixes = plan.fixes.filter { fixes.contains($0.id) }
        let chosenCopies = plan.copies.filter { copies.contains($0.id) }
        affected = model.agents(reading: chosenFixes.map(\.folder)).union(KeepOneCopyPlan.affectedAgents(chosenCopies))
        outcome = await model.applyTidyUp(fixes: chosenFixes, copySkillIDs: Set(chosenCopies.map(\.skillID)))
        working = false
    }

    private func undo(_ outcome: TidyUpOutcome) async {
        working = true
        undoTried = true
        undoProblems = await model.library.undoTidyUp(outcome)
        undone = undoProblems.isEmpty
        working = false
        await model.reload()
    }
}

extension KeepOneCopyPlan {
    /// What happens to the copies, in one line.
    var shortSummary: String {
        let links = steps.filter { $0.action == .link || $0.action == .relink }.count
        let removals = steps.filter { $0.action == .remove }.count
        var parts = ["Keep \((home.path as NSString).abbreviatingWithTildeInPath)"]
        if links > 0 { parts.append("link \(links)") }
        if removals > 0 { parts.append("remove \(removals)") }
        if !untouched.isEmpty { parts.append("leave \(untouched.count)") }
        return parts.joined(separator: " · ")
    }
}
