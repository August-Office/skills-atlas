import AtlasCore
import SwiftUI

/// Several skills selected in the list, removed together. With an agent, only that agent's copies.
struct BulkRemovalRequest: Identifiable {
    let id = UUID()
    let skills: [Skill]
    /// When set, only copies this agent reads are candidates.
    let agent: Agent?
    /// Project view: leave personal and other copies alone.
    let projectOnly: Bool
    /// The agents on this Mac. Some read other agents' folders, and one that isn't here loses nothing.
    let installed: Set<Agent>

    /// Copies that match the scope, grouped as "only this agent reads it" and "other agents read it too".
    /// Without an agent every matching copy is exclusive: there's nobody else to protect.
    var candidates: (exclusive: [Candidate], shared: [Candidate]) {
        var seen = Set<String>()
        var exclusive: [Candidate] = []
        var shared: [Candidate] = []
        for skill in skills {
            for location in skill.locations where location.canRemove && location.scope != .cache {
                if projectOnly && location.scope != .project { continue }
                if let agent, !location.agents.contains(agent) { continue }
                guard seen.insert(location.id).inserted else { continue }
                let candidate = Candidate(skill: skill, location: location)
                if otherReaders(of: location).isEmpty {
                    exclusive.append(candidate)
                } else {
                    shared.append(candidate)
                }
            }
        }
        return (exclusive, shared)
    }

    func otherReaders(of location: SkillLocation) -> [Agent] {
        agent.map { location.otherReaders(than: $0, installed: installed) } ?? []
    }

    struct Candidate: Identifiable {
        let skill: Skill
        let location: SkillLocation
        var id: String { location.id }
    }
}

struct BulkRemoveSheet: View {
    @Environment(\.dismiss) private var dismiss
    let request: BulkRemovalRequest
    let model: LibraryModel
    private let exclusive: [BulkRemovalRequest.Candidate]
    private let shared: [BulkRemovalRequest.Candidate]
    /// Off by default: removing a shared folder takes the skill away from other agents too.
    @State private var includeShared = false
    @State private var failures: [SkillRemovalFailure] = []
    @State private var removing = false
    @State private var removed = Set<String>()
    /// For synced copies: also take them out of iCloud and off the other Macs.
    @State private var everyMac = false

    init(request: BulkRemovalRequest, model: LibraryModel) {
        self.request = request
        self.model = model
        (exclusive, shared) = request.candidates
    }

    private var chosen: [BulkRemovalRequest.Candidate] {
        (exclusive + (includeShared ? shared : [])).filter { !removed.contains($0.id) }
    }

    private var otherAgents: [Agent] {
        Set(shared.flatMap { request.otherReaders(of: $0.location) }).sorted()
    }

