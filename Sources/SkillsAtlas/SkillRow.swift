import AppKit
import AtlasCore
import SwiftUI

private struct SkillRow: View {
    let skill: Skill
    /// The agent set most skills in the list share. A row shows its agents only when they differ,
    /// so the strip marks the exceptions instead of repeating "+14" on every row.
    let usualAgents: [Agent]
    var install: InstallSummary?
    var iCloudState: ICloudSkillState?
    @AppStorage(AuthorProfiles.settingKey) private var showProfiles = true

    private var agents: [Agent] {
        let found = Set(skill.locations.filter { $0.scope != .cache }.flatMap(\.agents))
        return Agent.allCases.filter(found.contains)
    }

    var body: some View {
        let agents = self.agents
        let readers = agents.map(\.name).joined(separator: ", ")
        let author = skill.author
        HStack(alignment: .top, spacing: AtlasSpace.m) {
            leadingMark(author)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(skill.displayName)
                        .font(AtlasFont.rowTitle)
                        .lineLimit(1)
                        .help(skill.displayName)
                    if skill.hasDifferentInstructions {
                        Image(systemName: "square.on.square")
                            .font(AtlasFont.metadata)
                            .foregroundStyle(AtlasColor.muted)
                            .accessibilityLabel("Multiple instruction versions")
                            .help("Copies of this skill have different instructions")
                    }
                    if let iCloudState, iCloudState != .removedHere {
                        Image(systemName: iCloudState.icon)
                            .font(AtlasFont.metadata)
                            .foregroundStyle(iCloudState.needsAttention ? AtlasColor.warning : AtlasColor.muted)
                            .accessibilityLabel("iCloud: \(iCloudState.title)")
                            .help("iCloud: \(iCloudState.title)")
                    }
                    Spacer(minLength: 4)
                    if agents != usualAgents {
                        AgentStrip(agents: agents, limit: 3)
                            .foregroundStyle(AtlasColor.muted)
                            .help(readers.isEmpty ? "No agent loads this copy" : "Read by \(readers)")
                    }
                }
                Text(skill.manifest.description.isEmpty ? "No description" : skill.manifest.description)
                    .font(AtlasFont.caption)
                    .foregroundStyle(AtlasColor.muted)
                    .lineLimit(2)
                    .lineSpacing(1)
                if let install {
                    InstallerLabel(installers: Array(install.installers.prefix(1)), text: install.shortLabel,
                                   more: install.installers.count - 1, help: install.sentence)
                        .padding(.top, 1)
                        // The row's value has the whole sentence.
                        .accessibilityHidden(true)
                }
            }
        }
        .foregroundStyle(AtlasColor.ink)
        .padding(.vertical, 10)
        .accessibilityElement(children: .combine)
        .accessibilityValue([author?.byline, "\(skill.locations.count) \(skill.locations.count == 1 ? "copy" : "copies")",
                              install?.sentence, readers.isEmpty ? nil : "Read by \(readers)"]
            .compactMap { $0 }.joined(separator: ", "))
    }

    /// The author's avatar, so a list of names gets a face per publisher; a package glyph when no one is credited.
    @ViewBuilder
    private func leadingMark(_ author: SkillAuthor?) -> some View {
        if let author {
            AuthorAvatar(name: author.name, image: avatar(author), size: 30)
                .help(author.byline)
                .task(id: showProfiles ? author.login : nil) {
                    // Rows only read memory and disk; the inspector is what asks GitHub.
                    if showProfiles, let login = author.login { await AuthorProfiles.shared.load(login, allowNetwork: false) }
                }
        } else {
            UncreditedMark()
        }
    }

    private func avatar(_ author: SkillAuthor) -> NSImage? {
        guard showProfiles, let login = author.login else { return nil }
        return AuthorProfiles.shared.loadedAvatar(for: login)
    }
}

/// Stands in for the author's avatar on a row when no one is credited.
struct UncreditedMark: View {
    var body: some View {
        Image(systemName: "shippingbox")
            .font(AtlasFont.system(.body))
            .foregroundStyle(AtlasColor.muted)
            .frame(width: 30, height: 30)
            .background(AtlasColor.fill, in: Circle())
            .accessibilityHidden(true)
    }
}

/// A skill row that draws its own highlight while several skills are selected.
struct HighlightedSkillRow: View {
    let skill: Skill
    let highlighted: Bool
    var usualAgents: [Agent] = []
    var install: InstallSummary?
    var iCloudState: ICloudSkillState?

    var body: some View {
        SkillRow(skill: skill, usualAgents: usualAgents, install: install, iCloudState: iCloudState)
            // Matches the list's own rounded selection, reaching past the row insets.
            .background {
                if highlighted { SkillRowSelection.shape.fill(AtlasColor.selected).padding(SkillRowSelection.outset) }
            }
    }
}

