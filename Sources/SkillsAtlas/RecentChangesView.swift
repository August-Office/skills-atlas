import AtlasCore
import SwiftUI

struct RecentChangesView: View {
    let model: LibraryModel
    @State private var workingID: UUID?
    @State private var error: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: AtlasSpace.xl) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("History").atlasTitle().accessibilityAddTraits(.isHeader)
                    Text("What Atlas changed on this Mac. Undo puts folders back when nothing else changed them.")
                        .font(AtlasFont.body).foregroundStyle(AtlasColor.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if model.changeLog.entries.isEmpty {
                    ContentUnavailableView {
                        Label("No Changes Yet", systemImage: "clock.arrow.circlepath")
                    } description: {
                        Text("Health fixes, installs, removals and Keep One Copy appear here.")
                    }
                    .frame(maxWidth: .infinity, minHeight: 280)
                } else {
                    AtlasCard {
                        VStack(alignment: .leading, spacing: 0) {
                            ForEach(model.changeLog.entries) { entry in
                                ChangeRow(entry: entry, working: workingID == entry.id, error: workingID == entry.id ? error : nil) {
                                    Task { await undo(entry) }
                                }
                                if entry.id != model.changeLog.entries.last?.id {
                                    AtlasDivider().padding(.horizontal, AtlasSpace.m)
                                }
                            }
                        }
                    }
                }
            }
            .frame(maxWidth: AtlasSpace.pageWidth, alignment: .leading)
            .padding(AtlasSpace.page)
            .frame(maxWidth: .infinity)
            .atlasPageEnd()
        }
        .background(AtlasColor.canvas)
        .foregroundStyle(AtlasColor.ink)
        .task { await model.refreshChangeLog() }
    }

    private func undo(_ entry: ChangeRecord) async {
        workingID = entry.id
        error = nil
        do {
            try await model.library.undoChange(entry, iCloudEnabled: model.iCloudEnabled)
            await model.refreshChangeLog()
            await model.reload()
        } catch {
            self.error = error.localizedDescription
        }
        workingID = nil
    }
}

private struct ChangeRow: View {
    let entry: ChangeRecord
    let working: Bool
    let error: String?
    let undo: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: AtlasSpace.m) {
            VStack(alignment: .leading, spacing: 4) {
                Text(entry.skillName).font(AtlasFont.rowTitle)
                Text(summary).font(AtlasFont.caption).foregroundStyle(AtlasColor.muted)
                Text(entry.recordedAt.formatted(date: .abbreviated, time: .shortened))
                    .font(AtlasFont.metadata).foregroundStyle(AtlasColor.muted)
                if let error {
                    Text(error).font(AtlasFont.caption).foregroundStyle(AtlasColor.warning)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 12)
            if entry.isUndone {
                Text("Undone").font(AtlasFont.caption).foregroundStyle(AtlasColor.muted)
            } else {
                Button("Undo", action: undo)
                    .buttonStyle(AtlasButtonStyle())
                    .disabled(working)
            }
        }
        .padding(AtlasSpace.m)
    }

    private var summary: String {
        let verb: String = switch entry.kind {
        case .healthFix: "Health fix"
        case .keepOneCopy: "Kept one copy"
        case .removal: "Moved to Trash"
        case .install: "Installed"
        }
        if entry.isUndone { return "\(verb) · undone" }
        return verb
    }
}