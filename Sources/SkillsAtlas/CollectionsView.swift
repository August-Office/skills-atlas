import AppKit
import AtlasCore
import SwiftUI

/// Named sets of skills that can be applied to agents and projects, or shared as a file.
struct CollectionsView: View {
    @Environment(\.dismiss) private var dismiss
    let model: LibraryModel
    @State private var collections: [SkillCollection] = []
    @State private var selection: UUID?
    @State private var name = ""
    @State private var summary = ""
    @State private var error: String?
    @State private var confirmingDelete = false

    private var selected: SkillCollection? { collections.first { $0.id == selection } }
    private var selectedSkill: Skill? { model.skills.first { $0.id == model.selectedSkillID } }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Collections").atlasHeading().accessibilityAddTraits(.isHeader)
                    Text("Group skills to install together or share as a file.")
                        .foregroundStyle(AtlasColor.muted)
                }
                Spacer()
                Button("Import…") {
                    model.afterSheet = { [model] in model.importCollection() }
                    dismiss()
                }
            }
            HStack(alignment: .top, spacing: 16) {
                sidebar.frame(width: 220)
                detail.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
            if let error {
                Label(error, systemImage: "exclamationmark.triangle")
                    .font(AtlasFont.caption)
                    .foregroundStyle(AtlasColor.muted)
            }
            AtlasDivider()
            HStack {
                Spacer()
                Button("Done") { commitEdits(); dismiss() }.keyboardShortcut(.defaultAction)
                    .buttonStyle(AtlasButtonStyle(prominent: true))
            }
        }
        .buttonStyle(AtlasButtonStyle())
        .font(AtlasFont.body)
        .foregroundStyle(AtlasColor.ink)
        .padding(AtlasSpace.sheet)
        .frame(width: 780, height: 560)
        .background(AtlasColor.canvas)
        .task { await load() }
        .onChange(of: selection) { old, _ in
            commitEdits(for: old)
            name = selected?.name ?? ""
            summary = selected?.summary ?? ""
        }
        .confirmationDialog("Delete \(selected?.name ?? "Collection")?", isPresented: $confirmingDelete) {
            Button("Delete Collection", role: .destructive) { deleteSelected() }
        } message: {
            Text("Your skills stay installed.")
        }
    }

    // MARK: - Sidebar

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 8) {
            AtlasCard(fill: AtlasColor.inset) {
                if collections.isEmpty {
                    Text("No collections yet.")
                        .foregroundStyle(AtlasColor.muted)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollView {
                        VStack(spacing: 2) {
                            ForEach(collections) { collection in
                                Button { selection = collection.id } label: {
                                    HStack {
                                        Text(collection.name).lineLimit(1)
                                        Spacer()
                                        Text("\(collection.items.count)")
                                            .font(AtlasFont.caption).monospacedDigit()
                                            .foregroundStyle(AtlasColor.muted)
                                    }
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .background(selection == collection.id ? AtlasColor.selected : .clear,
                                                in: RoundedRectangle(cornerRadius: AtlasRadius.control, style: .continuous))
                                }
                                .buttonStyle(AtlasRowButtonStyle())
                                .accessibilityAddTraits(selection == collection.id ? .isSelected : [])
                            }
                        }
                        .padding(AtlasSpace.s)
                    }
                }
            }
            Button {
                create()
            } label: {
                Label("New Collection", systemImage: "plus").frame(maxWidth: .infinity)
            }
        }
    }

    // MARK: - Detail

    @ViewBuilder
    private var detail: some View {
        if let collection = selected {
            VStack(alignment: .leading, spacing: 12) {
                TextField("Name", text: $name)
                    .textFieldStyle(.roundedBorder)
                    .font(AtlasFont.section)
                    .onSubmit { commitEdits() }
                    .accessibilityLabel("Collection Name")
                TextField("Description", text: $summary, axis: .vertical)
                    .textFieldStyle(.roundedBorder)
                    .lineLimit(1...3)
                    .onSubmit { commitEdits() }
                items(collection)
                HStack(spacing: 8) {
                    Button("Add Selected Skill") { addSelected(to: collection) }
                        .help("Add the skill selected in the library")
                        .disabled(selectedSkill == nil || selectedSkill.map { contains($0, in: collection) } == true)
                        .help(selectedSkill.map { "Add \($0.manifest.name)" } ?? "Select a skill in the library first.")
                    Button("Apply To…") {
                        commitEdits()
                        let chosen = collections.first { $0.id == collection.id } ?? collection
                        model.afterSheet = { [model] in model.planRequest = .collection(chosen) }
                        dismiss()
                    }
                    .buttonStyle(AtlasButtonStyle(prominent: true))
                    .disabled(collection.items.isEmpty)
                    Menu("Export") {
                        Button("Manifest Only…") { export(collection, bundle: false) }
                        Button("With Skill Files…") { export(collection, bundle: true) }
                    }
                    .fixedSize()
                    .disabled(collection.items.isEmpty)
                    .help("Export the manifest to share a list of skills and their fingerprints. Choose With Skill Files to include the packages in a ZIP archive.")
                    Spacer()
                    Button("Delete Collection…", role: .destructive) { confirmingDelete = true }
                }
            }
        } else {
            ContentUnavailableView {
                Label("No Collection Selected", systemImage: "square.stack")
            } description: {
                Text("Make a set of skills to install or share together.")
            }
        }
    }

    private func items(_ collection: SkillCollection) -> some View {
        AtlasCard {
            if collection.items.isEmpty {
                Text("Right-click a skill and choose Add to Collection.")
                    .foregroundStyle(AtlasColor.muted)
                    .multilineTextAlignment(.center)
                    .padding(20)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(collection.items.enumerated()), id: \.element.id) { index, item in
                            if index > 0 { AtlasDivider() }
                            HStack(spacing: 10) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(item.name).font(AtlasFont.rowTitle)
                                    Text(itemDetail(item))
                                        .font(AtlasFont.caption)
                                        .foregroundStyle(AtlasColor.muted)
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                }
                                Spacer()
                                Button {
                                    update(collection) { $0.items.removeAll { $0.id == item.id } }
                                } label: {
                                    Image(systemName: "minus.circle").foregroundStyle(AtlasColor.muted)
                                }
                                .buttonStyle(.plain)
                                .help("Remove from Collection")
                                .accessibilityLabel("Remove \(item.name)")
                            }
                            .padding(.horizontal, AtlasSpace.m)
                            .padding(.vertical, AtlasSpace.s)
                        }
                    }
                }
            }
        }
        .frame(maxHeight: .infinity)
    }

    private func itemDetail(_ item: SkillCollection.Item) -> String {
        var parts = [item.provenance ?? "Local copy"]
        if let version = item.version { parts.append("v\(version)") }
        if item.fingerprint != nil, !model.skills.contains(where: { $0.manifest.name == item.name }) {
            parts.append("Not on this Mac")
        }
        return parts.joined(separator: " · ")
    }

    private func contains(_ skill: Skill, in collection: SkillCollection) -> Bool {
        collection.items.contains { $0.name.lowercased() == skill.manifest.name.lowercased() }
    }

    // MARK: - Actions

    private func load() async {
        do { collections = try await model.library.collections() } catch { self.error = error.localizedDescription }
        if selection == nil || selected == nil { selection = collections.first?.id }
        name = selected?.name ?? ""
        summary = selected?.summary ?? ""
    }

    private func create() {
        commitEdits()
        Task {
            do {
                let created = try await model.library.createCollection(name: uniqueName("New Collection"))
                await load()
                selection = created.id
            } catch { self.error = error.localizedDescription }
        }
    }

    private func uniqueName(_ base: String) -> String {
        let names = Set(collections.map(\.name))
        guard names.contains(base) else { return base }
        return (2...).lazy.map { "\(base) \($0)" }.first { !names.contains($0) } ?? base
    }

    /// Saves a changed name or description for `id` (the selected collection by default).
    private func commitEdits(for id: UUID? = nil) {
        guard let collection = collections.first(where: { $0.id == (id ?? selection) }) else { return }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != collection.name || summary != collection.summary else { return }
        update(collection) {
            $0.name = trimmed
            $0.summary = summary
        }
    }

    private func addSelected(to collection: SkillCollection) {
        guard let skill = selectedSkill, let location = SkillCopyPicker.defaultCopy(skill) else { return }
        update(collection) { $0.items.append(SkillCollection.Item(location)) }
    }

    private func update(_ collection: SkillCollection, _ change: (inout SkillCollection) -> Void) {
        var next = collection
        change(&next)
        if let index = collections.firstIndex(where: { $0.id == next.id }) { collections[index] = next }
        Task {
            do {
                try await model.library.updateCollection(next)
                error = nil
            } catch { self.error = error.localizedDescription }
            await load()
        }
    }

    private func deleteSelected() {
        guard let id = selection else { return }
        Task {
            do {
                try await model.library.deleteCollection(id)
                selection = nil
                await load()
            } catch { self.error = error.localizedDescription }
        }
    }

    private func export(_ collection: SkillCollection, bundle: Bool) {
        guard let catalog = model.catalog,
              let folder = model.chooseFolder("Export Here", message: bundle
                ? "Atlas writes a .atlascollection.zip with the manifest and each skill’s files."
                : "Atlas writes a .atlascollection manifest. It names skills by source and fingerprint, not by folder.")
        else { return }
        Task {
            do {
                let url = try await model.library.exportCollection(collection, to: folder, bundlePackages: bundle, catalog: catalog)
                NSWorkspace.shared.activateFileViewerSelecting([url])
            } catch { self.error = error.localizedDescription }
        }
    }
}
