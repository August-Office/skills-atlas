import AtlasCore
import SwiftUI

/// The toolbar's iCloud Sync popover: turn sync on or off, see shared copies and restore removed ones.
struct ICloudSyncPopover: View {
    let model: LibraryModel

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("iCloud Sync", systemImage: "icloud")
                .font(AtlasFont.section)
                .accessibilityAddTraits(.isHeader)
            Text(model.iCloudSyncsEverything
                 ? "Every personal skill syncs between your Macs. Atlas keeps them in step while it’s open, including skills you add later."
                 : "Keep the same personal skills on every Mac signed in to your Apple Account. Sync iCloud shares this Mac’s skills and installs the ones your other Macs shared.")
                .foregroundStyle(AtlasColor.muted)
                .fixedSize(horizontal: false, vertical: true)

            if model.iCloudWorking {
                AtlasProgress("Checking iCloud Drive…")
            } else if let error = model.iCloudError {
                Label(error, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(AtlasColor.muted)
                    .copyable(error)
            } else if let report = model.iCloudReport {
                Text("\(report.count) \(report.count == 1 ? "shared copy" : "shared copies") in iCloud Drive")
                    .font(AtlasFont.label)
                if report.downloading > 0 {
                    Text("Waiting for \(report.downloading) \(report.downloading == 1 ? "download" : "downloads") from iCloud.")
                        .foregroundStyle(AtlasColor.muted)
                }
                let problems = report.issues + model.iCloudSkipped
                if !problems.isEmpty {
                    Text(problems.count == 1 ? "1 skill needs attention" : "\(problems.count) skills need attention")
                        .font(AtlasFont.label)
                    ScrollView {
                        VStack(alignment: .leading, spacing: 8) {
                            ForEach(problems, id: \.self) { issue in
                                Label(issue, systemImage: "exclamationmark.triangle")
                                    .copyable(issue)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(maxHeight: 150)
                }
                if !report.removedCopies.isEmpty {
                    AtlasDivider()
                    Text("Removed from This Mac").font(AtlasFont.section)
                    ScrollView {
                        VStack(alignment: .leading, spacing: 8) {
                            ForEach(report.removedCopies) { copy in
                                HStack {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(copy.name).lineLimit(1)
                                        AgentLabel(agent: copy.agent)
                                            .font(AtlasFont.caption)
                                            .foregroundStyle(AtlasColor.muted)
                                    }
                                    Spacer()
                                    Button("Restore") { Task { await model.updateICloud(.restore(copy)) } }
                                        .buttonStyle(AtlasButtonStyle())
                                        .accessibilityLabel("Restore \(copy.name) for \(copy.agent.name)")
                                }
                            }
                        }
                    }
                    .frame(maxHeight: min(144, CGFloat(report.removedCopies.count) * 40))
                }
            }

            HStack {
                if model.iCloudEnabled {
                    Button("Turn Off") { Task { await model.disableICloud() } }
                        .buttonStyle(AtlasButtonStyle())
                        .help("Stop syncing. Skills already on this Mac stay where they are.")
                }
                Spacer()
                Button { Task { await model.syncEverythingWithICloud() } } label: {
                    Label("Sync iCloud", systemImage: "arrow.triangle.2.circlepath.icloud")
                }
                .buttonStyle(AtlasButtonStyle(prominent: true))
                .help("Share every personal skill on this Mac and install the ones your other Macs shared")
            }
            .disabled(model.iCloudWorking)
        }
        .font(AtlasFont.body)
        .foregroundStyle(AtlasColor.ink)
        .padding(AtlasSpace.l)
        .frame(width: 340)
        .background(AtlasColor.canvas)
    }
}
