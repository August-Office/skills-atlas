import AtlasCore
import SwiftUI

struct UnusedSkillsReviewSheet: View {
    @Environment(\.dismiss) private var dismiss
    let summary: UnusedSkillsSummary
    let model: LibraryModel
    @State private var selected: Set<String>
    @State private var removing = false
    @State private var failures: [SkillRemovalFailure] = []

    init(summary: UnusedSkillsSummary, model: LibraryModel) {
        self.summary = summary
        self.model = model
        _selected = State(initialValue: Set(summary.suggestions.map(\.id)))
    }

    /// The chosen copies plus the links that lead to them, so a skill installed once and linked
    /// for several agents really leaves, instead of moving into one of its links.
    private var locations: [SkillLocation] {
        model.skills.filter { selected.contains($0.id) }.flatMap { skill in
            let ids = summary.suggestions.first { $0.id == skill.id }?.locationIDs ?? []
            let copies = skill.locations.filter { ids.contains($0.id) && $0.canRemove }
            let folders = Set(copies.map { $0.resolvedFolder.standardizedFileURL.path })
            let links = skill.locations.filter {
                $0.linked && $0.scope == .personal && $0.canRemove && folders.contains($0.resolvedFolder.standardizedFileURL.path)
            }
            return copies + links
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: AtlasSpace.l) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Review Unused Skills").atlasHeading().accessibilityAddTraits(.isHeader)
                Text(summary.explanation).foregroundStyle(AtlasColor.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            AtlasCard {
                ScrollView {
                    VStack(alignment: .leading, spacing: AtlasSpace.s) {
                        ForEach(summary.suggestions) { suggestion in
                            Toggle(isOn: Binding(
                                get: { selected.contains(suggestion.id) },
                                set: { if $0 { selected.insert(suggestion.id) } else { selected.remove(suggestion.id) } }
                            )) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(suggestion.name).font(AtlasFont.rowTitle)
                                    Text(lastUsed(suggestion)).font(AtlasFont.caption).foregroundStyle(AtlasColor.muted)
                                }
                            }
                            .toggleStyle(.checkbox)
                        }
                    }
                    .padding(AtlasSpace.m)
                }
                .frame(maxHeight: 300)
            }
            if !failures.isEmpty {
                ForEach(failures) { failure in
                    Text(failure.message).font(AtlasFont.caption).foregroundStyle(AtlasColor.warning)
                }
            }
            AtlasDivider()
            HStack {
                if removing { AtlasProgress("Moving to Trash…") }
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .buttonStyle(AtlasButtonStyle())
                    .keyboardShortcut(.cancelAction)
                    .disabled(removing)
                Button("Move to Trash") { Task { await remove() } }
                    .buttonStyle(AtlasButtonStyle(prominent: true))
                    .keyboardShortcut(.defaultAction)
                    .disabled(removing || locations.isEmpty)
            }
        }
        .font(AtlasFont.body)
        .foregroundStyle(AtlasColor.ink)
        .padding(AtlasSpace.sheet)
        .frame(width: 560)
        .background(AtlasColor.canvas)
        .interactiveDismissDisabled(removing)
    }

    private func lastUsed(_ suggestion: UnusedSkillSuggestion) -> String {
        if let last = suggestion.lastUsed {
            return "Last used \(last.formatted(date: .abbreviated, time: .omitted))"
        }
        return ActivitySummary.noObservedUsageLabel
    }

    private func remove() async {
        removing = true
        failures = await model.remove(locations)
        removing = false
        if failures.isEmpty { dismiss() }
    }
}