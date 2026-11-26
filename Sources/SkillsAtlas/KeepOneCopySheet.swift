import AppKit
import AtlasCore
import SwiftUI

/// Chooses the version to keep, shows what happens to every other copy, carries it out and offers Undo.
struct KeepOneCopySheet: View {
    @Environment(\.dismiss) private var dismiss
    let skill: Skill
    let model: LibraryModel
    @State private var versionID: String?
    @State private var working = false
    @State private var result: KeepOneCopyResult?
    @State private var undone = false
    @State private var problems: [String] = []
    /// Agents that read any copy the plan touched, for the restart reminder.
    @State private var affected: Set<Agent> = []

    init(skill: Skill, model: LibraryModel) {
        self.skill = skill
        self.model = model
        // Start on the version the plan would keep: the recommended one may have no personal folder.
        _versionID = State(initialValue: skill.keepOneCopyPlan()?.keep.fingerprint ?? skill.versionRecommendation?.version.id ?? skill.versionGroups.first?.id)
    }

    private var groups: [SkillVersionGroup] { skill.versionGroups }
    private var recommended: String? { skill.versionRecommendation?.version.id }
    private var plan: KeepOneCopyPlan? { skill.keepOneCopyPlan(keeping: groups.first { $0.id == versionID }) }

    var body: some View {
        VStack(alignment: .leading, spacing: AtlasSpace.l) {
            VStack(alignment: .leading, spacing: 4) {
                Text(result == nil ? "Keep One Copy" : undone ? "Copies Restored" : "One Copy Kept")
                    .atlasHeading()
                    .accessibilityAddTraits(.isHeader)
                Text(skill.displayName).foregroundStyle(AtlasColor.muted).copyable(skill.displayName)
            }
            if let result {
                outcome(result)
            } else {
                if groups.count > 1 { versionPicker }
                if let plan { preview(plan) } else {
                    Text("Every copy of this version is a link, a project copy or managed by its source, so Atlas has no folder of it to keep. Choose another version.")
                        .foregroundStyle(AtlasColor.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Text("Agents keep finding the skill where they look for it: Atlas links their folder to the kept copy, or removes their copy when they already read the kept one. Removed folders go to the Trash, and Undo puts everything back.")
                    .font(AtlasFont.caption)
                    .foregroundStyle(AtlasColor.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            AtlasDivider()
            buttons
        }
        .font(AtlasFont.body)
        .foregroundStyle(AtlasColor.ink)
        .tint(AtlasColor.ink)
        .padding(AtlasSpace.sheet)
        .frame(width: 600)
        .background(AtlasColor.canvas)
        .interactiveDismissDisabled(working)
    }

    // MARK: Version

    private var versionPicker: some View {
        VStack(alignment: .leading, spacing: AtlasSpace.xs) {
            Text("Version to keep").font(AtlasFont.section)
            ForEach(Array(groups.enumerated()), id: \.element.id) { index, group in
                Button { versionID = group.id } label: {
                    HStack(alignment: .firstTextBaseline, spacing: AtlasSpace.s) {
                        Image(systemName: versionID == group.id ? "largecircle.fill.circle" : "circle")
                            .foregroundStyle(versionID == group.id ? AtlasColor.ink : AtlasColor.muted)
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text(group.manifestVersion.map { "Version \($0)" } ?? "Version \(index + 1)").font(AtlasFont.label)
                                if group.id == recommended {
                                    Text("Recommended").font(AtlasFont.caption).foregroundStyle(AtlasColor.muted)
                                }
                            }
                            Text(detail(group)).font(AtlasFont.caption).foregroundStyle(AtlasColor.muted)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer(minLength: 0)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(versionID == group.id ? .isSelected : [])
            }
        }
        .disabled(working)
    }

    private func detail(_ group: SkillVersionGroup) -> String {
        var parts = ["\(group.locations.count) \(group.locations.count == 1 ? "copy" : "copies")"]
        let agents = Set(group.locations.flatMap(\.agents))
        if !agents.isEmpty { parts.append("read by " + agents.map(\.name).sorted().prefix(3).joined(separator: ", ") + (agents.count > 3 ? " and \(agents.count - 3) more" : "")) }
        if let date = group.modifiedAt { parts.append("changed \(AtlasClock.relative(date))") }
        if group.locations.contains(where: \.hasLocalModifications) { parts.append("has your edits") }
        return parts.joined(separator: " · ")
    }

    // MARK: Preview

    private func preview(_ plan: KeepOneCopyPlan) -> some View {
        AtlasCard {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    row(icon: "checkmark.circle.fill", title: "Keep", location: plan.keep, detail: keepDetail(plan))
                    ForEach(plan.steps) { step in
                        AtlasDivider().padding(.horizontal, AtlasSpace.m)
                        row(icon: icon(step.action), title: title(step.action), location: step.location,
                            detail: detail(step, keep: plan.keep), warning: warning(step))
                    }
                    ForEach(plan.untouched) { item in
                        AtlasDivider().padding(.horizontal, AtlasSpace.m)
                        row(icon: "minus.circle", title: "Leave", location: item.location, detail: item.reason, muted: true)
                    }
                }
            }
            .frame(maxHeight: 320)
        }
    }

    private func row(icon: String, title: String, location: SkillLocation, detail: String, warning: String? = nil, muted: Bool = false) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: AtlasSpace.s) {
            Image(systemName: icon).frame(width: 16).foregroundStyle(AtlasColor.muted).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(title).font(AtlasFont.label)
                    Text(InstructionView.shortPath(location)).font(AtlasFont.mono)
                        .lineLimit(1).truncationMode(.middle)
                }
                Text(detail).font(AtlasFont.caption).foregroundStyle(AtlasColor.muted)
                    .fixedSize(horizontal: false, vertical: true)
                if let warning {
                    Label(warning, systemImage: "exclamationmark.triangle")
                        .font(AtlasFont.caption).foregroundStyle(AtlasColor.warning)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .opacity(muted ? 0.75 : 1)
        .padding(.horizontal, AtlasSpace.m)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func icon(_ action: KeepOneCopyPlan.Action) -> String {
        switch action {
        case .link, .relink: "link"
        case .remove: "trash"
        case .replaceWithKept: "arrow.triangle.swap"
        }
    }

    private func title(_ action: KeepOneCopyPlan.Action) -> String {
        switch action {
        case .link: "Link"
        case .relink: "Relink"
        case .remove: "Remove"
        case .replaceWithKept: "Replace"
        }
    }

    private func detail(_ step: KeepOneCopyPlan.Step, keep: SkillLocation) -> String {
        switch step.action {
        case .link:
            let added = Array(Set(step.location.agents).subtracting(keep.agents))
            return "Replaced with a link, so \(names(added)) \(added.count == 1 ? "reads" : "read") the kept copy."
        case .relink:
            return "This link will point to the kept copy."
        case .remove:
            return "Moved to the Trash. \(names(step.location.agents)) already read the kept copy."
        case .replaceWithKept:
            return "This version goes to the Trash and the kept one takes its place, so \(names(step.location.agents)) read it here."
        }
    }

    private func keepDetail(_ plan: KeepOneCopyPlan) -> String {
        guard plan.home != plan.keep.folder else {
            return "Read by " + names(plan.keep.agents) + ". Every other copy below will point here."
        }
        let place = (plan.home.path as NSString).abbreviatingWithTildeInPath
        var text = "Moves to \(place), the shared folder, so it doesn’t depend on one agent’s folder."
        if plan.linksKeptCopyBack {
            let shared = plan.steps.first { $0.action == .replaceWithKept }?.location.agents ?? []
            let readers = Array(Set(plan.keep.agents).subtracting(shared))
            text += readers.isEmpty
                ? " A link stays here so anything that pointed to this folder keeps working."
                : " A link stays here so " + names(readers) + " \(readers.count == 1 ? "keeps" : "keep") reading it."
        }
        return text
    }

    private func warning(_ step: KeepOneCopyPlan.Step) -> String? {
        if step.losesLocalEdits { return "This copy has edits you made. They go to the Trash with it." }
        if step.changesVersion { return "A different version: its agents switch to the kept one." }
        return nil
    }

    private func names(_ agents: [Agent]) -> String {
        let names = Set(agents).map(\.name).sorted()
        guard !names.isEmpty else { return "no agents" }
        return names.count <= 3 ? names.formatted(.list(type: .and)) : names.prefix(2).joined(separator: ", ") + " and \(names.count - 2) more"
    }

    // MARK: Result

    private func outcome(_ result: KeepOneCopyResult) -> some View {
        VStack(alignment: .leading, spacing: AtlasSpace.s) {
            if undone {
                Text("Every copy is back where it was.")
            } else if result.changedCount > 0 {
                Label("\(result.changedCount) \(result.changedCount == 1 ? "copy" : "copies") now use one folder.",
                      systemImage: "checkmark.circle.fill")
                RestartReminder(agents: affected, model: model)
            }
            ForEach(result.failures, id: \.path) { failure in
                Label("\((failure.path as NSString).abbreviatingWithTildeInPath): \(failure.message)", systemImage: "exclamationmark.triangle")
                    .foregroundStyle(AtlasColor.warning)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ForEach(problems, id: \.self) { problem in
                Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(AtlasColor.warning)
            }
        }
    }

    // MARK: Buttons

    private var buttons: some View {
        HStack {
            if working { AtlasProgress(result == nil ? "Keeping one copy…" : "Restoring…") }
            Spacer()
            if let result {
                if !undone, result.changedCount > 0 {
                    Button("Undo") { Task { await undo(result) } }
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
                Button("Keep One Copy") { if let plan { Task { await apply(plan) } } }
                    .buttonStyle(AtlasButtonStyle(prominent: true))
                    .keyboardShortcut(.defaultAction)
                    .disabled(plan == nil || working)
            }
        }
    }

    private func apply(_ plan: KeepOneCopyPlan) async {
        working = true
        affected = KeepOneCopyPlan.affectedAgents([plan])
        let outcome = await model.library.keepOneCopy(plan)
        result = outcome
        working = false
        if outcome.isReversible, outcome.failures.isEmpty {
            await model.recordKeepOneCopy(skillID: plan.skillID, skillName: plan.skillName, result: outcome)
        }
        await model.reload()
    }

    private func undo(_ result: KeepOneCopyResult) async {
        working = true
        let failures = await model.library.undoKeepOneCopy(result)
        problems = failures.map { "\(($0.path as NSString).abbreviatingWithTildeInPath): \($0.message)" }
        undone = failures.isEmpty
        working = false
        await model.reload()
    }
}
