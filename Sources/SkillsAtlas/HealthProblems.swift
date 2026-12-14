import AppKit
import AtlasCore
import SwiftUI

/* ─────────────────────────────────────────────────────────
 * HEALTH LIST
 *
 *   ⚠  Settings block has a formatting error        Fix All 3…
 *      Put quotes around the whole value.
 *   ›  figma-canvas   SKILL.md:3             Fix…   Looks OK  ⋯
 *   ›  studio-ops     SKILL.md:3             Fix…   Looks OK  ⋯
 *   ─────────────────────────────────────────────────────────
 *   ⚠  Downloads and runs code
 *
 * One problem, one line per skill. A click on the line opens its
 * details. The columns line up down the whole page, and only what
 * Atlas does itself gets a bordered button.
 * ───────────────────────────────────────────────────────── */

/// What the list's buttons do, handed down from the page.
struct HealthActions {
    let openSkill: (String, InspectorTab?, String?) -> Void
    let openUpdates: () -> Void
    let resolveVersions: (Skill) -> Void
    var fixable: Set<String> = []
    var scriptPins: [String: [HealthScriptPin]] = [:]
    var fix: (HealthItem, URL?) -> Void = { _, _ in }
    var fixAll: ([HealthItem]) -> Void = { _ in }
}

/// A card of problems, each with the skills that have it.
struct HealthProblemList: View {
    let items: [HealthItem]
    let model: LibraryModel
    let actions: HealthActions

    var body: some View {
        let groups = Self.groups(items)
        VStack(alignment: .leading, spacing: 0) {
            ForEach(groups, id: \.first!.id) { group in
                HealthProblem(items: group, model: model, actions: actions)
                if group.first?.id != groups.last?.first?.id {
                    AtlasDivider().padding(.horizontal, AtlasSpace.l)
                }
            }
        }
    }

    /// The same problem in several skills reads once, with the skills under it.
    static func groups(_ items: [HealthItem]) -> [[HealthItem]] {
        let order = Dictionary(uniqueKeysWithValues: HealthItemKind.allCases.enumerated().map { ($1, $0) })
        let sorted = items.sorted {
            $0.severity != $1.severity ? $0.severity > $1.severity
                : (order[$0.kind] ?? 0, $0.title) < (order[$1.kind] ?? 0, $1.title)
        }
        var titles: [String] = []
        var groups: [String: [HealthItem]] = [:]
        for item in sorted {
            let key = "\(item.severity.rawValue)|\(item.kind.rawValue)|\(item.title)"
            if groups[key] == nil { titles.append(key) }
            groups[key, default: []].append(item)
        }
        return titles.compactMap { groups[$0] }
    }
}

private struct HealthProblem: View {
    let items: [HealthItem]
    let model: LibraryModel
    let actions: HealthActions
    @State private var showingAll = false
    private static let limit = 6

    var body: some View {
        VStack(alignment: .leading, spacing: AtlasSpace.xs) {
            header
            VStack(alignment: .leading, spacing: 0) {
                ForEach(showingAll ? items : Array(items.prefix(Self.limit))) { item in
                    HealthRow(item: item, showsAdvice: sharedAdvice == nil, quietFix: together.count > 1, model: model, actions: actions)
                }
                if items.count > Self.limit {
                    Button(showingAll ? "Show Fewer" : "Show All \(items.count)") { showingAll.toggle() }
                        .buttonStyle(AtlasRowButtonStyle())
                        .font(AtlasFont.caption)
                        .foregroundStyle(AtlasColor.muted)
                        .padding(.leading, HealthRow.nameIndent - AtlasSpace.s)
                }
            }
            // The rows' hover reaches past their text; keep the text itself on the title's edge.
            .padding(.horizontal, -AtlasSpace.s)
        }
        .padding(AtlasSpace.l)
        .accessibilityElement(children: .contain)
    }

