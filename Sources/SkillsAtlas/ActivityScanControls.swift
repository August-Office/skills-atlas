import AtlasCore
import SwiftUI

struct ActivityScanControls: View {
    static let sources: [Agent] = Library.activityAgents

    let model: LibraryModel
    @State private var source: Agent?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Menu {
                    ForEach(Self.sources) { agent in
                        Button { source = agent } label: { AgentLabel(agent: agent, inMenu: true) }
                    }
                } label: {
                    Label(model.reports.isEmpty ? "Scan Local History" : "Scan Again", systemImage: "clock.arrow.circlepath")
                        .font(AtlasFont.label)
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.visible)
                .fixedSize()
                .padding(.horizontal, 11)
                .frame(minHeight: 32)
                .background(AtlasColor.canvas, in: RoundedRectangle(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(AtlasColor.border))
                .disabled(model.readingActivity)

                if !model.reports.isEmpty {
                    Button("Clear Results") { Task { await model.clearActivity() } }
                        .buttonStyle(AtlasButtonStyle())
                        .disabled(model.readingActivity)
                }
                if model.readingActivity {
                    ProgressView("Scanning…").controlSize(.small)
                }
            }
            if let message = model.activityError {
                Label(message, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(AtlasColor.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .alert("Scan \(source?.name ?? "") history?", isPresented: Binding(
            get: { source != nil },
            set: { if !$0 { source = nil } }
        ), presenting: source) { agent in
            Button("Scan History") { Task { await model.readActivity(source: agent) } }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("Atlas reads this agent’s local session logs to count skill calls. The results stay on this Mac.")
        }
    }
}
