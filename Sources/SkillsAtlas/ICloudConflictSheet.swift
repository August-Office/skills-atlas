import AtlasCore
import SwiftUI

/// Settles skills that changed on this Mac and in iCloud since they last synced: pick one, compare
/// it with the other side, and keep one. The version not kept goes to Earlier Versions.
struct ICloudConflictSheet: View {
    @Environment(\.dismiss) private var dismiss
    let model: LibraryModel
    @State private var selectedID: String?
    @State private var difference: PackageDifference?
    @State private var loadError: String?
    @State private var working = false
    @State private var resolveError: String?

    private var conflicts: [ICloudConflict] { model.iCloudConflicts }
    private var selected: ICloudConflict? { conflicts.first { $0.id == selectedID } ?? conflicts.first }

    var body: some View {
        VStack(alignment: .leading, spacing: AtlasSpace.l) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Resolve iCloud Conflicts").atlasHeading().accessibilityAddTraits(.isHeader)
                Text("These skills changed on this Mac and on another Mac since they last synced, so Atlas kept both. Compare them and keep one. The other is saved in Earlier Versions on this Mac.")
                    .font(AtlasFont.caption)
                    .foregroundStyle(AtlasColor.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if let selected {
                if conflicts.count > 1 { conflictList }
                detail(selected)
            } else {
                Label("Every conflict is resolved.", systemImage: "checkmark.circle")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }

            if let resolveError {
                Label(resolveError, systemImage: "exclamationmark.triangle")
                    .font(AtlasFont.caption)
                    .fixedSize(horizontal: false, vertical: true)
                    .copyable(resolveError)
            }
            AtlasDivider()
            HStack(spacing: AtlasSpace.s) {
                if working { AtlasProgress("Updating") }
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                if let selected {
                    Button("Keep iCloud’s") { resolve(selected, keep: .iCloud) }
                        .help("Install the iCloud copy on this Mac. This Mac’s copy is saved in Earlier Versions.")
                    Button("Keep This Mac’s") { resolve(selected, keep: .thisMac) }
                        .help("Upload this Mac’s copy to iCloud. The iCloud copy is saved in Earlier Versions.")
                }
            }
            .buttonStyle(AtlasButtonStyle())
            .disabled(working)
        }
        .font(AtlasFont.body)
        .foregroundStyle(AtlasColor.ink)
        .padding(AtlasSpace.sheet)
        .frame(width: 820, height: 620)
        .background(AtlasColor.canvas)
        .task(id: selected?.id) { await loadDifference() }
    }

    private var conflictList: some View {
        AtlasCard(fill: AtlasColor.inset) {
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(conflicts) { conflict in
                        Button { selectedID = conflict.id } label: {
                            HStack {
                                Text(conflict.name).font(AtlasFont.rowTitle).lineLimit(1)
                                Spacer(minLength: AtlasSpace.s)
                                Text(abbreviatedPath(conflict.path))
                                    .font(AtlasFont.caption)
                                    .foregroundStyle(AtlasColor.muted)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(AtlasRowButtonStyle())
                        .background(conflict.id == selected?.id ? AtlasColor.selected : .clear,
                                    in: RoundedRectangle(cornerRadius: AtlasRadius.row, style: .continuous))
                        .accessibilityAddTraits(conflict.id == selected?.id ? .isSelected : [])
                    }
                }
                .padding(AtlasSpace.s)
            }
        }
        .frame(maxHeight: 132)
    }

    private func detail(_ conflict: ICloudConflict) -> some View {
        VStack(alignment: .leading, spacing: AtlasSpace.m) {
            VStack(alignment: .leading, spacing: 2) {
                Text(conflict.name).font(AtlasFont.section)
                Text(origin(conflict))
                    .font(AtlasFont.caption)
                    .foregroundStyle(AtlasColor.muted)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Group {
                if let difference {
                    PackageDifferenceView(difference: difference, oldLabel: "This Mac", newLabel: "iCloud")
                } else if let loadError {
                    Label(loadError, systemImage: "exclamationmark.triangle")
                        .foregroundStyle(AtlasColor.muted)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    AtlasProgress("Comparing the two copies")
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }

    /// "~/.agents/skills/pdf · iCloud copy changed on MacBook Air, yesterday".
    private func origin(_ conflict: ICloudConflict) -> String {
        let path = abbreviatedPath(conflict.path)
        let when = conflict.changedAt.map { AtlasClock.relative($0) }
        let change = switch (conflict.changedBy, when) {
        case let (mac?, when?): "iCloud copy changed on \(mac), \(when)"
        case let (mac?, nil): "iCloud copy changed on \(mac)"
        case let (nil, when?): "iCloud copy changed \(when)"
        case (nil, nil): nil as String?
        }
        return [path, change].compactMap { $0 }.joined(separator: " · ")
    }

    private func loadDifference() async {
        difference = nil
        loadError = nil
        guard let conflict = selected else { return }
        do {
            difference = try await model.compareICloudConflict(conflict)
        } catch {
            loadError = error.localizedDescription
        }
    }

    private func resolve(_ conflict: ICloudConflict, keep choice: ICloudConflictChoice) {
        working = true
        resolveError = nil
        Task {
            resolveError = await model.resolveICloudConflict(conflict, keep: choice)
            working = false
            guard resolveError == nil else { return }
            selectedID = nil
            if model.iCloudConflicts.isEmpty { dismiss() }
        }
    }
}

extension ICloudConflict {
    /// The wording everywhere that offers Resolve…: Home, Health and the iCloud popover.
    static func headline(count: Int) -> String {
        count == 1 ? "1 skill changed here and on another Mac" : "\(count) skills changed here and on another Mac"
    }

    static func explanation(count: Int) -> String {
        "Atlas kept both copies and stopped syncing \(count == 1 ? "it" : "them") until you choose one."
    }

    static let resolveHelp = "Compare this Mac’s copy with iCloud’s and keep one"
}