    /// The advice, when it's the same for every skill.
    private var sharedAdvice: String? {
        let advice = Set(items.map(\.suggestion))
        return advice.count == 1 ? advice.first.flatMap { $0.isEmpty ? nil : $0 } : nil
    }

    /// What Fix All covers. Choosing a version is a decision per skill, so those keep their own buttons.
    private var together: [HealthItem] {
        items.filter { actions.fixable.contains($0.id) && ![.duplicatePackage, .conflictingVersions].contains($0.kind) }
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline, spacing: AtlasSpace.s) {
            SeverityBadge(severity: items[0].severity)
            VStack(alignment: .leading, spacing: 2) {
                Text(atlasMessage: items[0].title).font(AtlasFont.section)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                if let sharedAdvice {
                    Text(atlasMessage: sharedAdvice).font(AtlasFont.caption).foregroundStyle(AtlasColor.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: AtlasSpace.s)
            if together.count > 1 {
                Button(together.count == items.count ? "Fix All \(together.count)…" : "Fix \(together.count) of \(items.count)…") {
                    actions.fixAll(together)
                }
                .buttonStyle(AtlasButtonStyle(prominent: true))
                .fixedSize()
                .help("Preview the changes Atlas can make to these skills")
            } else if items.count > 1, items[0].severity == .info {
                Button("All Look OK") { model.setHealthItems(items, reviewed: true) }
                    .buttonStyle(AtlasButtonStyle())
                    .fixedSize()
                    .help("Hide these \(items.count) notes until the skills change")
            }
        }
    }
}

/// One skill with the problem: one line, and its details under it when opened.
private struct HealthRow: View {
    /// Where names start: the badge's 16 pt and the gap after it.
    static let nameIndent: CGFloat = 16 + AtlasSpace.s

    let item: HealthItem
    /// The advice differs between the skills, so each row has its own.
    let showsAdvice: Bool
    /// Fix All is above, so a row's own Fix steps back.
    let quietFix: Bool
    let model: LibraryModel
    let actions: HealthActions
    @State private var expanded: Bool
    @State private var hovered = false
    @State private var copiedPrompt = false
    /// Critical items waiting for the person to confirm they look OK.
    @State private var confirming: [HealthItem] = []
    @State private var sourceToTrust: String?
    @Environment(\.atlasReduceMotion) private var reduceMotion

    init(item: HealthItem, showsAdvice: Bool, quietFix: Bool, model: LibraryModel, actions: HealthActions) {
        self.item = item
        self.showsAdvice = showsAdvice
        self.quietFix = quietFix
        self.model = model
        self.actions = actions
        _expanded = State(initialValue: item.severity == .critical)
    }

    private var skills: [Skill] {
        let ids = Set(item.skillIDs)
        return model.skills.filter { ids.contains($0.id) }
    }

    private var canFix: Bool { actions.fixable.contains(item.id) }
    private var pinURLs: [URL] {
        Set(actions.scriptPins[item.id]?.map(\.url) ?? []).sorted { $0.absoluteString < $1.absoluteString }
    }

