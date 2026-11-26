import AppKit
import AtlasCore
import SwiftUI

/// Health items to fix, from one row's Fix button or from Fix All.
struct HealthFixRequest: Identifiable {
    let id = UUID()
    let items: [HealthItem]
}

/// Plans fixes on trial copies, shows exactly what each changes, applies the chosen ones with a
/// backup, and offers Undo.
struct HealthFixSheet: View {
    @Environment(\.dismiss) private var dismiss
    let request: HealthFixRequest
    let model: LibraryModel
    @State private var fixes: [HealthFix]?
    @State private var selected: Set<String> = []
    @State private var working = false
    @State private var outcome: HealthFixOutcome?
    @State private var undone = false
    @State private var undoError: String?
    @State private var affected: Set<Agent> = []

    var body: some View {
        VStack(alignment: .leading, spacing: AtlasSpace.l) {
            VStack(alignment: .leading, spacing: 4) {
                Text(outcome == nil ? "Fix Problems" : undone ? "Fixes Undone" : "Problems Fixed")
                    .atlasHeading()
                    .accessibilityAddTraits(.isHeader)
                Text(subtitle).foregroundStyle(AtlasColor.muted)
            }
            if let outcome {
                result(outcome)
            } else if let fixes {
                if fixes.isEmpty {
                    AtlasCard(fill: AtlasColor.inset) {
                        Text("Atlas can’t fix \(request.items.count == 1 ? "this" : "these") automatically. The fix would need a judgement call, the copy belongs to a plugin or another source, or the change would cause a new problem. Review the skill, remove the copy, or mark the item as reviewed.")
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(AtlasSpace.l)
                    }
                } else {
                    list(fixes)
                }
            } else {
                AtlasProgress("Trying fixes on a copy of each skill…")
                    .frame(maxWidth: .infinity, minHeight: 160)
            }
            if outcome == nil {
                Text("Atlas tries each fix on a copy first and offers it only if it clears the problem without adding a new one. It backs up each skill before changing it, so you can undo.")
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
        .frame(width: 640)
        .background(AtlasColor.canvas)
        .interactiveDismissDisabled(working)
        .task { await plan() }
    }

    private var subtitle: String {
        if let outcome {
            if undone { return "Every skill is back the way it was." }
            let count = outcome.applied.count
            return "\(count) \(count == 1 ? "fix" : "fixes") applied. Agents read the fixed skills the next time they load them."
        }
        guard let fixes else { return "Checking \(request.items.count) \(request.items.count == 1 ? "item" : "items")" }
        let items = Set(fixes.flatMap(\.resolvedItemIDs)).count
        return fixes.isEmpty ? "No safe fix found" : "\(fixes.count) \(fixes.count == 1 ? "skill" : "skills") to change, clearing \(items) of \(request.items.count) \(request.items.count == 1 ? "item" : "items")"
    }

    // MARK: Preview

    private func list(_ fixes: [HealthFix]) -> some View {
        AtlasCard {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(fixes) { fix in
                        HealthFixRow(fix: fix, isSelected: Binding(
                            get: { selected.contains(fix.id) },
                            set: { if $0 { selected.insert(fix.id) } else { selected.remove(fix.id) } }
                        ), selectable: fixes.count > 1)
                        if fix.id != fixes.last?.id { AtlasDivider().padding(.horizontal, AtlasSpace.m) }
                    }
                }
            }
            .frame(maxHeight: 380)
        }
        .disabled(working)
    }

    // MARK: Result

    private func result(_ outcome: HealthFixOutcome) -> some View {
        VStack(alignment: .leading, spacing: AtlasSpace.s) {
            if !undone {
                ForEach(outcome.applied) { applied in
                    Label {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(applied.fix.skillName).font(AtlasFont.label)
                            Text(applied.fix.changes.joined(separator: " · "))
                                .font(AtlasFont.caption).foregroundStyle(AtlasColor.muted)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    } icon: {
                        Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                    }
                }
            }
            ForEach(outcome.failures) { failure in
                Label {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(failure.skillName).font(AtlasFont.label)
                        Text(failure.message).font(AtlasFont.caption).foregroundStyle(AtlasColor.muted)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                } icon: {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(AtlasColor.warning)
                }
            }
            if let undoError {
                Label(undoError, systemImage: "exclamationmark.triangle").foregroundStyle(AtlasColor.warning)
            }
            if !undone, outcome.applied.contains(where: { $0.backup != nil }) {
                Text("Backups are in Skills Atlas’s Backups/Fixes folder.")
                    .font(AtlasFont.caption).foregroundStyle(AtlasColor.muted)
            }
            if !undone, !outcome.applied.isEmpty {
                RestartReminder(agents: affected, model: model)
            }
        }
    }

