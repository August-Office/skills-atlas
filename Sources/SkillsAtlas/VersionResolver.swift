import AtlasCore
import SwiftUI

/// Shown on a skill whose copies differ: each distinct version, which is newest, and ways to settle
/// on one — use it everywhere, or edit one to merge changes by hand and then use that.
struct VersionResolver: View {
    let skill: Skill
    let model: LibraryModel
    let compare: () -> Void
    @State private var confirming: SkillVersionGroup?
    @State private var working = false
    @State private var result: String?
    @State private var error: String?

    private var groups: [SkillVersionGroup] { skill.versionGroups }

    var body: some View {
        DetailGroup(title: "Resolve \(skill.versionCount) Versions") {
            Text("Copies of this skill differ, so agents may behave differently depending on which one they load. Pick the version to keep and Atlas makes the other copies match. Each replaced copy is backed up first, so you can restore it from Versions.")
                .font(AtlasFont.caption)
                .foregroundStyle(AtlasColor.muted)
                .fixedSize(horizontal: false, vertical: true)
            ForEach(Array(groups.enumerated()), id: \.element.id) { index, group in
                versionCard(group, newest: index == 0)
            }
            HStack(spacing: AtlasSpace.s) {
                Button("Compare Versions", action: compare)
                    .buttonStyle(AtlasButtonStyle())
                    .help("See line by line where the copies differ")
                if working { AtlasProgress("Updating copies…") }
            }
            if let result {
                Label(result, systemImage: "checkmark.circle").font(AtlasFont.caption)
            }
            if let error {
                Label(error, systemImage: "exclamationmark.triangle")
                    .font(AtlasFont.caption)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .alert(confirmTitle, isPresented: Binding(get: { confirming != nil }, set: { if !$0 { confirming = nil } })) {
            Button("Replace \(replaceable(for: confirming).count) \(replaceable(for: confirming).count == 1 ? "Copy" : "Copies")") {
                if let group = confirming { apply(group) }
            }
            .disabled(replaceable(for: confirming).isEmpty)
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(confirmMessage)
        }
    }

    private func versionCard(_ group: SkillVersionGroup, newest: Bool) -> some View {
        VStack(alignment: .leading, spacing: AtlasSpace.s) {
            HStack(alignment: .firstTextBaseline, spacing: AtlasSpace.s) {
                Text(title(for: group)).font(AtlasFont.rowTitle)
                if newest {
                    Text("Newest")
                        .font(AtlasFont.caption)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1)
                        .background(AtlasColor.fill, in: Capsule())
                        .overlay(Capsule().strokeBorder(AtlasColor.border))
                }
                Spacer(minLength: 0)
                Menu {
                    Button("Use This Version Everywhere…") { confirming = group }
                        .disabled(replaceable(for: group).isEmpty)
                    Button("Edit This Version to Merge…") { model.edit(group.representative) }
                        .help("Bring over the changes you want from the other versions, save, then use this version everywhere")
                } label: {
                    Text("Keep This")
                }
                .menuStyle(.button)
                .buttonStyle(AtlasButtonStyle(prominent: newest))
                .fixedSize()
                .disabled(working)
            }
            Text(detail(for: group))
                .font(AtlasFont.caption)
                .foregroundStyle(AtlasColor.muted)
            ForEach(group.locations) { location in
                HStack(spacing: 6) {
                    Text(InstructionView.shortPath(location))
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(location.folder.path)
                    if !location.agents.isEmpty {
                        Text("· " + location.agents.map(\.name).joined(separator: ", "))
                            .foregroundStyle(AtlasColor.muted)
                            .lineLimit(1)
                    }
                    if let skip = Skill.matchSkip(location) {
                        Image(systemName: "lock")
                            .foregroundStyle(AtlasColor.muted)
                            .help(skip.explanation)
                            .accessibilityLabel(skip.explanation)
                    }
                }
                .font(AtlasFont.caption)
            }
        }
        .padding(AtlasSpace.m)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(AtlasColor.inset, in: RoundedRectangle(cornerRadius: AtlasRadius.tile, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: AtlasRadius.tile, style: .continuous).strokeBorder(AtlasColor.border))
    }

    private func title(for group: SkillVersionGroup) -> String {
        if let version = group.manifestVersion, !version.isEmpty { return "Version \(version)" }
        return "Version " + String(group.fingerprint.suffix(7))
    }

    private func detail(for group: SkillVersionGroup) -> String {
        var parts = ["\(group.locations.count) \(group.locations.count == 1 ? "copy" : "copies")"]
        if let date = group.modifiedAt {
            parts.append("changed \(date.formatted(.relative(presentation: .named)))")
        }
        if group.locations.contains(where: \.hasLocalModifications) { parts.append("has local edits") }
        return parts.joined(separator: " · ")
    }

    /// Copies outside `group` that Atlas can replace.
    private func replaceable(for group: SkillVersionGroup?) -> [SkillLocation] {
        guard let group else { return [] }
        return skill.activeLocations.filter { $0.fingerprint != group.fingerprint && Skill.matchSkip($0) == nil }
    }

    private var confirmTitle: String {
        confirming.map { "Use \(title(for: $0)) Everywhere?" } ?? ""
    }

    private var confirmMessage: String {
        guard let group = confirming else { return "" }
        let replace = replaceable(for: group)
        let skipped = skill.activeLocations.filter { $0.fingerprint != group.fingerprint && Skill.matchSkip($0) != nil }
        var lines: [String] = []
        if replace.isEmpty {
            lines.append("No other copy can be replaced by Atlas.")
        } else {
            lines.append("Atlas backs up and replaces:")
            lines += replace.map { "• " + InstructionView.shortPath($0) }
        }
        if !skipped.isEmpty {
            lines.append("")
            lines.append("Left as they are:")
            lines += skipped.map { "• \(InstructionView.shortPath($0)) — \(Skill.matchSkip($0)?.explanation ?? "")" }
        }
        return lines.joined(separator: "\n")
    }

    private func apply(_ group: SkillVersionGroup) {
        working = true
        result = nil
        error = nil
        let source = group.representative
        Task {
            defer { working = false }
            do {
                let report = try await model.library.matchCopies(of: skill, to: source)
                if !report.replaced.isEmpty {
                    result = "Updated \(report.replaced.count) \(report.replaced.count == 1 ? "copy" : "copies"). Backups are in Versions."
                }
                if !report.failed.isEmpty {
                    error = report.failed.map { "\(InstructionView.shortPath($0.location)): \($0.message)" }.joined(separator: "\n")
                }
                await model.reload()
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}
