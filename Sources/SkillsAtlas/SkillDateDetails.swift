import AtlasCore
import SwiftUI

struct SkillDateDetails: View {
    let location: SkillLocation
    let library: Library
    let project: URL?
    @State private var source: SkillHistorySource?
    @State private var history: SkillHistorySource.History?
    @State private var loading = false
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            // Only dates Atlas knows. A column of "Unknown" values read as an error.
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 16, verticalSpacing: 6) {
                if let published = location.manifest.publishedDate {
                    row("Published", published)
                        .help("Publication date listed in this copy’s skill file")
                }
                if let updated = location.manifest.updatedDate {
                    row("Updated (skill file)", updated)
                }
                if let history {
                    if let date = history.added {
                        row("First on GitHub", date.formatted(date: .abbreviated, time: .omitted))
                            .help("Oldest commit for the current SKILL.md path. Renaming or moving the file can shorten its history.")
                    }
                    if let date = history.updated {
                        row(history.instructionsOnly ? "Instructions updated on GitHub" : "Updated on GitHub",
                            date.formatted(date: .abbreviated, time: .shortened))
                    }
                }
                if let date = location.modifiedAt {
                    row("Modified on this Mac", date.formatted(date: .abbreviated, time: .shortened))
                        .help("Modification date of the local SKILL.md file")
                }
            }
            if let history {
                Link("View Source on GitHub", destination: history.url)
            } else if source != nil {
                HStack(spacing: 8) {
                    if loading {
                        ProgressView().controlSize(.small)
                        Text("Reading history from GitHub…").foregroundStyle(AtlasColor.muted)
                    } else {
                        Button(error == nil ? "Check GitHub History" : "Try Again") { loading = true }
                            .buttonStyle(AtlasButtonStyle())
                    }
                }
                if let error { Text(error).foregroundStyle(AtlasColor.muted).fixedSize(horizontal: false, vertical: true) }
            }
        }
        .font(AtlasFont.caption)
        .task(id: loading) {
            guard loading, let source else { return }
            error = nil
            do {
                let result = try await source.history(using: RemoteAccess.client)
                try Task.checkCancellation()
                history = result
            } catch {
                if !Task.isCancelled { self.error = error.localizedDescription }
            }
            loading = false
        }
        .task(id: project) {
            let value = await library.historySource(for: location, project: project)
            if !Task.isCancelled { source = value }
        }
    }

    private func row(_ label: String, _ value: String) -> some View {
        GridRow {
            Text(label).foregroundStyle(AtlasColor.muted)
            Text(value).monospacedDigit().textSelection(.enabled)
        }
    }
}
