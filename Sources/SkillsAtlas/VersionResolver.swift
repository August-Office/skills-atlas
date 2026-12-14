import AtlasCore
import SwiftUI

/// Lets people resolve a Health finding without leaving the report.
struct VersionResolutionSheet: View {
    @Environment(\.dismiss) private var dismiss
    let skill: Skill
    let model: LibraryModel
    @State private var comparisonLocation: SkillLocation?

    var body: some View {
        let current = model.skills.first { $0.id == skill.id }
        VStack(alignment: .leading, spacing: AtlasSpace.l) {
            VStack(alignment: .leading, spacing: 4) {
                Text(comparisonLocation == nil ? "Resolve Versions" : "Compare Versions")
                    .atlasHeading()
                    .accessibilityAddTraits(.isHeader)
                Text(current?.displayName ?? skill.displayName)
                    .foregroundStyle(AtlasColor.muted)
            }
            ScrollView {
                if let current {
                    if let comparisonLocation {
                        SkillVersionsView(model: model, skill: current, location: comparisonLocation, showsHistory: false)
                    } else {
                        VersionResolver(skill: current, model: model) { comparisonLocation = $0 }
                    }
                } else {
                    Text("This skill is no longer in the library.")
                        .foregroundStyle(AtlasColor.muted)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .id(comparisonLocation?.id)
            .frame(maxHeight: .infinity)
            AtlasDivider()
            HStack {
                if comparisonLocation != nil {
                    Button("Back") { comparisonLocation = nil }
                        .buttonStyle(AtlasButtonStyle())
                }
                Spacer()
                Button("Done") { dismiss() }
                    .buttonStyle(AtlasButtonStyle(prominent: true))
                    .keyboardShortcut(.cancelAction)
            }
        }
        .font(AtlasFont.body)
        .foregroundStyle(AtlasColor.ink)
        .padding(AtlasSpace.sheet)
        .frame(width: 730, height: 560)
        .background(AtlasColor.canvas)
    }
}

/// Shows what to keep when copies differ, with a comparison and a way to make copies match.
struct VersionResolver: View {
    let skill: Skill
    let model: LibraryModel
    let compare: (SkillLocation) -> Void
    @State private var confirming: SkillVersionGroup?
    @State private var removalRequest: RemovalRequest?
    @State private var working = false
    @State private var result: String?
    @State private var error: String?

    private var groups: [SkillVersionGroup] { skill.versionGroups }

    var body: some View {
        let different = skill.hasDifferentPackages
        let multipleCopies = skill.activeLocations.count > 1
        let title = if different { "Resolve \(skill.versionCount) Versions" }
                    else if skill.packageComparison.isIncomplete { "Comparison Incomplete" }
                    else if multipleCopies { "Versions Match" }
                    else { "One Copy" }
        DetailGroup(title: title) {
            if skill.needsCopyReview {
                versionChoices
            } else if result == nil {
                Text(skill.packageComparison.isIncomplete ? "Atlas couldn’t verify every file." : multipleCopies ? "The compared copies match." : "This skill has one copy in the library.")
                    .font(AtlasFont.caption).foregroundStyle(AtlasColor.muted)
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
        .sheet(item: $removalRequest) { request in
            RemoveSkillSheet(request: request, model: model, onlyRequestedCopy: true)
        }
        .alert(confirmTitle, isPresented: Binding(get: { confirming != nil }, set: { if !$0 { confirming = nil } })) {
            if let group = confirming, !replaceable(for: group).isEmpty {
                let count = replaceable(for: group).count
                Button(count == 1 ? "Replace 1 Copy" : "Replace \(count) Copies") { apply(group) }
                Button("Cancel", role: .cancel) {}
            } else {
                Button("Close", role: .cancel) {}
            }
        } message: {
            Text(confirmMessage)
        }
    }

    @ViewBuilder
    private var versionChoices: some View {
        let recommendation = skill.versionRecommendation
        let unchecked = skill.activeLocations.filter { $0.fingerprint == nil }
        Text(cleanupSummary(recommendation))
            .font(AtlasFont.caption)
            .foregroundStyle(AtlasColor.muted)
            .fixedSize(horizontal: false, vertical: true)
        HStack(spacing: AtlasSpace.s) {
            if let location = recommendation?.version.representative ?? skill.activeLocations.first,
               groups.count > 1 || skill.hasDifferentInstructions {
                Button("Compare Versions") { compare(location) }
                    .buttonStyle(AtlasButtonStyle())
                    .help(location.fingerprint == nil ? "Compare versions of this skill" : "Compare SKILL.md and supporting files")
            }
            if working { AtlasProgress("Updating copies…") }
        }
        if let recommendation {
            versionCard(recommendation.version, recommendation: recommendation)
        }
        ForEach(groups.filter { $0.id != recommendation?.version.id }) { group in
            versionCard(group, recommendation: recommendation)
        }
        if !unchecked.isEmpty {
            Text("Keep copies Atlas couldn’t compare until you’ve reviewed their files.")
                .font(AtlasFont.caption).foregroundStyle(AtlasColor.muted)
            ForEach(unchecked) { location in
                copyRow(location, preferred: false, keeper: nil)
            }
        }
    }

    private func versionCard(_ group: SkillVersionGroup, recommendation: SkillVersionRecommendation?) -> some View {
        let preferred = group.id == recommendation?.version.id
        return VStack(alignment: .leading, spacing: AtlasSpace.s) {
            HStack(alignment: .firstTextBaseline, spacing: AtlasSpace.s) {
                Text(title(for: group)).font(AtlasFont.rowTitle)
                Spacer(minLength: 0)
                let count = replaceable(for: group).count
                if count > 0 {
                    Button(count == 1 ? "Replace 1 Other Copy…" : "Replace \(count) Other Copies…") { confirming = group }
                        .buttonStyle(AtlasButtonStyle())
                        .fixedSize()
                        .disabled(working)
                        .help("Back up the other copies and replace their files with this version")
                }
            }
            if preferred, let recommendation {
                Label("Recommended to Keep", systemImage: "checkmark.circle.fill")
                    .font(AtlasFont.label)
                Text(reasonText(recommendation.reason))
                    .font(AtlasFont.caption).foregroundStyle(AtlasColor.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text(detail(for: group))
                .font(AtlasFont.caption)
                .foregroundStyle(AtlasColor.muted)
            ForEach(group.locations) { location in
                copyRow(location, preferred: preferred, keeper: recommendation?.removableCopies[location.id])
            }
        }
        .padding(AtlasSpace.m)
        .frame(maxWidth: .infinity, alignment: .leading)
        .atlasCallout()
    }

    private func copyRow(_ location: SkillLocation, preferred: Bool, keeper: SkillLocation?) -> some View {
        let advice = copyAdvice(location, preferred: preferred, keeper: keeper)
        let agents = [location].readers(among: model.relevantAgents).map(\.name).joined(separator: ", ")
        return VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: AtlasSpace.s) {
                Text(InstructionView.shortPath(location))
                    .lineLimit(1).truncationMode(.middle)
                    .help(location.folder.path)
                Spacer(minLength: 0)
                Text(advice.title)
                    .font(AtlasFont.label)
                    .fixedSize()
                    .help(advice.detail)
                    .accessibilityHint(advice.detail)
                if location.canRemove {
                    Button("Remove Copy…", role: .destructive) {
                        removalRequest = RemovalRequest(skill: skill, location: location)
                    }
                    .buttonStyle(AtlasButtonStyle())
                    .fixedSize()
                    .disabled(working)
                    .help("Move this copy to the Trash")
                }
            }
            if !agents.isEmpty {
                Text(agents).foregroundStyle(AtlasColor.muted).lineLimit(1).help(agents)
            }
        }
        .font(AtlasFont.caption)
    }

    private func copyAdvice(_ location: SkillLocation, preferred: Bool, keeper: SkillLocation?) -> (title: String, detail: String) {
        if let keeper {
            return ("Can Remove", "\(InstructionView.shortPath(keeper)) has the same files and is available to the same agents.")
        }
        if let skip = Skill.matchSkip(location) {
            let title: String = switch skip {
            case .iCloud: "iCloud Copy"
            case .managed: "Keep Managed Copy"
            case .link: "Keep Link"
            case .unreadable: "Keep Unchecked Copy"
            case .unrestorable: "Review Files First"
            }
            return (title, skip.explanation)
        }
        if location.isICloudCopy {
            return ("iCloud Copy", location.isICloudManaged
                ? "Syncs with your other Macs. Replacing it updates them too."
                : "Shared through iCloud Drive while iCloud sync is on.")
        }
        if location.hasLocalModifications {
            return ("Keep Local Edits", "Compare this copy and merge edits you want to preserve.")
        }
        if location.scope == .project {
            return ("Keep Project Copy", "Keep this installation for the agents working in its project.")
        }
        if preferred { return ("Keep Copy", "Keep this installation of the recommended version.") }
        return ("Compare First", "Check that its agents have another copy before removing it.")
    }

    private func cleanupSummary(_ recommendation: SkillVersionRecommendation?) -> String {
        guard let recommendation else { return "Atlas couldn’t read enough files to recommend a version." }
        if recommendation.hasCompetingLocalEdits {
            return "More than one version has local edits. Compare and merge the edits you want to keep."
        }
        if recommendation.removableCopies.isEmpty {
            return "Compare the files before choosing a version. Atlas backs up each copy it replaces."
        }
        return "Copies marked Can Remove have an identical twin. Compare the others first."
    }

    private func reasonText(_ reason: SkillVersionRecommendation.Reason) -> String {
        switch reason {
        case .localEdits: "This version contains local edits worth preserving."
        case .newerVersion: "It’s the newest release."
        case .agentCoverage: "This version supports the most agents."
        case .recentChanges: "It was edited most recently."
        case .comparableCopy: "Start with this version when comparing copies."
        }
    }

    private func title(for group: SkillVersionGroup) -> String {
        let fingerprint = group.fingerprint.suffix(7)
        guard let version = group.manifestVersion, !version.isEmpty else { return "Version \(fingerprint)" }
        if groups.contains(where: { $0.id != group.id && $0.manifestVersion == version }) {
            return "Version \(version) · \(fingerprint)"
        }
        return "Version \(version)"
    }

    private func detail(for group: SkillVersionGroup) -> String {
        var parts = ["\(group.locations.count) \(group.locations.count == 1 ? "copy" : "copies")"]
        if let date = group.modifiedAt {
            parts.append("changed \(AtlasClock.relative(date))")
        }
        if group.locations.contains(where: \.hasLocalModifications) { parts.append("has local edits") }
        return parts.joined(separator: " · ")
    }

    /// Copies outside `group` that Atlas can replace.
    private func replaceable(for group: SkillVersionGroup) -> [SkillLocation] {
        skill.replacementTargets(for: group.representative)
    }

    private var confirmTitle: String {
        guard let group = confirming else { return "" }
        if replaceable(for: group).isEmpty { return "Atlas Can’t Replace the Other Copies" }
        return "Replace Other Copies With \(title(for: group))?"
    }

    private var confirmMessage: String {
        guard let group = confirming else { return "" }
        let replace = replaceable(for: group)
        let skipped = skill.activeLocations.filter { $0.fingerprint != group.fingerprint && Skill.matchSkip($0) != nil }
        var lines: [String] = []
        if replace.isEmpty {
            lines.append("Update or remove them where they’re managed.")
        } else {
            lines.append("Atlas backs up and replaces:")
            lines += replace.map { "• " + InstructionView.shortPath($0) + ($0.isICloudManaged ? " — also updates your other Macs through iCloud" : "") }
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
