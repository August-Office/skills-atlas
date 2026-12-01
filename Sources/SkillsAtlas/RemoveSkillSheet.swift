import AtlasCore
import SwiftUI

struct RemoveSkillSheet: View {
    @Environment(\.dismiss) private var dismiss
    let request: RemovalRequest
    let model: LibraryModel
    private let onlyRequestedCopy: Bool
    @State private var copies: [SkillLocation]
    @State private var selected: Set<String>
    @State private var failures: [SkillRemovalFailure] = []
    @State private var removing = false
    /// For a synced copy: also take it out of iCloud and off the other Macs.
    @State private var everyMac = false
    /// Set when the copies went to the Trash while their agents are running, so the sheet stays to say so.
    @State private var finished: (agents: Set<Agent>, running: [RunningAgent])?

    init(request: RemovalRequest, model: LibraryModel, onlyRequestedCopy: Bool = false) {
        self.request = request
        self.model = model
        self.onlyRequestedCopy = onlyRequestedCopy
        let copies = request.skill.locations.filter { $0.canRemove && (!onlyRequestedCopy || $0.id == request.location?.id) }
        _copies = State(initialValue: copies)
        let selectedCopy = copies.first { $0.id == request.location?.id } ?? (request.location == nil && copies.count == 1 ? copies.first : nil)
        _selected = State(initialValue: Set([selectedCopy?.id].compactMap { $0 }))
    }

    private var chosenCopies: [SkillLocation] {
        copies.filter { selected.contains($0.id) }
    }

    /// Links that lead to a chosen real copy but aren't chosen themselves. Atlas hands the copy to one
    /// of them rather than break them; see `Library.moveToTrash(_:among:)`.
    private var strandedLinks: [SkillLocation] {
        var seen = Set<String>()
        return chosenCopies.flatMap { $0.linksLeftBehind(removing: selected, among: request.skill.locations) }
            .filter { seen.insert($0.id).inserted }
    }

    var body: some View {
        if let finished {
            VStack(alignment: .leading, spacing: 16) {
                Text("Moved to Trash").atlasHeading().accessibilityAddTraits(.isHeader)
                RestartReminder(agents: finished.agents, model: model, known: finished.running)
                AtlasDivider()
                HStack {
                    Spacer()
                    Button("Done") { dismiss() }
                        .buttonStyle(AtlasButtonStyle(prominent: true))
                        .keyboardShortcut(.defaultAction)
                }
            }
            .font(AtlasFont.body)
            .foregroundStyle(AtlasColor.ink)
            .tint(AtlasColor.ink)
            .padding(AtlasSpace.sheet)
            .frame(width: 530)
            .background(AtlasColor.canvas)
        } else {
            form
        }
    }

