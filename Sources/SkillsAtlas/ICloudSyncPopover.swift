import AtlasCore
import SwiftUI

/// The toolbar's iCloud Sync popover: a short summary of where sync stands, with a row for each
/// thing that needs the person and the long lists folded away. Choosing what syncs happens in
/// `ICloudSkillsSheet`.
struct ICloudSyncPopover: View {
    @Environment(\.dismiss) private var dismiss
    let model: LibraryModel
    @State private var showProblems = false
    @State private var showRemoved = false

    var body: some View {
        VStack(alignment: .leading, spacing: AtlasSpace.m) {
            HStack(spacing: AtlasSpace.s) {
                Image(systemName: headerIcon)
                    .foregroundStyle(needsAttention ? AtlasColor.warning : AtlasColor.ink)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 1) {
                    Text("iCloud Sync").font(AtlasFont.section).accessibilityAddTraits(.isHeader)
                    Text(statusLine)
                        .font(AtlasFont.caption)
                        .foregroundStyle(AtlasColor.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            if !model.iCloudEnabled {
                Text("Keep the same personal skills on every Mac signed in to your Apple Account. You choose which skills sync.")
                    .foregroundStyle(AtlasColor.muted)
                    .fixedSize(horizontal: false, vertical: true)
            } else if let error = model.iCloudError {
                Label(error, systemImage: "exclamationmark.triangle")
                    .font(AtlasFont.caption)
                    .fixedSize(horizontal: false, vertical: true)
                    .copyable(error)
            } else if let report = model.iCloudReport {
                details(report)
            }

            AtlasDivider()
            HStack {
                if model.iCloudEnabled {
                    Button("Turn Off") { Task { await model.disableICloud() } }
                        .help("Stop syncing. Skills already on this Mac stay where they are.")
                    Spacer()
                    Button("Choose Skills…") {
                        dismiss()
                        model.choosingICloudSkills = true
                    }
                    .buttonStyle(AtlasButtonStyle(prominent: true))
                    .disabled(model.presentsSheet)
                    .help("Choose which skills sync, and whether new skills sync automatically")
                } else {
                    Spacer()
                    Button("Turn On…") {
                        dismiss()
                        Task { await model.turnOnICloud() }
                    }
                    .buttonStyle(AtlasButtonStyle(prominent: true))
                    .help("Turn on iCloud sync, then choose which skills sync")
                }
            }
            .buttonStyle(AtlasButtonStyle())
            .disabled(model.iCloudSyncing)
        }
        .font(AtlasFont.body)
        .foregroundStyle(AtlasColor.ink)
        .padding(AtlasSpace.l)
        .frame(width: 340)
        .background(AtlasColor.canvas)
    }

    // MARK: Summary

    private var problems: [String] { (model.iCloudReport?.issues ?? []) + model.iCloudSkipped }

    private var needsAttention: Bool {
        model.iCloudError != nil || !problems.isEmpty || !model.iCloudConflicts.isEmpty
    }

    private var headerIcon: String {
        guard model.iCloudEnabled else { return "icloud.slash" }
        if needsAttention { return "exclamationmark.icloud" }
        return model.iCloudSyncing ? "arrow.triangle.2.circlepath.icloud" : "checkmark.icloud"
    }

    /// One line: what syncs and whether anything is still moving.
    private var statusLine: String {
        guard model.iCloudEnabled else { return "Off" }
        if model.iCloudError != nil { return "Couldn’t sync" }
        guard let report = model.iCloudReport else { return "Checking iCloud Drive…" }
        let count = "\(report.count) \(report.count == 1 ? "skill" : "skills") synced"
        let states = report.states.values
        let uploading = states.filter { $0 == .uploading }.count
        let moving = [
            uploading > 0 ? "\(uploading) uploading" : nil,
            report.downloading > 0 ? "\(report.downloading) downloading" : nil,
        ].compactMap { $0 }
        if !moving.isEmpty { return ([count] + moving).joined(separator: " · ") }
        if model.iCloudSyncing { return count + " · Syncing…" }
        return count + (needsAttention ? "" : " · Up to date")
    }

    @ViewBuilder
    private func details(_ report: ICloudSyncReport) -> some View {
        if !report.conflicts.isEmpty {
            actionRow(
                title: report.conflicts.count == 1 ? "1 skill changed here and on another Mac"
                                                   : "\(report.conflicts.count) skills changed here and on another Mac",
                detail: "Atlas kept both. Choose which to keep.", action: "Resolve…"
            ) {
                dismiss()
                model.resolvingICloudConflicts = true
            }
            .disabled(model.presentsSheet)
        }
        if !model.iCloudRemovedElsewhere.isEmpty {
            actionRow(
                title: "Removed on another Mac",
                detail: "\(model.iCloudRemovedElsewhere.joined(separator: ", ")) \(model.iCloudRemovedElsewhere.count == 1 ? "is" : "are") in the Trash on this Mac too.",
                action: "OK", perform: model.dismissICloudRemovedElsewhere
            )
        }
        if !problems.isEmpty {
            DisclosureGroup(isExpanded: $showProblems) {
                list(problems, id: \.self) { issue in
                    Text(issue)
                        .font(AtlasFont.caption)
                        .fixedSize(horizontal: false, vertical: true)
                        .copyable(issue)
                }
            } label: {
                Label(problems.count == 1 ? "1 skill needs attention" : "\(problems.count) skills need attention",
                      systemImage: "exclamationmark.triangle")
                    .font(AtlasFont.label)
            }
        }
        if !report.removedCopies.isEmpty {
            DisclosureGroup(isExpanded: $showRemoved) {
                list(report.removedCopies, id: \.id) { copy in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(copy.name).lineLimit(1)
                            Text((copy.path as NSString).abbreviatingWithTildeInPath)
                                .font(AtlasFont.caption)
                                .foregroundStyle(AtlasColor.muted)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                        Spacer()
                        Button("Restore") { Task { await model.updateICloud(.restore(copy)) } }
                            .buttonStyle(AtlasButtonStyle())
                            .accessibilityLabel("Restore \(copy.name)")
                    }
                }
            } label: {
                Label("\(report.removedCopies.count) removed from this Mac", systemImage: "trash")
                    .font(AtlasFont.label)
            }
            .help("Skills removed here that still sync between your other Macs. Restore puts one back.")
        }
    }

    private func actionRow(title: String, detail: String, action: String, perform: @escaping () -> Void) -> some View {
        HStack(alignment: .center, spacing: AtlasSpace.m) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(AtlasFont.label)
                Text(detail)
                    .font(AtlasFont.caption)
                    .foregroundStyle(AtlasColor.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: AtlasSpace.s)
            Button(action, action: perform)
                .buttonStyle(AtlasButtonStyle())
                .fixedSize()
        }
    }

    private func list<Item, ID: Hashable, Row: View>(_ items: [Item], id: KeyPath<Item, ID>,
                                                     @ViewBuilder row: @escaping (Item) -> Row) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: AtlasSpace.s) {
                ForEach(items, id: id) { row($0) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, AtlasSpace.xs)
        }
        .frame(maxHeight: min(180, CGFloat(items.count) * 44))
    }
}
