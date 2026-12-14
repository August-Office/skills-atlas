import AtlasCore
import SwiftUI

/// Skills deleted upstream and skills new upstream, from the last update check. Results come from
/// `UpdateChecker.checkForChanges`; this only holds them and remembers what the person kept.
@MainActor
@Observable
final class UpstreamChangesModel {
    static let shared = UpstreamChangesModel()
    static let keptKey = "keptUpstreamRemovals"

    private(set) var changes = UpstreamChanges()
    /// `UpstreamChanges.Removed.keepKey` values. A key includes the repository's tree SHA, so a
    /// kept skill comes back after the next change upstream.
    private(set) var kept = Set(UserDefaults.standard.stringArray(forKey: UpstreamChangesModel.keptKey) ?? [])

    func apply(_ changes: UpstreamChanges) { self.changes = changes }

    func keep(_ removed: UpstreamChanges.Removed) {
        kept.insert(removed.keepKey)
        UserDefaults.standard.set(kept.sorted(), forKey: Self.keptKey)
    }

    /// Removed skills still installed here and not kept.
    func removed(in model: LibraryModel) -> [UpstreamChanges.Removed] {
        let installed = Set(model.skills.flatMap(\.locations).map(\.id))
        return changes.removed.filter { installed.contains($0.id) && !kept.contains($0.keepKey) }
    }

    func moved(in model: LibraryModel) -> [UpstreamChanges.Moved] {
        let installed = Set(model.skills.flatMap(\.locations).map(\.id))
        return changes.moved.filter { installed.contains($0.id) }
    }

    /// New skills by repository, minus any installed since the check.
    func repositories(in model: LibraryModel) -> [UpstreamChanges.Repository] {
        let names = Set(model.skills.flatMap(\.locations).map { UpstreamChanges.normalized($0.manifest.name) })
        return changes.repositories.compactMap { repository in
            let skills = repository.newSkills.filter { !names.contains(UpstreamChanges.normalized($0.name)) }
            return skills.isEmpty ? nil : UpstreamChanges.Repository(reference: repository.reference, newSkills: skills,
                                                                     incomplete: repository.incomplete)
        }
    }

    #if DEBUG
    /// Made-up changes for screenshots, built on the first copies in the library.
    func loadSnapshotSample(_ model: LibraryModel) {
        changes = .sample(locations: model.skills.flatMap(\.locations).filter { $0.scope != .cache })
    }

    func clearSnapshotSample() { changes = UpstreamChanges() }
    #endif
}

/// The "Removed Upstream" and "New in <repo>" groups under the Updates results.
struct UpstreamChangesSection: View {
    let model: LibraryModel
    @State private var upstream = UpstreamChangesModel.shared
    @State private var expanded: Set<String> = []
    @State private var collapsed: Set<String> = []
    @State private var staging: String?
    @State private var failure: String?

    /// Groups with more rows than this start collapsed.
    private static let collapseAbove = 4