    // MARK: Buttons

    private var buttons: some View {
        HStack {
            if working { AtlasProgress(outcome == nil ? "Fixing…" : "Undoing…") }
            Spacer()
            if let outcome {
                if !undone, !outcome.applied.isEmpty {
                    Button("Undo") { Task { await undo(outcome) } }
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
                if let fixes, !fixes.isEmpty {
                    Button(selected.count == 1 ? "Fix 1 Skill" : "Fix \(selected.count) Skills") { Task { await apply() } }
                        .buttonStyle(AtlasButtonStyle(prominent: true))
                        .keyboardShortcut(.defaultAction)
                        .disabled(selected.isEmpty || working)
                }
            }
        }
    }

    // MARK: Work

    private func plan() async {
        guard fixes == nil, let catalog = model.catalog else {
            if model.catalog == nil { fixes = [] }
            return
        }
        let library = model.library
        let items = request.items
        // Planning copies and re-checks each package, so it runs off the main thread.
        let planned = await Task.detached(priority: .userInitiated) {
            library.healthFixes(for: items, catalog: catalog)
        }.value
        fixes = planned
        selected = Set(planned.map(\.id))
    }

    private func apply() async {
        guard let fixes else { return }
        working = true
        let chosen = fixes.filter { selected.contains($0.id) }
        affected = model.agents(reading: chosen.map(\.folder))
        let result = await model.library.applyHealthFixes(chosen)
        outcome = result
        working = false
        await model.reload()
    }

    private func undo(_ outcome: HealthFixOutcome) async {
        working = true
        var problems: [String] = []
        for applied in outcome.applied.reversed() {
            do { try await model.library.undoHealthFix(applied) } catch { problems.append("\(applied.fix.skillName): \(error.localizedDescription)") }
        }
        undoError = problems.isEmpty ? nil : problems.joined(separator: "\n")
        undone = problems.isEmpty
        working = false
        await model.reload()
    }
}

/// One skill's planned changes, with the text diff a click away.
private struct HealthFixRow: View {
    let fix: HealthFix
    @Binding var isSelected: Bool
    let selectable: Bool
    @State private var showsDiff = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if selectable {
                Toggle(isOn: $isSelected) { heading }.toggleStyle(.checkbox)
            } else {
                heading
            }
            VStack(alignment: .leading, spacing: 3) {
                ForEach(fix.changes, id: \.self) { change in
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text("•").foregroundStyle(AtlasColor.muted)
                        Text(atlasMessage: change).fixedSize(horizontal: false, vertical: true)
                    }
                    .font(AtlasFont.caption)
                }
            }
            .padding(.leading, selectable ? 20 : 0)
            if !rewrites.isEmpty {
                DisclosureGroup(isExpanded: $showsDiff) {
                    VStack(alignment: .leading, spacing: AtlasSpace.s) {
                        ForEach(rewrites, id: \.path) { rewrite in
                            if rewrites.count > 1 { Text(rewrite.path).font(AtlasFont.mono).foregroundStyle(AtlasColor.muted) }
                            InstructionDiff(base: rewrite.before, other: rewrite.after, baseLabel: "Now", otherLabel: "After the fix")
                        }
                    }
                    .padding(.top, AtlasSpace.xs)
                } label: {
                    Text("Show Changes").font(AtlasFont.caption).foregroundStyle(AtlasColor.muted)
                }
                .padding(.leading, selectable ? 20 : 0)
            }
        }
        .padding(.horizontal, AtlasSpace.m)
        .padding(.vertical, 10)
    }

    private var heading: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(fix.skillName).font(AtlasFont.label)
            Text((fix.folder.path as NSString).abbreviatingWithTildeInPath)
                .font(AtlasFont.mono).foregroundStyle(AtlasColor.muted)
                .lineLimit(1).truncationMode(.middle)
        }
    }

    private var rewrites: [(path: String, before: String, after: String)] {
        fix.operations.compactMap {
            if case .rewrite(let path, let before, let after) = $0 { (path, before, after) } else { nil }
        }
    }
}
