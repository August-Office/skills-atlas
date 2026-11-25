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
            Text(model.iCloudEnabled
                 ? "Use Add to iCloud in a skill’s location menu. Atlas syncs changes while it’s open."
                 : "Share personal skills across Macs on the same Apple Account. Turn on sync to install shared copies here.")
                .foregroundStyle(AtlasColor.muted)
                .fixedSize(horizontal: false, vertical: true)

            if model.iCloudWorking {
                ProgressView("Checking iCloud Drive…").controlSize(.small)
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
                if !report.issues.isEmpty {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 8) {
                            ForEach(report.issues, id: \.self) { issue in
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
                    Spacer()
                    Button("Sync Now") { Task { await model.syncICloud() } }
                        .buttonStyle(AtlasButtonStyle(prominent: true))
                } else {
                    Spacer()
                    Button("Turn On") { Task { await model.enableICloud() } }
                        .buttonStyle(AtlasButtonStyle(prominent: true))
                }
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