    private var folder: URL? { item.paths.first.map { URL(fileURLWithPath: $0) } }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: AtlasSpace.s) {
                Button { toggle() } label: { line }
                    .buttonStyle(.plain)
                    .accessibilityValue(expanded ? "Expanded" : "Collapsed")
                    .accessibilityHint("Shows the details")
                rowActions
            }
            .frame(minHeight: 38)
            .padding(.leading, AtlasSpace.s)
            .padding(.trailing, AtlasSpace.xs)
            .background(hovered ? AtlasColor.inset : .clear, in: RoundedRectangle(cornerRadius: AtlasRadius.row, style: .continuous))
            .onHover { hovered = $0 }
            note
            if expanded { details }
        }
        .confirmHealthSourceTrust($sourceToTrust, model: model)
        .confirmCriticalOK($confirming, model: model)
    }

    private func toggle() {
        withAnimation(reduceMotion ? nil : AtlasMotion.disclosure) { expanded.toggle() }
    }

    private var line: some View {
        HStack(spacing: AtlasSpace.s) {
            Image(systemName: "chevron.right")
                .font(AtlasIcon.disclosure)
                .foregroundStyle(AtlasColor.muted)
                .rotationEffect(.degrees(expanded ? 90 : 0))
                .frame(width: 16)
                .accessibilityHidden(true)
            Text(name).font(AtlasFont.label).lineLimit(1).truncationMode(.middle)
            Text(place).font(AtlasFont.caption).foregroundStyle(AtlasColor.muted).lineLimit(1).truncationMode(.middle)
                .layoutPriority(-1)
            Spacer(minLength: AtlasSpace.s)
        }
        .frame(maxWidth: .infinity, minHeight: 38, alignment: .leading)
        .contentShape(Rectangle())
    }

    /// The skill, or the folder when it isn't about one.
    private var name: String {
        let names = skills.map(\.displayName)
        if !names.isEmpty { return names.count <= 2 ? names.joined(separator: ", ") : "\(names[0]) and \(names.count - 1) more" }
        return item.paths.first.map { abbreviatedPath(URL(fileURLWithPath: $0)) } ?? item.title
    }

    /// Where the problem is, in a few words.
    private var place: String {
        if item.paths.count > 1 { return "\(item.paths.count) folders" }
        if item.findings.count > 1 { return "\(item.findings.count) findings" }
        guard let finding = item.findings.first, let file = finding.file else { return "" }
        return finding.line.map { "\(file):\($0)" } ?? file
    }

    /// What a row needs said without opening it: advice of its own, who owns the file, a copied prompt.
    @ViewBuilder
    private var note: some View {
        let text = copiedPrompt ? "Copied. Paste it into Claude Code, Codex or another agent."
            : managedNote ?? (showsAdvice && !canFix && !item.suggestion.isEmpty ? item.suggestion : nil)
        if let text {
            Text(atlasMessage: text).font(AtlasFont.caption).foregroundStyle(AtlasColor.muted)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.leading, Self.nameIndent + AtlasSpace.s)
                .padding(.bottom, AtlasSpace.s)
        }
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: AtlasSpace.m) {
            if item.findings.isEmpty, !item.explanation.isEmpty {
                Text(atlasMessage: item.explanation).font(AtlasFont.caption).foregroundStyle(AtlasColor.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ForEach(item.findings) { finding in
                FindingRow(finding: finding, folder: folder,
                           compact: item.findings.count == 1 && finding.title == item.title && finding.suggestion == item.suggestion)
            }
            if item.paths.count > 1 {
                ForEach(item.paths, id: \.self) { path in
                    HStack {
                        Text((path as NSString).abbreviatingWithTildeInPath)
                            .font(AtlasFont.mono).copyable(path)
                            .lineLimit(1).truncationMode(.middle)
                        Spacer(minLength: AtlasSpace.xs)
                        RevealButton(url: URL(fileURLWithPath: path))
                    }
                }
            }
        }
        .padding(AtlasSpace.m)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(AtlasColor.inset, in: RoundedRectangle(cornerRadius: AtlasRadius.row, style: .continuous))
        .padding(.leading, Self.nameIndent + AtlasSpace.s)
        .padding(.trailing, AtlasSpace.s)
        .padding(.bottom, AtlasSpace.s)
    }

    // MARK: Actions

    private var rowActions: some View {
        HStack(spacing: 2) {
            mainAction
            // Critical findings are read first: theirs is in the menu, and asks.
            if item.severity < .critical, !item.findings.isEmpty {
                Button("Looks OK") { model.setHealthItems([item], reviewed: true) }
                    .buttonStyle(AtlasRowButtonStyle())
                    .foregroundStyle(AtlasColor.muted)
                    .help("Hide this until the skill changes")
                    .accessibilityLabel("\(name) looks OK")
            }
            moreActions
        }
        .font(AtlasFont.label)
        .fixedSize()
    }

    @ViewBuilder
    private var mainAction: some View {
        if pinURLs.count > 1 {
            Menu("Pin Script…") {
                ForEach(pinURLs, id: \.self) { url in Button(url.absoluteString) { actions.fix(item, url) } }
            }
            .help("Choose which script to download and preview")
        } else if let url = pinURLs.first {
            Button("Pin Script…") { actions.fix(item, url) }
                .buttonStyle(AtlasButtonStyle())
                .padding(.trailing, AtlasSpace.xs)
                .help("Download the script to preview a local copy")
        } else if item.kind == .conflictingVersions, let skill = skills.first {
            Button("Review Versions…") { actions.resolveVersions(skill) }
                .buttonStyle(AtlasButtonStyle())
                .accessibilityLabel("Review versions of \(name)")
        } else if canFix {
            let button = Button(item.kind == .duplicatePackage ? "Keep One Copy…" : "Fix…") { actions.fix(item, nil) }
                .help("Preview the changes Atlas can make to fix this")
                .accessibilityLabel("Fix \(name)")
            if quietFix {
                button.buttonStyle(AtlasRowButtonStyle())
            } else {
                button.buttonStyle(AtlasButtonStyle()).padding(.trailing, AtlasSpace.xs)
            }
        } else if let action = recommendedAction {
            Button(action.title, action: action.perform)
                .buttonStyle(AtlasRowButtonStyle())
                .accessibilityLabel("\(action.title) \(name)")
        }
    }

    private var moreActions: some View {
        Menu {
            if canFix && item.kind == .conflictingVersions {
                Button("Keep One Copy…") { actions.fix(item, nil) }
            } else if canFix || !pinURLs.isEmpty, let action = recommendedAction {
                Button(action.title, action: action.perform)
            }
            if let skill = skills.first { Button("Open Skill") { actions.openSkill(skill.id, nil, affectedLocation?.id) } }
            if let folder {
                Button("Reveal in Finder") { NSWorkspace.shared.activateFileViewerSelecting([folder]) }
            }
            if let skill = skills.first, let location = affectedLocation, location.canRemove,
               [.securityFindings, .invalidManifest, .missingMetadata, .unsupportedConfiguration, .cacheOnly].contains(item.kind) {
                Button("Move Copy to Trash…") { model.reviewRemoval(of: skill, location: location) }
            }
            Divider()
            ForEach(untrustedSources, id: \.self) { source in
                Button("Trust \(source)…") { sourceToTrust = source }
            }
            if let prompt = item.agentPrompt {
                Button("Copy Prompt for an Agent") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(prompt, forType: .string)
                    copiedPrompt = true
                }
            }
            Button("Looks OK") {
                if item.severity == .critical { confirming = [item] } else { model.setHealthItems([item], reviewed: true) }
            }
        } label: {
            Image(systemName: "ellipsis")
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .frame(width: 28, height: 28)
        .help("More actions")
        .accessibilityLabel("More actions for \(name)")
    }

    private var untrustedSources: [String] {
        guard item.kind == .securityFindings else { return [] }
        let sources = skills.flatMap(\.locations).filter { item.paths.contains($0.folder.path) }.compactMap(\.provenance)
        return Set(sources).subtracting(model.trustedHealthSources).sorted()
    }

    private var affectedLocation: SkillLocation? {
        skills.lazy.flatMap(\.locations).first { item.paths.contains($0.folder.path) }
    }

    /// The copy to edit: the first the person owns outright. An item can list a link to it first, or
    /// only links to it.
    private var editableLocation: SkillLocation? {
        let copies = skills.flatMap(\.locations)
        let affected = copies.filter { item.paths.contains($0.folder.path) }
        let originals = Set(affected.filter(\.linked).map(\.resolvedFolder))
        return affected.first(where: \.canBeFixedByAtlas)
            ?? copies.first { $0.canBeFixedByAtlas && originals.contains($0.resolvedFolder) }
    }

    /// Where to fix a skill file Atlas can't edit, because its owner would overwrite the change.
    private var managedNote: String? {
        guard [.invalidManifest, .missingMetadata, .missingReferencedFile].contains(item.kind),
              editableLocation == nil, let location = affectedLocation else { return nil }
        return switch location.attribution {
        case .plugin(let agent), .cache(let agent):
            "This skill comes from a \(agent == .gemini ? "Gemini CLI extension" : "\(agent.name) plugin"). Update it or tell its author, since an update would replace your edit."
        case .account(let agent):
            "\(agent.name) syncs this skill from your account. Fix it there, since the next sync would replace your edit."
        case .builtIn(let agent):
            "This skill is built into \(agent.name). A fix has to come with an update to \(agent.name)."
        default: nil
        }
    }

    private var recommendedAction: (title: String, perform: () -> Void)? {
        switch item.kind {
        case .duplicatePackage, .nameCollision:
            break  // The copies are in the row's details.
        case .conflictingVersions:
            if let skill = skills.first {
                let title = skill.versionGroups.count > 1 ? "Resolve Versions" : "Review Copies"
                return (title, { actions.resolveVersions(skill) })
            }
        case .securityFindings:
            if let skill = skills.first, let location = affectedLocation {
                return ("Review", { actions.openSkill(skill.id, .security, location.id) })
            }
        case .invalidManifest, .missingMetadata, .missingReferencedFile, .manifestSuggestions:
            if let location = editableLocation {
                return ("Edit…", { model.edit(location) })
            }
            // The original of a linked copy, outside the folders Atlas scans.
            if let location = affectedLocation, location.linked, [.personal, .project].contains(location.scope) {
                return ("Reveal Original", {
                    NSWorkspace.shared.activateFileViewerSelecting([location.resolvedFolder.appending(path: "SKILL.md")])
                })
            }
        case .oversizedPackage:
            if let skill = skills.first, let location = affectedLocation {
                return ("Review Files", { actions.openSkill(skill.id, .files, location.id) })
            }
        case .cacheOnly:
            if let folder { return ("Install Copy…", { model.reviewImport(folder: folder) }) }
        case .outdated:
            return ("Open Updates", actions.openUpdates)
        case .brokenLink, .unreadableFolder, .historyProblem, .unsupportedConfiguration:
            break
        }
        return nil
    }
}

