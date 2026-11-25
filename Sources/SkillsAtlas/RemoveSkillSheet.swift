import AtlasCore
import SwiftUI

struct RemoveSkillSheet: View {
    @Environment(\.dismiss) private var dismiss
    let request: RemovalRequest
    let model: LibraryModel
    @State private var copies: [SkillLocation]
    @State private var selected: Set<String>
    @State private var failures: [SkillRemovalFailure] = []
    @State private var removing = false

    init(request: RemovalRequest, model: LibraryModel) {
        self.request = request
        self.model = model
        let copies = request.skill.locations.filter(\.canRemove)
        _copies = State(initialValue: copies)
        _selected = State(initialValue: Set([request.location?.id ?? (copies.count == 1 ? copies.first?.id : nil)].compactMap { $0 }))
    }

    private var chosenCopies: [SkillLocation] {
        copies.filter { selected.contains($0.id) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Move Skill Copies to Trash")
                    .atlasHeading()
                    .accessibilityAddTraits(.isHeader)
                Text(request.skill.manifest.name)
                    .foregroundStyle(AtlasColor.muted)
                    .copyable(request.skill.manifest.name)
            }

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

            AtlasCard {
                ViewThatFits(in: .vertical) {
                    choices.fixedSize(horizontal: false, vertical: true)
                    ScrollView { choices }
                }
                .frame(maxHeight: 248)
            }
            .disabled(removing)

            VStack(alignment: .leading, spacing: AtlasSpace.xs) {
                if chosenCopies.contains(where: \.isICloudCopy) {
                    Label("Shared copies stay in iCloud and on your other Macs.", systemImage: "icloud")
                }
                if chosenCopies.contains(where: { $0.removalKind == .folder }),
                   request.skill.locations.contains(where: \.linked) {
                    Text("Links to a removed folder stop working.")
                }
            }
            .font(AtlasFont.caption)
            .foregroundStyle(AtlasColor.muted)

            AtlasDivider()
            HStack {
                if removing {
                    ProgressView("Moving to Trash…").controlSize(.small)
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
                Toggle(isOn: Binding(
                    get: { selected.contains(copy.id) },
                    set: { isSelected in
                        if isSelected { selected.insert(copy.id) }
                        else { selected.remove(copy.id) }
                    }
                )) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(copyTitle(copy)).font(AtlasFont.label)
                        let path = (copy.folder.path as NSString).abbreviatingWithTildeInPath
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
                .toggleStyle(.checkbox)
                .padding(.horizontal, AtlasSpace.m)
                .padding(.vertical, 10)
                .background(selected.contains(copy.id) ? AtlasColor.fill : AtlasColor.canvas)

                if copy.id != copies.last?.id { AtlasDivider().padding(.horizontal, AtlasSpace.m) }
            }
        }
    }

    private func copyTitle(_ copy: SkillLocation) -> String {
        let scope = copy.removalKind == .link ? "\(copy.scope.rawValue) Link" : copy.scope.rawValue
        return "\(scope) · \(copy.agents.map(\.name).joined(separator: ", "))"
    }

    private func remove(_ targets: [SkillLocation]) async {
        failures = await model.remove(targets)
        let succeeded = Set(targets.map(\.id)).subtracting(failures.map(\.id))
        copies.removeAll { succeeded.contains($0.id) }
        selected.subtract(succeeded)
        removing = false
        if failures.isEmpty { dismiss() }
    }
}