    /// Skills the agent still reads after this removal, through shared folders left in place.
    private var keptSkillCount: Int {
        guard !includeShared else { return 0 }
        return Set(shared.map(\.skill.id)).count
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .atlasHeading()
                    .accessibilityAddTraits(.isHeader)
                Text(explanation)
                    .foregroundStyle(AtlasColor.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if chosen.isEmpty && failures.isEmpty {
                Label(emptyMessage, systemImage: "info.circle")
                    .foregroundStyle(AtlasColor.muted)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                AtlasCard {
                    ViewThatFits(in: .vertical) {
                        list.fixedSize(horizontal: false, vertical: true)
                        ScrollView { list }
                    }
                    .frame(maxHeight: 240)
                }
            }

            if !shared.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Toggle(isOn: $includeShared) {
                        Text("Also remove \(shared.count) shared \(shared.count == 1 ? "copy" : "copies")")
                    }
                    .toggleStyle(.checkbox)
                    .disabled(removing)
                    Text(sharedExplanation)
                        .font(AtlasFont.caption)
                        .foregroundStyle(AtlasColor.muted)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.leading, 20)
                }
            }

            let synced = chosen.filter(\.location.isICloudManaged).count
            if synced > 0 {
                ICloudRemovalChoice(everyMac: $everyMac, count: synced)
                    .font(AtlasFont.caption)
                    .foregroundStyle(AtlasColor.muted)
                    .disabled(removing)
            } else if chosen.contains(where: \.location.isICloudCopy) {
                Label("Shared copies stay in iCloud and on your other Macs.", systemImage: "icloud")
                    .font(AtlasFont.caption)
                    .foregroundStyle(AtlasColor.muted)
            }

            AtlasDivider()
            HStack {
                if removing {
                    AtlasProgress("Moving to Trash…")
                } else if !failures.isEmpty {
                    Label("\(failures.count) \(failures.count == 1 ? "copy" : "copies") couldn’t be moved.",
                          systemImage: "exclamationmark.triangle")
                        .font(AtlasFont.caption)
                }
                Spacer()
                Button(failures.isEmpty ? "Cancel" : "Close", role: .cancel) { dismiss() }
                    .buttonStyle(AtlasButtonStyle())
                    .keyboardShortcut(.cancelAction)
                    .disabled(removing)
                Button("Move \(chosen.count) \(chosen.count == 1 ? "Copy" : "Copies") to Trash", role: .destructive) {
                    let targets = chosen.map(\.location)
                    removing = true
                    Task { await remove(targets) }
                }
                .buttonStyle(AtlasButtonStyle(prominent: true))
                .disabled(chosen.isEmpty || removing)
            }
        }
        .font(AtlasFont.body)
        .foregroundStyle(AtlasColor.ink)
        .tint(AtlasColor.ink)
        .padding(AtlasSpace.sheet)
        .frame(width: 540)
        .background(AtlasColor.canvas)
        .interactiveDismissDisabled(removing)
    }

    private var title: String {
        let count = request.skills.count
        let skills = "\(count) \(count == 1 ? "Skill" : "Skills")"
        if let agent = request.agent { return "Remove \(skills) from \(agent.name)" }
        return "Move \(skills) to Trash"
    }

    private var explanation: String {
        if let agent = request.agent {
            if includeShared {
                return "Moves the selected copies to the Trash, including ones other agents read."
            }
            return "Atlas moves \(agent.name)’s copies that no other agent on this Mac reads to the Trash. Other agents keep theirs."
        }
        if request.projectOnly { return "Atlas moves this project’s copies to the Trash. Personal copies stay." }
        return "Atlas moves every copy of these skills on this Mac to the Trash."
    }

    private var emptyMessage: String {
        if let agent = request.agent, !shared.isEmpty {
            return "\(agent.name) reads these skills from shared folders. Select the shared copies below to remove them for every agent that uses them."
        }
        return "None of these copies can be moved to the Trash from Atlas."
    }

    private var sharedExplanation: String {
        let names = otherAgents.map(\.name)
        let readers = names.count <= 3 ? names.formatted(.list(type: .and))
            : "\(names.prefix(2).joined(separator: ", ")) and \(names.count - 2) more"
        var text = "\(readers) also \(names.count == 1 ? "uses" : "use") these folders. Removing the shared copies takes them away from those agents too."
        if keptSkillCount > 0, let agent = request.agent {
            text += " If you leave this off, \(agent.name) keeps \(keptSkillCount) \(keptSkillCount == 1 ? "skill" : "skills")."
        }
        return text
    }

    private var list: some View {
        VStack(alignment: .leading, spacing: 0) {
            let rows = chosen
            ForEach(rows) { candidate in
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(candidate.skill.displayName).font(AtlasFont.label).lineLimit(1)
                        if candidate.location.removalKind == .link {
                            Text("Link").font(AtlasFont.metadata).foregroundStyle(AtlasColor.muted)
                                .help("Only the link moves to the Trash. The folder it points to stays.")
                        }
                    }
                    let path = abbreviatedPath(candidate.location.folder)
                    Text(path)
                        .font(AtlasFont.mono)
                        .foregroundStyle(AtlasColor.muted)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(path)
                    if let failure = failures.first(where: { $0.id == candidate.id }) {
                        Label(failure.message, systemImage: "exclamationmark.triangle")
                            .font(AtlasFont.caption)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, AtlasSpace.m)
                .padding(.vertical, AtlasSpace.s)
                if candidate.id != rows.last?.id { AtlasDivider().padding(.horizontal, AtlasSpace.m) }
            }
        }
    }

    private func remove(_ targets: [SkillLocation]) async {
        failures = await model.remove(targets, everyMac: everyMac)
        removed.formUnion(Set(targets.map(\.id)).subtracting(failures.map(\.id)))
        removing = false
        if failures.isEmpty { dismiss() }
    }
}

/// Shown in place of the inspector while several skills are selected.
struct BulkSelectionView: View {
    let count: Int
    let agent: Agent?
    let remove: () -> Void
    let clear: () -> Void

    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: "square.stack.3d.up")
                .font(AtlasFont.system(.title))
                .foregroundStyle(AtlasColor.muted)
                .accessibilityHidden(true)
            Text("\(count) Skills Selected").atlasHeading()
            Text(agent.map { "Press Delete to remove them from \($0.name). Copies other agents use stay unless you choose otherwise." }
                 ?? "Press Delete to move their copies to the Trash. You review the list first.")
                .font(AtlasFont.caption)
                .foregroundStyle(AtlasColor.muted)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 320)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                Button("Clear Selection", action: clear)
                    .buttonStyle(AtlasButtonStyle())
                Button(role: .destructive, action: remove) {
                    Label(agent.map { "Remove from \($0.name)…" } ?? "Remove Copies…", systemImage: "trash")
                }
                .buttonStyle(AtlasButtonStyle(prominent: true))
            }
        }
        .padding(AtlasSpace.page)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(AtlasColor.canvas)
        .foregroundStyle(AtlasColor.ink)
    }
}
