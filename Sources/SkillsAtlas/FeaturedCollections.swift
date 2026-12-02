import AtlasCore
import SwiftUI

/// Well-known open-source skill collections on GitHub, shown on Home. Atlas ships only their
/// addresses, never their skills: choosing one lists it through Install From a Source, and nothing
/// is downloaded until the person reviews a skill.
struct FeaturedCollection: Identifiable, Hashable {
    let owner: String
    let repo: String
    let title: String
    let summary: String
    /// The repository's licence. Nil when each skill carries its own, which the card says.
    let licence: String?

    var id: String { "\(owner)/\(repo)" }
    var address: String { "https://github.com/\(owner)/\(repo)" }

    static let all: [FeaturedCollection] = [
        .init(owner: "mattpocock", repo: "skills", title: "Matt Pocock’s Skills",
              summary: "Everyday engineering skills from his own setup.", licence: "MIT"),
        .init(owner: "obra", repo: "superpowers", title: "Superpowers",
              summary: "A complete workflow: planning, TDD, debugging and review.", licence: "MIT"),
        .init(owner: "anthropics", repo: "skills", title: "Anthropic Skills",
              summary: "Official examples: documents, design, building MCP servers.", licence: nil),
        .init(owner: "addyosmani", repo: "agent-skills", title: "Agent Skills",
              summary: "Production engineering: performance, accessibility, testing.", licence: "MIT"),
        .init(owner: "emilkowalski", repo: "skills", title: "Emil Kowalski’s Skills",
              summary: "Animation and interface craft for designers and engineers.", licence: "MIT"),
        .init(owner: "vercel-labs", repo: "agent-skills", title: "Vercel Agent Skills",
              summary: "Web design guidelines, React and Next.js.", licence: nil),
        .init(owner: "wshobson", repo: "agents", title: "Agents & Plugins",
              summary: "A large set of agents, plugins and skills across stacks.", licence: "MIT"),
        .init(owner: "microsoft", repo: "skills", title: "Microsoft Skills",
              summary: "Skills for Microsoft SDKs and Azure.", licence: "MIT"),
    ]
}

/// Home's Featured Collections: a grid of cards. Choosing one lists the collection under Install
/// From a Source; a card says how many of its skills are already on this Mac.
struct FeaturedCollectionsSection: View {
    let model: LibraryModel
    /// Called after a collection starts listing, so Home can scroll to the listing.
    let browse: () -> Void
    @State private var browser = SourceBrowser.shared

    var body: some View {
        let installed = Self.installedCounts(model.skills)
        VStack(alignment: .leading, spacing: AtlasSpace.m) {
            HStack(alignment: .firstTextBaseline) {
                Text("Featured Collections")
                    .font(AtlasFont.section)
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                Text("Open-source skills on GitHub")
                    .font(AtlasFont.caption)
                    .foregroundStyle(AtlasColor.muted)
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 260), spacing: AtlasSpace.s)], spacing: AtlasSpace.s) {
                ForEach(FeaturedCollection.all) { collection in
                    card(collection, installed: installed[collection.id.lowercased(), default: 0])
                }
            }
        }
    }

    private func card(_ collection: FeaturedCollection, installed: Int) -> some View {
        let listing = browser.listingWorking && browser.address == collection.address
        return Button { open(collection) } label: {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Text(collection.title)
                        .font(AtlasFont.rowTitle)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    if listing {
                        ProgressView().controlSize(.mini).accessibilityLabel("Listing")
                    } else {
                        Image(systemName: "arrow.right")
                            .font(AtlasIcon.chevron)
                            .foregroundStyle(AtlasColor.muted)
                            .accessibilityHidden(true)
                    }
                }
                Text(collection.summary)
                    .font(AtlasFont.caption)
                    .foregroundStyle(AtlasColor.muted)
                    .lineLimit(2, reservesSpace: true)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 6) {
                    Text(collection.id).font(AtlasFont.mono)
                    Text("·").accessibilityHidden(true)
                    Text(collection.licence ?? "Mixed licences")
                        .help(collection.licence == nil
                              ? "Each skill in this collection carries its own licence. Check it when you review the skill."
                              : "\(collection.licence!) licence")
                    if installed > 0 {
                        Text("·").accessibilityHidden(true)
                        Text("\(installed) installed")
                    }
                }
                .font(AtlasFont.metadata)
                .foregroundStyle(AtlasColor.muted)
                .lineLimit(1)
            }
            .padding(AtlasSpace.m)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(RoundedRectangle(cornerRadius: AtlasRadius.tile, style: .continuous))
        }
        .buttonStyle(CollectionCardStyle())
        .disabled(browser.listingWorking || browser.staging != nil)
        .help("List the skills in \(collection.id)")
        .accessibilityLabel(collection.title)
        .accessibilityValue([collection.summary, collection.licence ?? "mixed licences",
                             installed > 0 ? "\(installed) installed" : nil].compactMap { $0 }.joined(separator: ", "))
        .accessibilityHint("Lists the collection’s skills under Install From a Source")
    }

    private func open(_ collection: FeaturedCollection) {
        browser.address = collection.address
        Task { await browser.listAddress() }
        browse()
    }

    /// Skills on this Mac installed from each collection, keyed by lowercased owner/repo.
    static func installedCounts(_ skills: [Skill]) -> [String: Int] {
        var counts: [String: Int] = [:]
        for skill in skills where !skill.isCacheOnly {
            let sources = Set(skill.locations.compactMap { location -> String? in
                // Provenance is already `github.com/owner/repo` in lower case; parsing it again costs two regexes a copy.
                if let provenance = location.provenance {
                    return provenance.hasPrefix("github.com/") ? String(provenance.dropFirst("github.com/".count)) : nil
                }
                return location.directorySkill.flatMap { GitHubReference($0.source) }.map { "\($0.owner)/\($0.repo)".lowercased() }
            })
            for source in sources { counts[source, default: 0] += 1 }
        }
        return counts
    }
}

/// A tile that lifts its fill on hover and settles on press, like the app's row buttons.
private struct CollectionCardStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        Card(configuration: configuration)
    }

    private struct Card: View {
        @Environment(\.isEnabled) private var enabled
        @Environment(\.isFocused) private var focused
        @State private var hovered = false
        let configuration: Configuration

        var body: some View {
            let shape = RoundedRectangle(cornerRadius: AtlasRadius.tile, style: .continuous)
            let pressed = enabled && configuration.isPressed
            configuration.label
                .foregroundStyle(AtlasColor.ink)
                .background {
                    shape.fill(pressed ? AtlasColor.selected : (enabled && hovered ? AtlasColor.fill : AtlasColor.inset))
                        .animation(AtlasMotion.hover(hovered), value: hovered)
                }
                .overlay(shape.strokeBorder(focused ? AtlasColor.focus : .clear).allowsHitTesting(false))
                .atlasPressScale(pressed, to: 0.98)
                .opacity(enabled ? 1 : 0.6)
                .onHover { hovered = $0 }
        }
    }
}
