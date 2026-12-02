import AppKit
import AtlasCore
import SwiftUI

/* ─────────────────────────────────────────────────────────
 * WHAT'S NEW STORYBOARD
 *
 * Opens once after an update, and from Help → What's New.
 *
 *    0ms   heading, highlights and notes come in (fade, 8 pt up, 45 ms apart)
 *  700ms   first renamed agent: its old name gives way to the new one
 *  880ms   second one
 *
 * The rename is the one thing worth watching, so nothing else moves
 * after it. Reduce Motion: everything is there from the start.
 * ───────────────────────────────────────────────────────── */
private enum WhatsNewMotion {
    static let entrance = Animation.spring(duration: 0.45, bounce: 0)
    static let entranceStep = 0.045
    static let travel: CGFloat = 8
    static let rename = Animation.spring(duration: 0.4, bounce: 0)
    static let renameDelay = 0.7
    static let renameStep = 0.18
}

/// The notes to show, newest first.
struct WhatsNew: Identifiable {
    /// One version, with its Markdown and date worked out once rather than on every redraw.
    struct Entry: Identifiable {
        struct Group: Identifiable {
            let title: String
            let items: [AttributedString]
            var id: String { title }
        }

        let version: String?
        let date: String?
        let groups: [Group]
        let highlights: ReleaseHighlights?
        var id: String { version ?? "Unreleased" }

        init(_ notes: ReleaseNotes, highlights: ReleaseHighlights?) {
            version = notes.version
            date = notes.date.flatMap { try? Date($0, strategy: .iso8601.year().month().day()) }
                .map { $0.formatted(Date.FormatStyle(date: .long, time: .omitted, timeZone: .gmt)) }
            groups = notes.groups.map { Group(title: $0.title, items: $0.items.map(Self.styled)) }
            self.highlights = highlights
        }

        /// Where relative links in the changelog lead.
        private static let repository = URL(string: "https://github.com/August-Office/skills-atlas/blob/main/")

        /// Names in bold and code stand out from the sentence round them.
        private static func styled(_ markdown: String) -> AttributedString {
            let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
            guard var text = try? AttributedString(markdown: markdown, options: options, baseURL: repository) else { return AttributedString(markdown) }
            for run in text.runs {
                guard let intent = run.inlinePresentationIntent else { continue }
                if intent.contains(.code) {
                    text[run.range].font = AtlasFont.mono
                    text[run.range].foregroundColor = AtlasColor.ink
                } else if intent.contains(.stronglyEmphasized) {
                    text[run.range].font = AtlasFont.label
                    text[run.range].foregroundColor = AtlasColor.ink
                }
                text[run.range].inlinePresentationIntent = nil
            }
            return text
        }
    }

    let id = UUID()
    let entries: [Entry]

    private static let recordKey = "whatsNewVersion"

    /// Nil outside the packaged app, where What's New doesn't open on its own.
    private static var currentVersion: String? {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String
    }

    /// The notes to open at launch after an update, if there are any. Anything else counts as dealt
    /// with, so a first launch never shows them later.
    static func atLaunch(tourSeen: Bool, isAutomated: Bool) -> WhatsNew? {
        let saved = UserDefaults.standard.string(forKey: recordKey)
        if let current = currentVersion,
           let since = WhatsNewRecord.showsChangesSince(saved: saved, current: current, tourSeen: tourSeen, isAutomated: isAutomated) {
            let all = bundledReleases()
            let new = ReleaseNotes.since(since, through: current, in: all)
            if !new.isEmpty { return WhatsNew(new, of: all) }
        }
        if !isAutomated { markSeen() }
        return nil
    }

    /// Every version's notes, for the Help menu.
    static func all() -> WhatsNew? {
        let all = bundledReleases()
        return all.isEmpty ? nil : WhatsNew(all, of: all)
    }

    static func markSeen() {
        let saved = UserDefaults.standard.string(forKey: recordKey)
        guard let version = WhatsNewRecord.saving(saved: saved, current: currentVersion), version != saved else { return }
        UserDefaults.standard.set(version, forKey: recordKey)
    }

    init(_ releases: [ReleaseNotes], of all: [ReleaseNotes]) {
        entries = releases.map { Entry($0, highlights: ReleaseHighlights.of($0, in: all)) }
    }

