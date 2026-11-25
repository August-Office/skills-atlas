import AtlasCore
import SwiftUI

/// Scans local agent history for skill activity. Home and the inspector use it; the Activity screen
/// has its own header controls. All three read the same `LibraryModel.activity`.
struct ActivityScanButton: View {
    let model: LibraryModel

    var body: some View {
        HStack(spacing: AtlasSpace.s) {
            Button { Task { await model.scanActivity() } } label: {
                Label(model.activity == nil ? "Scan Local History" : "Scan Again", systemImage: "clock.arrow.circlepath")
            }
            .buttonStyle(AtlasButtonStyle())
            .disabled(model.activityWorking)
            .help("Count skill uses in the history your agents keep on this Mac. Your history stays here.")
            if model.activityWorking {
                ProgressView().controlSize(.small).accessibilityLabel("Scanning")
            }
        }
    }
}