/// A folded section at the end of the page. Every one looks and opens the same way.
struct HealthFold<Content: View>: View {
    let title: String
    let icon: String
    let trailing: String
    @Binding var isExpanded: Bool
    @ViewBuilder let content: Content
    @Environment(\.atlasReduceMotion) private var reduceMotion

    var body: some View {
        AtlasCard {
            VStack(alignment: .leading, spacing: 0) {
                Button {
                    withAnimation(reduceMotion ? nil : AtlasMotion.disclosure) { isExpanded.toggle() }
                } label: {
                    HStack(spacing: AtlasSpace.s) {
                        Image(systemName: icon).frame(width: 16).foregroundStyle(AtlasColor.muted).accessibilityHidden(true)
                        Text(title).font(AtlasFont.section)
                        Spacer()
                        Text(trailing).font(AtlasFont.caption).foregroundStyle(AtlasColor.muted).monospacedDigit()
                        Image(systemName: "chevron.right")
                            .font(AtlasIcon.disclosure)
                            .foregroundStyle(AtlasColor.muted)
                            .rotationEffect(.degrees(isExpanded ? 90 : 0))
                            .accessibilityHidden(true)
                    }
                    .padding(AtlasSpace.l)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(.isHeader)
                .accessibilityValue(isExpanded ? "Expanded" : "Collapsed")
                if isExpanded { content.transition(.opacity) }
            }
        }
    }
}