    /// CHANGELOG.md, which the app ships. A released app leaves out notes for what isn't in it yet.
    private static func bundledReleases() -> [ReleaseNotes] {
        var file = Bundle.main.url(forResource: "CHANGELOG", withExtension: "md")
        #if DEBUG
        if file == nil {
            file = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
                .deletingLastPathComponent().appending(path: "CHANGELOG.md")
        }
        #endif
        guard let file, let text = try? String(contentsOf: file, encoding: .utf8) else { return [] }
        let releases = ReleaseNotes.parse(text)
        #if DEBUG
        return releases
        #else
        return releases.filter { $0.version != nil }
        #endif
    }
}

struct WhatsNewSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.atlasReduceMotion) private var reduceMotion
    let content: WhatsNew
    @State private var entered = false
    /// Renames whose old name has given way to the new one.
    @State private var renamed = 0

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: AtlasSpace.page) {
                    ForEach(Array(content.entries.enumerated()), id: \.element.id) { index, entry in
                        release(entry, isNewest: index == 0)
                    }
                }
                .padding(AtlasSpace.sheet)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            AtlasDivider()
            HStack {
                Spacer()
                Button("Continue") { dismiss() }
                    .buttonStyle(AtlasButtonStyle(prominent: true))
                    .keyboardShortcut(.defaultAction)
            }
            .padding(.horizontal, AtlasSpace.sheet)
            .padding(.vertical, AtlasSpace.l)
        }
        .font(AtlasFont.body)
        .foregroundStyle(AtlasColor.ink)
        .tint(AtlasColor.ink)
        .frame(width: 560, height: 600)
        .background(AtlasColor.canvas)
        .background {
            // Esc closes it too; there's nothing to lose.
            Button("Close") { dismiss() }
                .keyboardShortcut(.cancelAction)
                .opacity(0)
                .accessibilityHidden(true)
        }
        .task { await play() }
    }

    private func play() async {
        WhatsNew.markSeen()
        let renames = content.entries.first?.highlights?.renames.count ?? 0
        entered = true
        guard !reduceMotion else {
            renamed = renames
            return
        }
        try? await Task.sleep(for: .seconds(WhatsNewMotion.renameDelay))
        for _ in 0..<renames {
            guard !Task.isCancelled else { return }
            withAnimation(WhatsNewMotion.rename) { renamed += 1 }
            try? await Task.sleep(for: .seconds(WhatsNewMotion.renameStep))
        }
    }

    // MARK: One version

    private func release(_ entry: WhatsNew.Entry, isNewest: Bool) -> some View {
        VStack(alignment: .leading, spacing: AtlasSpace.xl) {
            VStack(alignment: .leading, spacing: AtlasSpace.xs) {
                if isNewest {
                    Text("What’s New").atlasTitle().accessibilityAddTraits(.isHeader)
                    Text(versionLine(entry)).foregroundStyle(AtlasColor.muted)
                } else {
                    AtlasDivider().padding(.bottom, AtlasSpace.l)
                    Text(entry.id).atlasHeading().accessibilityAddTraits(.isHeader)
                    if let date = entry.date { Text(date).font(AtlasFont.caption).foregroundStyle(AtlasColor.muted) }
                }
            }
            .modifier(part(0, isNewest))

            if let highlights = entry.highlights {
                WhatsNewHighlights(highlights: highlights, renamed: isNewest ? renamed : highlights.renames.count)
                    .modifier(part(1, isNewest))
            }
            VStack(alignment: .leading, spacing: AtlasSpace.xl) {
                ForEach(entry.groups) { group in
                    VStack(alignment: .leading, spacing: AtlasSpace.m) {
                        Text(group.title).font(AtlasFont.section).accessibilityAddTraits(.isHeader)
                        ForEach(Array(group.items.enumerated()), id: \.offset) { _, item in
                            Text(item)
                                .lineSpacing(3)
                                .foregroundStyle(AtlasColor.muted)
                                .textSelection(.enabled)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }
            .modifier(part(entry.highlights == nil ? 1 : 2, isNewest))
        }
    }

    private func part(_ index: Int, _ isNewest: Bool) -> WhatsNewPart {
        WhatsNewPart(index: index, entered: entered || !isNewest, reduceMotion: reduceMotion)
    }

    private func versionLine(_ entry: WhatsNew.Entry) -> String {
        ["Skills Atlas \(entry.version ?? "next version")", entry.date].compactMap { $0 }.joined(separator: " · ")
    }
}

private struct WhatsNewPart: ViewModifier {
    let index: Int
    let entered: Bool
    let reduceMotion: Bool

    func body(content: Content) -> some View {
        content
            .opacity(entered ? 1 : 0)
            .offset(y: entered || reduceMotion ? 0 : WhatsNewMotion.travel)
            .animation(reduceMotion ? nil : WhatsNewMotion.entrance.delay(Double(index) * WhatsNewMotion.entranceStep), value: entered)
    }
}

/// Renamed agents, then new ones, with their logos.
private struct WhatsNewHighlights: View {
    let highlights: ReleaseHighlights
    let renamed: Int

    private let columns = [GridItem(.flexible(), alignment: .leading), GridItem(.flexible(), alignment: .leading)]

    var body: some View {
        AtlasCard(fill: AtlasColor.inset) {
            VStack(alignment: .leading, spacing: 0) {
                if !highlights.renames.isEmpty {
                    section("New Names") {
                        LazyVGrid(columns: columns, alignment: .leading, spacing: AtlasSpace.m) {
                            ForEach(Array(highlights.renames.enumerated()), id: \.offset) { index, rename in
                                renameCell(rename, done: index < renamed)
                            }
                        }
                    }
                }
                if !highlights.newAgents.isEmpty {
                    if !highlights.renames.isEmpty { AtlasDivider().padding(.horizontal, AtlasSpace.l) }
                    section("New Agents") {
                        LazyVGrid(columns: columns, alignment: .leading, spacing: AtlasSpace.m) {
                            ForEach(highlights.newAgents) { agent in
                                HStack(spacing: AtlasSpace.s) {
                                    AgentLogo(agent: agent)
                                    Text(agent.name).font(AtlasFont.label)
                                }
                                .accessibilityElement(children: .combine)
                            }
                        }
                    }
                }
            }
        }
    }

    private func section(_ title: String, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: AtlasSpace.m) {
            Text(title).font(AtlasFont.caption).foregroundStyle(AtlasColor.muted).accessibilityAddTraits(.isHeader)
            content()
        }
        .padding(AtlasSpace.l)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func renameCell(_ rename: ReleaseHighlights.Rename, done: Bool) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: AtlasSpace.s) {
            AgentLogo(agent: rename.agent)
                .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 4 }
            VStack(alignment: .leading, spacing: 2) {
                // Both names hold their place, so nothing moves when one gives way to the other.
                ZStack(alignment: .leading) {
                    name(rename.old, shown: !done)
                    name(rename.agent.name, shown: done)
                }
                Text("Was \(rename.old)")
                    .font(AtlasFont.caption)
                    .foregroundStyle(AtlasColor.muted)
                    .opacity(done ? 1 : 0)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(rename.agent.name), was \(rename.old)")
    }

    private func name(_ text: String, shown: Bool) -> some View {
        Text(text)
            .font(AtlasFont.label)
            .blur(radius: shown ? 0 : 3)
            .opacity(shown ? 1 : 0)
    }
}

#if DEBUG
extension WhatsNew {
    /// Fixed notes, so a screenshot doesn't change with every line of the changelog.
    static var sample: WhatsNew {
        let releases = ReleaseNotes.parse("""
        ## [0.3.0] - 2026-06-01
        ### Added
        - **Five more agents:** OpenClaw, Warp, Crush, Kilo Code and Junie. The ones on your Mac appear in the sidebar.
        ### Changed
        - **Cursor is now Grok Build, and Windsurf is Devin.** Their makers renamed them, so Atlas did too. Your skills and settings stay where they are.
        ### Fixed
        - **Connecting Devin** in **Settings → MCP** writes to `~/.config/devin/mcp_config.json`, the file Devin reads.
        ## [0.2.0] - 2026-05-01
        ### Added
        - **Welcome Tour** opens once for everyone.
        """)
        return WhatsNew(releases, of: releases)
    }
}
#endif
