import AtlasCore
import SwiftUI

/// The list of skills to sync: one checkbox per personal skill, and whether skills added later sync
/// on their own. Nothing changes until Save.
struct ICloudSkillsSheet: View {
    @Environment(\.dismiss) private var dismiss
    let model: LibraryModel
    @State private var choices: [ICloudSyncChoice] = []
    @State private var checked: Set<String> = []
    @State private var syncNewSkills = false
    @State private var loaded = false
    @State private var query = ""
    @FocusState private var searchFocused: Bool
    @State private var saving = false
    @State private var failures: [String] = []

    private var visible: [ICloudSyncChoice] {
        let text = query.trimmingCharacters(in: .whitespaces).lowercased()
        return text.isEmpty ? choices : choices.filter { $0.name.contains(text) }
    }

    private var toAdd: [ICloudSyncChoice] { choices.filter { checked.contains($0.name) && !$0.isSynced } }
    private var toStop: [ICloudSyncChoice] { choices.filter { !checked.contains($0.name) && $0.isSynced } }

    var body: some View {
        // Filtered once per render: the rows, the divider check and Check All all read it.
        let visible = self.visible
        let lastID = visible.last?.id
        let allChecked = visible.allSatisfy { checked.contains($0.name) }
        VStack(alignment: .leading, spacing: AtlasSpace.l) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Choose Skills to Sync").atlasHeading().accessibilityAddTraits(.isHeader)
                Text("Checked skills sync with your other Macs signed in to the same Apple Account.")
                    .font(AtlasFont.caption)
                    .foregroundStyle(AtlasColor.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Toggle(isOn: $syncNewSkills) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Sync new skills automatically").font(AtlasFont.label)
                    Text("When this is on, Atlas syncs new skills you add directly to a personal skills folder. Atlas skips skills you leave unchecked here.")
                        .font(AtlasFont.caption)
                        .foregroundStyle(AtlasColor.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .toggleStyle(.switch)
            .controlSize(.small)

            HStack(spacing: AtlasSpace.s) {
                AtlasSearchField(prompt: "Filter skills", accessibilityTitle: "Filter skills", text: $query, focus: $searchFocused)
                Button(allChecked ? "Uncheck All" : "Check All") {
                    let names = Set(visible.map(\.name))
                    if allChecked { checked.subtract(names) } else { checked.formUnion(names) }
                }
                .buttonStyle(AtlasButtonStyle())
                .fixedSize()
                .disabled(visible.isEmpty)
            }

            AtlasCard {
                if !loaded {
                    AtlasProgress("Reading your skills").frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if visible.isEmpty {
                    Text(choices.isEmpty ? "No personal skills on this Mac." : "No skills match.")
                        .foregroundStyle(AtlasColor.muted)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 0) {
                            ForEach(visible) { choice in
                                row(choice)
                                if choice.id != lastID { AtlasDivider().padding(.horizontal, AtlasSpace.m) }
                            }
                        }
                    }
                }
            }
            .frame(maxHeight: .infinity)

            VStack(alignment: .leading, spacing: AtlasSpace.xs) {
                Text(changeSummary).font(AtlasFont.caption).foregroundStyle(AtlasColor.muted)
                if !toStop.isEmpty {
                    Label("Unchecking a synced skill removes it from iCloud. Each Mac keeps the copy it has.", systemImage: "icloud.slash")
                        .font(AtlasFont.caption)
                        .foregroundStyle(AtlasColor.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
                ForEach(failures, id: \.self) { failure in
                    Label(failure, systemImage: "exclamationmark.triangle")
                        .font(AtlasFont.caption)
                        .fixedSize(horizontal: false, vertical: true)
                        .copyable(failure)
                }
            }

            AtlasDivider()
            HStack {
                if saving { AtlasProgress("Updating iCloud") }
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Save") { save() }
                    .buttonStyle(AtlasButtonStyle(prominent: true))
                    .keyboardShortcut(.defaultAction)
                    .disabled(!loaded)
            }
            .buttonStyle(AtlasButtonStyle())
            .disabled(saving)
        }
        .font(AtlasFont.body)
        .foregroundStyle(AtlasColor.ink)
        .padding(AtlasSpace.sheet)
        .frame(width: 600, height: 640)
        .background(AtlasColor.canvas)
        .interactiveDismissDisabled(saving)
        .task { await load() }
    }

    private func row(_ choice: ICloudSyncChoice) -> some View {
        Toggle(isOn: Binding(
            get: { checked.contains(choice.name) },
            set: { if $0 { checked.insert(choice.name) } else { checked.remove(choice.name) } }
        )) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: AtlasSpace.s) {
                    Text(choice.name).font(AtlasFont.rowTitle).lineLimit(1)
                    Spacer(minLength: AtlasSpace.s)
                    Text(status(choice))
                        .font(AtlasFont.caption)
                        .foregroundStyle(statusAttention(choice) ? AtlasColor.warning : AtlasColor.muted)
                        .fixedSize()
                }
                Text(abbreviatedPath(choice.location.folder))
                    .font(AtlasFont.caption)
                    .foregroundStyle(AtlasColor.muted)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(choice.location.folder.path)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .toggleStyle(.checkbox)
        .padding(.horizontal, AtlasSpace.m)
        .padding(.vertical, AtlasSpace.s)
        .disabled(saving)
    }

    private func status(_ choice: ICloudSyncChoice) -> String {
        if choice.isSynced { return (model.iCloudStates[choice.name] ?? .synced).title }
        if choice.isNested { return "Inside another skill folder" }
        if choice.isStopped { return "Left out" }
        return "Not synced"
    }

    private func statusAttention(_ choice: ICloudSyncChoice) -> Bool {
        choice.isSynced && model.iCloudStates[choice.name]?.needsAttention == true
    }

    private var changeSummary: String {
        let parts = [
            toAdd.isEmpty ? nil : "\(toAdd.count) to share",
            toStop.isEmpty ? nil : "\(toStop.count) to stop syncing",
        ].compactMap { $0 }
        let synced = choices.filter { checked.contains($0.name) }.count
        return parts.isEmpty ? "\(synced) of \(choices.count) skills checked" : parts.joined(separator: " · ")
    }

    private func load() async {
        choices = await model.iCloudChoices()
        let first = !choices.contains(where: \.isSynced)
        // The first time, everything a Mac usually shares starts checked, so turning sync on and
        // saving behaves like before. Later, the list shows what syncs now.
        checked = Set(choices.filter { first ? !$0.isNested && !$0.isStopped : $0.isSynced }.map(\.name))
        syncNewSkills = first ? true : model.iCloudSyncsEverything
        loaded = true
    }

    private func save() {
        saving = true
        failures = []
        let add = toAdd.map(\.location)
        let stop = toStop.map(\.name)
        // Left unchecked and not synced: kept out of automatic sharing.
        let exclude = choices.filter { !checked.contains($0.name) && !$0.isSynced && !$0.isStopped }.map(\.name)
        Task {
            failures = await model.applyICloudChoices(add: add, stop: stop, exclude: exclude, syncNewSkills: syncNewSkills)
            saving = false
            if failures.isEmpty { dismiss() }
        }
    }
}

extension ICloudSkillState {
    /// How the library list, the inspector and the chooser name the state.
    var title: String {
        switch self {
        case .synced: "Synced"
        case .uploading: "Uploading"
        case .downloading: "Downloading"
        case .conflict: "Conflict"
        case .removedHere: "Removed from This Mac"
        case .needsAttention: "Needs Attention"
        }
    }

    var icon: String {
        switch self {
        case .synced, .removedHere: "icloud"
        case .uploading: "icloud.and.arrow.up"
        case .downloading: "icloud.and.arrow.down"
        case .conflict, .needsAttention: "exclamationmark.icloud"
        }
    }

    var needsAttention: Bool { self == .conflict || self == .needsAttention }
}