    private var form: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text(onlyRequestedCopy ? "Move Skill Copy to Trash" : "Move Skill Copies to Trash")
                    .atlasHeading()
                    .accessibilityAddTraits(.isHeader)
                Text(request.skill.manifest.name)
                    .foregroundStyle(AtlasColor.muted)
                    .copyable(request.skill.manifest.name)
            }

            if onlyRequestedCopy {
                Text("Remove this copy from this Mac.")
            } else {
                Text("Choose which copies to remove from this Mac.")
                HStack {
                    Text("\(selected.count) of \(copies.count) selected")
                        .font(AtlasFont.caption)
                        .foregroundStyle(AtlasColor.muted)
                    Spacer()
                    if copies.count > 1 {
                        Button(selected.count == copies.count ? "Clear Selection" : "Select All") {
                            selected = selected.count == copies.count ? [] : Set(copies.map(\.id))
                        }
                        .buttonStyle(AtlasButtonStyle())
                        .disabled(removing)
                    }
                }
            }

            AtlasCard {
                ViewThatFits(in: .vertical) {
                    choices.fixedSize(horizontal: false, vertical: true)
                    ScrollView { choices }
                }
                .frame(maxHeight: 248)
            }
            .disabled(removing)

            VStack(alignment: .leading, spacing: AtlasSpace.xs) {
                if chosenCopies.contains(where: \.isICloudManaged) {
                    ICloudRemovalChoice(everyMac: $everyMac, count: 1).disabled(removing)
                } else if chosenCopies.contains(where: \.isICloudCopy) {
                    Label("Shared copies stay in iCloud and on your other Macs.", systemImage: "icloud")
                }
                let stranded = strandedLinks
                if !stranded.isEmpty {
                    Label(Library.linksLeftBehindMessage(stranded), systemImage: "link")
                        .fixedSize(horizontal: false, vertical: true)
                    let selectable = stranded.filter { link in copies.contains { $0.id == link.id } }
                    if !selectable.isEmpty {
                        Button(selectable.count == 1 ? "Select the Link Too" : "Select the Links Too") {
                            selected.formUnion(selectable.map(\.id))
                        }
                        .buttonStyle(AtlasButtonStyle())
                        .disabled(removing)
                    }
                } else if chosenCopies.contains(where: { $0.removalKind == .folder }),
                          request.skill.locations.contains(where: \.linked) {
                    Text("Links to a removed folder stop working.")
                }
            }
            .font(AtlasFont.caption)
            .foregroundStyle(AtlasColor.muted)

            AtlasDivider()
            HStack {
                if removing {
                    AtlasProgress("Moving to Trash…")
                }
                Spacer()
                Button(failures.isEmpty ? "Cancel" : "Close", role: .cancel) { dismiss() }
                    .buttonStyle(AtlasButtonStyle())
                    .keyboardShortcut(.cancelAction)
                    .disabled(removing)
                Button("Move to Trash", role: .destructive) {
                    let copies = chosenCopies
                    removing = true
                    Task { await remove(copies) }
                }
                .buttonStyle(AtlasButtonStyle(prominent: true))
                .disabled(selected.isEmpty || removing)
            }
        }
        .font(AtlasFont.body)
        .foregroundStyle(AtlasColor.ink)
        .tint(AtlasColor.ink)
        .padding(AtlasSpace.sheet)
        .frame(width: 530)
        .background(AtlasColor.canvas)
        .interactiveDismissDisabled(removing)
    }

    private var choices: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(copies) { copy in
                Group {
                    if onlyRequestedCopy {
                        copyDetails(copy)
                    } else {
                        Toggle(isOn: Binding(
                            get: { selected.contains(copy.id) },
                            set: { isSelected in
                                if isSelected { selected.insert(copy.id) }
                                else { selected.remove(copy.id) }
                            }
                        )) {
                            copyDetails(copy)
                        }
                        .toggleStyle(.checkbox)
                    }
                }
                .padding(.horizontal, AtlasSpace.m)
                .padding(.vertical, 10)
                .background(selected.contains(copy.id) ? AtlasColor.fill : AtlasColor.canvas)

                if copy.id != copies.last?.id { AtlasDivider().padding(.horizontal, AtlasSpace.m) }
            }
        }
    }

    private func copyDetails(_ copy: SkillLocation) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(copyTitle(copy)).font(AtlasFont.label)
            let path = abbreviatedPath(copy.folder)
            Text(path)
                .font(AtlasFont.mono)
                .foregroundStyle(AtlasColor.muted)
                .lineLimit(1)
                .truncationMode(.middle)
                .help(path)
            if let failure = failures.first(where: { $0.id == copy.id }) {
                Label(failure.message, systemImage: "exclamationmark.triangle")
                    .font(AtlasFont.caption)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func copyTitle(_ copy: SkillLocation) -> String {
        let scope = copy.removalKind == .link ? "\(copy.scope.rawValue) Link" : copy.scope.rawValue
        return "\(scope) · \(copy.agents.map(\.name).joined(separator: ", "))"
    }

    private func remove(_ targets: [SkillLocation]) async {
        let agents = Set(targets.flatMap(\.agents))
        failures = await model.remove(targets, everyMac: everyMac)
        let succeeded = Set(targets.map(\.id)).subtracting(failures.map(\.id))
        copies.removeAll { succeeded.contains($0.id) }
        selected.subtract(succeeded)
        guard failures.isEmpty else { removing = false; return }
        let running = await model.runningAgents(affecting: agents)
        removing = false
        if running.isEmpty { dismiss() } else { finished = (agents, running) }
    }
}

/// For removing synced copies: from this Mac only, or from every Mac. Both Remove sheets use it.
struct ICloudRemovalChoice: View {
    @Binding var everyMac: Bool
    /// How many of the chosen copies sync, for the wording.
    let count: Int

    var body: some View {
        VStack(alignment: .leading, spacing: AtlasSpace.xs) {
            Picker(count == 1 ? "Synced copy" : "Synced copies", selection: $everyMac) {
                Text("Remove from this Mac only").tag(false)
                Text("Remove from every Mac").tag(true)
            }
            .pickerStyle(.radioGroup)
            .labelsHidden()
            Text(everyMac
                 ? "Atlas removes \(count == 1 ? "this skill" : "these skills") from iCloud. At the next sync, your other Macs keep copies with local changes and move matching copies to the Trash."
                 : "Your other Macs keep \(count == 1 ? "it" : "them"). Bring \(count == 1 ? "it" : "them") back here from iCloud Sync → Removed from This Mac.")
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
