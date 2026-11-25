import AppKit
import AtlasCore
import SwiftUI

struct PluginCacheReviewSheet: View {
    @Environment(\.dismiss) private var dismiss
    let model: LibraryModel
    @State private var versions: [PluginCacheVersion] = []
    @State private var selection: Set<String> = []
    @State private var loading = true
    @State private var moving = false
    @State private var moved = 0
    @State private var errors: [String] = []
    @State private var showProtected = false
    @State private var loadError: String?
    @State private var copiedCommand: String?
    @State private var search = ""
    @FocusState private var searchFocused: Bool

    private var removable: [PluginCacheVersion] { versions.filter(\.canRemove) }
    private var protected: [PluginCacheVersion] { versions.filter { !$0.canRemove } }

    private func matchesSearch(_ version: PluginCacheVersion) -> Bool {
        search.isEmpty || [version.displayName, version.plugin, version.marketplace, version.version].contains {
            $0.localizedStandardContains(search)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Review Plugin Cache").atlasHeading().accessibilityAddTraits(.isHeader)
            if loading {
                AtlasProgress("Checking plugin versions…")
            } else if let loadError {
                Label(loadError, systemImage: "exclamationmark.triangle")
                Button("Try Again") { Task { await load() } }
            } else if versions.isEmpty {
                Label("No cached plugin versions found.", systemImage: "shippingbox")
            } else {
                Text(removable.isEmpty
                     ? "There’s nothing to clean up. Atlas keeps versions that Codex may still need."
                     : "Choose older plugin versions to move to Trash. Each version includes all its skills and supporting files.")
                if versions.count > 8 {
                    AtlasSearchField(prompt: "Find a plugin", accessibilityTitle: "Find a Plugin", text: $search, focus: $searchFocused)
                        .disabled(moving)
                        .onChange(of: search) {
                            selection.formIntersection(Set(removable.filter(matchesSearch).map(\.id)))
                        }
                }
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        if !search.isEmpty && !versions.contains(where: matchesSearch) {
                            Text("No matching plugins.").foregroundStyle(AtlasColor.muted)
                        }
                        ForEach(removable.filter(matchesSearch)) { version in
                            Toggle(isOn: Binding(
                                get: { selection.contains(version.id) },
                                set: { if $0 { selection.insert(version.id) } else { selection.remove(version.id) } }
                            )) { row(version) }
                            .toggleStyle(.checkbox)
                        }
                        if !protected.filter(matchesSearch).isEmpty {
                            if removable.isEmpty || !search.isEmpty {
                                ForEach(protected.filter(matchesSearch)) { row($0) }
                            } else {
                                DisclosureGroup("Kept versions (\(protected.count))", isExpanded: $showProtected) {
                                    ForEach(protected) { row($0).padding(.vertical, AtlasSpace.xs) }
                                }
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(2)
                }
                .disabled(moving)
            }
            if moved > 0 {
                Label("Moved \(moved) \(moved == 1 ? "version" : "versions") to Trash.", systemImage: "checkmark.circle")
            }
            if !errors.isEmpty {
                ScrollView {
                    Text(errors.joined(separator: "\n")).copyable(errors.joined(separator: "\n"))
                        .frame(maxWidth: .infinity, alignment: .leading)
                }.frame(maxHeight: 72)
            }
            if !protected.isEmpty && !loading {
                Text(copiedCommand.map { "Copied the uninstall command for " + $0 + ". Running it removes the plugin and its cache." } ?? "If you no longer use a plugin, its menu can copy the Codex command to uninstall it along with its cache.")
                    .font(AtlasFont.caption).foregroundStyle(AtlasColor.muted)
            }
            Divider()
            HStack {
                if moving { AtlasProgress("Moving to Trash…") }
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction).disabled(moving)
                if !removable.isEmpty {
                    Button(selection.isEmpty ? "Move to Trash" : "Move to Trash (\(selection.count))", role: .destructive) {
                        let chosen = removable.filter { selection.contains($0.id) }
                        moving = true
                        Task { await trash(chosen) }
                    }
                    .disabled(selection.isEmpty || moving)
                }
            }
        }
        .padding(AtlasSpace.sheet)
        .frame(width: 560, height: 450, alignment: .topLeading)
        .interactiveDismissDisabled(moving)
        .task { await load() }
    }

    private func row(_ version: PluginCacheVersion) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 3) {
                Text("\(version.displayName) · \(version.version)").font(AtlasFont.rowTitle)
                Text(version.reason).font(AtlasFont.caption).foregroundStyle(AtlasColor.muted)
            }
            Spacer()
            Menu {
                Button("Show in Finder") {
                    NSWorkspace.shared.activateFileViewerSelecting([version.folder])
                }
                if let command = uninstallCommand(version) {
                    Button("Copy Plugin Uninstall Command") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(command, forType: .string)
                        copiedCommand = version.displayName
                    }
                }
            } label: {
                Label("Actions for \(version.displayName)", systemImage: "ellipsis.circle")
                    .labelStyle(.iconOnly)
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .help(version.folder.path)
        }
        .padding(.vertical, AtlasSpace.xs)
    }

    private func uninstallCommand(_ version: PluginCacheVersion) -> String? {
        guard [version.plugin, version.marketplace].allSatisfy({
            $0.wholeMatch(of: /[A-Za-z0-9][A-Za-z0-9._-]*/) != nil
        }) else { return nil }
        return "codex plugin remove \(version.plugin)@\(version.marketplace)"
    }

    private func load() async {
        loading = true
        defer { loading = false }
        do {
            versions = try await model.library.pluginCacheVersions().sorted {
                let order = $0.displayName.localizedStandardCompare($1.displayName)
                return order == .orderedSame ? $0.id.localizedStandardCompare($1.id) == .orderedAscending : order == .orderedAscending
            }
            selection.formIntersection(Set(removable.map(\.id)))
            loadError = nil
        } catch {
            versions = []
            selection = []
            loadError = error.localizedDescription
        }
    }

    private func trash(_ chosen: [PluginCacheVersion]) async {
        errors = []
        for version in chosen {
            do {
                try await model.library.trashPluginCacheVersion(version)
                moved += 1
            } catch {
                errors.append("\(version.plugin) · \(version.version): \(error.localizedDescription)")
            }
        }
        selection = []
        await load()
        await model.reload()
        moving = false
    }
}
