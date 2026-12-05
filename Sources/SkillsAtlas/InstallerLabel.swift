import AtlasCore
import SwiftUI

// Who installed a skill. Which agents load it is a different question: AgentStrip and the agent
// pages answer that one.

extension SkillInstallAttribution {
    /// A few words for a list row, beside the installer's mark.
    var shortLabel: String {
        switch self {
        case .atlas, .atlasManaged, .skillsCLI, .githubCLI, .iCloud: installer.name
        case .plugin(let agent): agent == .gemini ? "\(agent.name) extension" : "\(agent.name) plugin"
        case .cache(let agent): "\(agent.name) cache"
        case .builtIn, .account: caption(linked: false)
        }
    }

    func caption(linked: Bool) -> String {
        switch self {
        case .atlas: linked ? "Original installed by Skills Atlas" : "Installed by Skills Atlas"
        case .atlasManaged: linked ? "Original managed by Skills Atlas" : "Managed by Skills Atlas"
        case .skillsCLI: linked ? "Original installed by Skills CLI" : "Installed by Skills CLI"
        case .githubCLI: linked ? "Original installed by GitHub CLI" : "Installed by GitHub CLI"
        case .iCloud: linked ? "Original restored from iCloud" : "Restored from iCloud"
        case .plugin(let agent): agent == .gemini ? "Provided by a Gemini CLI extension" : "Provided by a \(agent.name) plugin"
        case .cache(let agent): "Cached by \(agent.name). This copy may be inactive."
        case .builtIn(let agent): "Built into \(agent.name)"
        case .account(let agent): "Synced by \(agent.name)"
        }
    }
}

/// Who installed some copies of one skill. Nil when nothing on this Mac records it.
struct InstallSummary {
    /// Each installer once, agents first.
    let installers: [SkillInstaller]
    /// How the first installer's copy got here.
    private let attribution: SkillInstallAttribution

    init?(_ copies: [SkillLocation]) {
        let attributions = copies.compactMap(\.attribution)
        let installers = Set(attributions.map(\.installer)).sorted()
        guard let attribution = attributions.first(where: { $0.installer == installers.first }) else { return nil }
        self.installers = installers
        self.attribution = attribution
    }

    var shortLabel: String { attribution.shortLabel }

    var sentence: String {
        installers.count == 1 ? attribution.caption(linked: false)
            : "Installed by \(installers.map(\.name).formatted(.list(type: .and)))"
    }
}

extension LibraryFilter {
    /// The copies a list speaks for: an agent, project or plugin cache page's own, otherwise the
    /// skill's active ones.
    func shownCopies(of skill: Skill) -> [SkillLocation] {
        isScoped || self == .cache ? skill.locations.filter(includesLocation) : skill.activeLocations
    }
}

/// Narrows a list to what one installer put there.
enum InstallerFilter: Hashable {
    case anyone, by(SkillInstaller), noRecord

    var title: String {
        switch self {
        case .anyone: "Anyone"
        case .by(let installer): installer.name
        case .noRecord: "No Record"
        }
    }

    func includes(_ install: InstallSummary?) -> Bool {
        switch self {
        case .anyone: true
        case .by(let installer): install?.installers.contains(installer) == true
        case .noRecord: install == nil
        }
    }

    /// An installer a list can be narrowed to, and how many of its skills match.
    struct Option {
        let filter: InstallerFilter
        let count: Int
    }
}

/// The installer filter belongs to the page it was chosen on, so another page never opens narrowed.
struct InstallerSelection {
    private var page = LibraryFilter.all
    private var filter = InstallerFilter.anyone

    subscript(page: LibraryFilter) -> InstallerFilter {
        get { page == self.page ? filter : .anyone }
        set {
            self.page = page
            filter = newValue
        }
    }

    /// Opening a page drops what another page was narrowed to.
    mutating func leave(for page: LibraryFilter) {
        if page != self.page { self[page] = .anyone }
    }
}

/// The installer's logo or symbol, the size of an agent logo.
struct InstallerMark: View {
    let installer: SkillInstaller
    var help: String?

    var body: some View {
        Group {
            switch installer {
            case .agent(let agent): AgentLogo(agent: agent, help: help)
            case .atlas, .skillsCLI, .githubCLI, .iCloud: Self.image(for: installer).font(AtlasFont.caption)
            }
        }
        .frame(width: AgentLogo.side, height: AgentLogo.side)
        .accessibilityHidden(true)
    }

    /// Also for menus, which draw images at their own size.
    static func image(for installer: SkillInstaller) -> Image {
        switch installer {
        case .agent(let agent): AgentLogo.menuImage(for: agent)
        case .atlas: Image(nsImage: MenuBarOrb.image(alert: false, points: Int(AgentLogo.side)))
        case .skillsCLI: Image(systemName: "terminal")
        case .githubCLI: Image(systemName: "chevron.left.forwardslash.chevron.right")
        case .iCloud: Image(systemName: "icloud")
        }
    }
}

/// A quiet line naming who installed a skill. `more` counts installers the text leaves out.
struct InstallerLabel: View {
    let installers: [SkillInstaller]
    let text: String
    var more = 0
    let help: String

    var body: some View {
        HStack(spacing: AtlasSpace.xs) {
            ForEach(installers) { InstallerMark(installer: $0, help: help) }
            Text(text)
            if more > 0 { Text("+\(more)").monospacedDigit().fixedSize() }
        }
        .lineLimit(1)
        .font(AtlasFont.caption)
        .foregroundStyle(AtlasColor.muted)
        .help(help)
    }
}

/// Above a narrowed list: who it's narrowed to, and one click to clear it.
struct InstallerFilterBar: View {
    let filter: InstallerFilter
    let clear: () -> Void

    private var text: String {
        if case .by(let installer) = filter { "Installed by \(installer.name)" } else { "No install record" }
    }

    var body: some View {
        HStack(spacing: AtlasSpace.s) {
            if case .by(let installer) = filter { InstallerMark(installer: installer) }
            Text(text).font(AtlasFont.compactLabel).lineLimit(1).help(text)
            Spacer(minLength: 0)
            Button(action: clear) {
                Label("Clear Filter", systemImage: "xmark.circle.fill")
                    .labelStyle(.iconOnly)
                    .foregroundStyle(AtlasColor.muted)
                    .frame(width: 24, height: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Show skills installed by anyone")
        }
        .padding(.leading, AtlasSpace.s)
        .padding(.trailing, 2)
        .padding(.vertical, 2)
        .background(AtlasColor.fill, in: RoundedRectangle(cornerRadius: AtlasRadius.control, style: .continuous))
    }
}

/// An icon menu in the list's header. `value` is the current choice, for VoiceOver.
struct ListHeaderMenu<Content: View>: View {
    let title: String
    let icon: String
    let value: String
    let help: String
    @ViewBuilder let content: Content

    var body: some View {
        Menu { content } label: {
            Label(title, systemImage: icon).labelStyle(.iconOnly)
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .accessibilityValue(value)
        .help(help)
    }
}