/// A row of the skills list. It reads the selection itself, so only the rows on screen redraw when
/// the selection moves.
struct SkillListRow: View {
    let skill: Skill
    let usualAgents: [Agent]
    let install: InstallSummary?
    let model: LibraryModel

    var body: some View {
        let several = model.multiSelection.count > 1
        let highlighted = several ? model.multiSelection.contains(skill.id) : model.selectedSkillID == skill.id
        // The highlight is a row input: the table doesn't redraw row backgrounds when selection is
        // set from code (⌘A from the sidebar), only when the row changes.
        HighlightedSkillRow(skill: skill, highlighted: several && highlighted, usualAgents: usualAgents,
                            install: install, iCloudState: model.iCloudState(for: skill))
            // A rounded pill inset from the edges, like the sidebar, instead of a full-width slab.
            .listRowBackground(
                ZStack {
                    AtlasColor.canvas
                    if highlighted {
                        SkillRowSelection.shape.fill(AtlasColor.selected)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 2)
                    }
                }
            )
    }
}

/// The rounded, inset selection every skill row uses, like the sidebar's.
enum SkillRowSelection {
    static let shape = RoundedRectangle(cornerRadius: AtlasRadius.row, style: .continuous)
    /// From the row's content out to the selection's edge: 8 pt short of the list's edges.
    static let outset = EdgeInsets(top: 2, leading: -8, bottom: 2, trailing: -8)
}

/// Compact row of agent logos. Shows which agents can load a skill without reading labels.
struct AgentStrip: View {
    let agents: [Agent]
    /// Logos before the rest collapse into "+N". The full list is in the row's help and accessibility value.
    var limit = 4

    var body: some View {
        HStack(spacing: AtlasSpace.xs) {
            if agents.isEmpty {
                Image(systemName: "shippingbox").font(AtlasFont.caption).foregroundStyle(AtlasColor.muted)
            }
            ForEach(agents.prefix(limit)) { AgentLogo(agent: $0) }
            if agents.count > limit {
                Text("+\(agents.count - limit)")
                    .font(AtlasFont.metadata)
                    .monospacedDigit()
                    .help(agents.dropFirst(limit).map(\.name).formatted(.list(type: .and)))
            }
        }
        .fixedSize()
        .accessibilityHidden(true)
    }
}

struct PackageIcon: View {
    let size: CGFloat

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: (size * 0.23).rounded(), style: .continuous)
        Image(systemName: "shippingbox")
            .font(AtlasFont.system(size >= 40 ? .heading : .body))
            .foregroundStyle(AtlasColor.ink)
            .frame(width: size, height: size)
            .background(AtlasColor.inset, in: shape)
            .overlay(shape.strokeBorder(AtlasColor.border))
            .accessibilityHidden(true)
    }
}

/// A skill row's right-click menu. A struct of its own, so the row's closure doesn't build every
/// button for every row each time the list updates; this body runs when the menu is built.
struct SkillRowMenu: View {
    let skill: Skill
    let model: LibraryModel
    let filter: LibraryFilter
    let remove: () -> Void

    var body: some View {
        let copies = skill.locations.filter(filter.includesLocation)
        Button(model.favourites.contains(skill.id) ? "Remove from Favourites" : "Add to Favourites") {
            model.toggleFavourite(skill.id)
        }
        if let copy = copies.first {
            Button("Edit Instructions…") { model.edit(copy) }
            Divider()
            Button("Install Copy…") { model.reviewImport(folder: copy.folder) }
        }
        Button("Copy to Project…") { model.portabilitySheet = .copyToProject(skill) }
        Button("Add to Collection…") { model.portabilitySheet = .addToCollection(skill) }
        Button("Export Skill…") { model.portabilitySheet = .exportSkill(skill) }
        Button("Reveal in Finder") {
            NSWorkspace.shared.activateFileViewerSelecting(copies.map(\.file))
        }
        Button("Copy Name") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(skill.manifest.name, forType: .string)
        }
        Divider()
        // Always listed, so it's clear a skill can be deleted; disabled, with the reason, when Atlas
        // can't remove any of its copies. The review sheet lists the copies before anything moves.
        let removable = filter != .cache && copies.contains(where: \.canRemove)
        Button(role: .destructive) {
            remove()
        } label: {
            Label("Move to Trash…", systemImage: "trash")
        }
        .keyboardShortcut(.delete, modifiers: .command)
        .disabled(!removable)
        if !removable {
            Text(Self.unremovableReason(copies))
        }
    }

    /// Why none of a skill's copies can go to the Trash, in one line for the menu.
    static func unremovableReason(_ copies: [SkillLocation]) -> String {
        let scopes = Set(copies.map(\.scope))
        if scopes.isSubset(of: [.builtIn]) { return "Built into the agent" }
        if scopes.isSubset(of: [.plugin, .cache]) { return "Part of a plugin; remove the plugin instead" }
        if scopes.isSubset(of: [.account]) { return "Synced from your account" }
        return "Inside a linked folder; remove it where it lives"
    }
}