    var body: some View {
        let removed = upstream.removed(in: model)
        let moved = upstream.moved(in: model)
        let repositories = upstream.repositories(in: model)
        VStack(alignment: .leading, spacing: AtlasSpace.l) {
            if let failure {
                Label(failure, systemImage: "exclamationmark.triangle")
                    .font(AtlasFont.caption)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !removed.isEmpty || !moved.isEmpty {
                let count = removed.count + moved.count
                HealthFold(title: "Removed Upstream", icon: "minus.circle", trailing: "\(count)",
                           isExpanded: binding("removed", rows: count)) {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(removed) { item in
                            removedRow(item)
                            if item.id != removed.last?.id || !moved.isEmpty { AtlasDivider().padding(.horizontal, AtlasSpace.l) }
                        }
                        ForEach(moved) { item in
                            movedRow(item)
                            if item.id != moved.last?.id { AtlasDivider().padding(.horizontal, AtlasSpace.l) }
                        }
                    }
                }
            }
            ForEach(repositories) { repository in
                HealthFold(title: "New in \(repository.name)", icon: "plus.circle", trailing: "\(repository.newSkills.count)",
                           isExpanded: binding("new:" + repository.id, rows: repository.newSkills.count)) {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(repository.newSkills) { skill in
                            newRow(skill, repository: repository)
                            if skill.id != repository.newSkills.last?.id { AtlasDivider().padding(.horizontal, AtlasSpace.l) }
                        }
                        if repository.incomplete {
                            Text("GitHub cut off this repository’s listing, so there may be more.")
                                .font(AtlasFont.caption)
                                .foregroundStyle(AtlasColor.muted)
                                .padding(AtlasSpace.l)
                        }
                    }
                }
            }
        }
    }

    /// Long groups start collapsed; the person's choice sticks for the rest of the visit.
    private func binding(_ id: String, rows: Int) -> Binding<Bool> {
        Binding {
            if expanded.contains(id) { return true }
            if collapsed.contains(id) { return false }
            return rows <= Self.collapseAbove
        } set: { open in
            if open { expanded.insert(id); collapsed.remove(id) } else { collapsed.insert(id); expanded.remove(id) }
        }
    }

    private func removedRow(_ item: UpstreamChanges.Removed) -> some View {
        let name = item.candidate.location.manifest.name
        return HStack(spacing: AtlasSpace.m) {
            VStack(alignment: .leading, spacing: 4) {
                Text(name).font(AtlasFont.rowTitle).lineLimit(1)
                Text("\(item.repository) · \(InstructionView.shortPath(item.candidate.location))")
                    .font(AtlasFont.mono).foregroundStyle(AtlasColor.muted).lineLimit(1).truncationMode(.middle)
                    .help(item.candidate.location.folder.path)
                Text(item.evidence)
                    .font(AtlasFont.caption)
                    .foregroundStyle(AtlasColor.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: AtlasSpace.s)
            Button("Move to Trash…") {
                if let skill = model.skills.first(where: { $0.locations.contains { $0.id == item.id } }) {
                    model.reviewRemoval(of: skill, location: item.candidate.location)
                }
            }
            .buttonStyle(AtlasButtonStyle())
            .fixedSize()
            .help("Review, then move this copy to the Trash")
            .accessibilityLabel("Move \(name) to Trash")
            Button("Keep") { upstream.keep(item) }
                .buttonStyle(AtlasButtonStyle())
                .fixedSize()
                .help("Hide this until the repository changes again")
                .accessibilityLabel("Keep \(name)")
        }
        .padding(.horizontal, AtlasSpace.l)
        .padding(.vertical, 10)
    }

    private func movedRow(_ item: UpstreamChanges.Moved) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(item.candidate.location.manifest.name).font(AtlasFont.rowTitle).lineLimit(1)
            Text("\(item.repository) · \(InstructionView.shortPath(item.candidate.location))")
                .font(AtlasFont.mono).foregroundStyle(AtlasColor.muted).lineLimit(1).truncationMode(.middle)
                .help(item.candidate.location.folder.path)
            Text("Moved to \(item.newPath.isEmpty ? "the repository root" : item.newPath). Atlas can’t update it from the old folder.")
                .font(AtlasFont.caption)
                .foregroundStyle(AtlasColor.muted)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, AtlasSpace.l)
        .padding(.vertical, 10)
    }

    private func newRow(_ skill: UpstreamChanges.NewSkill, repository: UpstreamChanges.Repository) -> some View {
        let isStaging = staging == skill.id
        return HStack(spacing: AtlasSpace.m) {
            VStack(alignment: .leading, spacing: 4) {
                Text(skill.name).font(AtlasFont.rowTitle).lineLimit(1)
                if let description = skill.description, !description.isEmpty {
                    Text(description)
                        .font(AtlasFont.caption)
                        .foregroundStyle(AtlasColor.muted)
                        .lineLimit(2)
                }
            }
            Spacer(minLength: AtlasSpace.s)
            ZStack {
                Button("Review and Install…") { Task { await review(skill) } }
                    .buttonStyle(AtlasButtonStyle())
                    .disabled(staging != nil)
                    .opacity(isStaging ? 0 : 1)
                    .accessibilityHidden(isStaging)
                    .accessibilityLabel("Review and install \(skill.name)")
                if isStaging { ProgressView().controlSize(.small).accessibilityLabel("Downloading \(skill.name)") }
            }
            .fixedSize()
        }
        .padding(.horizontal, AtlasSpace.l)
        .padding(.vertical, 10)
    }

    /// Downloads the skill into a private folder and opens the usual install review.
    private func review(_ skill: UpstreamChanges.NewSkill) async {
        staging = skill.id
        failure = nil
        defer { staging = nil }
        do {
            let staged = try await GitHubSource(reference: skill.repository, client: RemoteAccess.client).stage(skill.remote)
            model.importing = ImportRequest(staged: staged)
        } catch {
            failure = error.localizedDescription
        }
    }
}
