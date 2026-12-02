import Foundation

/// One version's section of CHANGELOG.md.
public struct ReleaseNotes: Identifiable, Equatable, Sendable {
    public struct Group: Identifiable, Equatable, Sendable {
        /// "Added", "Changed" or "Fixed".
        public let title: String
        /// Inline Markdown, one per bullet.
        public let items: [String]
        public var id: String { title }
    }

    /// Nil for the section that hasn't been released yet.
    public let version: String?
    public let date: String?
    public let groups: [Group]
    public var id: String { version ?? "Unreleased" }

    /// Reads a changelog in the Keep a Changelog format, newest first as written. Sections with
    /// nothing in them are left out.
    public static func parse(_ changelog: String) -> [ReleaseNotes] {
        var releases: [ReleaseNotes] = []
        var heading: (version: String?, date: String?)?
        var groups: [(title: String, items: [String])] = []

        func finishRelease() {
            let filled = groups.filter { !$0.items.isEmpty }.map { Group(title: $0.title, items: $0.items) }
            if let heading, !filled.isEmpty {
                releases.append(ReleaseNotes(version: heading.version, date: heading.date, groups: filled))
            }
            groups = []
        }

        for line in changelog.split(whereSeparator: \.isNewline) {
            let text = line.trimmingCharacters(in: .whitespaces)
            if text.hasPrefix("## [") {
                finishRelease()
                let parts = text.dropFirst("## [".count).split(separator: "]", maxSplits: 1)
                let name = parts.first.map(String.init) ?? ""
                let date = parts.dropFirst().first?.trimmingCharacters(in: CharacterSet(charactersIn: " -"))
                heading = (SemanticVersion(name) == nil ? nil : name, date?.isEmpty == false ? date : nil)
            } else if text.hasPrefix("### ") {
                groups.append((String(text.dropFirst(4)), []))
            } else if groups.isEmpty {
                continue
            } else if text.hasPrefix("- ") {
                groups[groups.count - 1].items.append(String(text.dropFirst(2)))
            } else if line.first?.isWhitespace == true, let last = groups[groups.count - 1].items.indices.last {
                // A bullet wrapped onto the next line.
                groups[groups.count - 1].items[last] += " " + text
            }
        }
        finishRelease()
        return releases
    }

    /// Released versions after `seen`, up to the one that's running.
    public static func since(_ seen: String, through current: String, in releases: [ReleaseNotes]) -> [ReleaseNotes] {
        guard let seen = SemanticVersion(seen), let current = SemanticVersion(current) else { return [] }
        return releases.filter { release in
            guard let version = release.version.flatMap(SemanticVersion.init) else { return false }
            return version.compare(seen) == .orderedDescending && version.compare(current) != .orderedDescending
        }
    }
}

/// When What's New opens on its own. The app saves the last version whose notes it has dealt with.
public enum WhatsNewRecord {
    /// The last version that didn't save one.
    static let lastUnrecorded = "0.2.0"

    /// The version to show changes since, or nil to show nothing: on a first launch, when nothing
    /// changed, and when the Welcome Tour is about to open instead.
    public static func showsChangesSince(saved: String?, current: String?, tourSeen: Bool, isAutomated: Bool) -> String? {
        guard !isAutomated, let current, let running = SemanticVersion(current), tourSeen else { return nil }
        let seen = saved ?? lastUnrecorded
        guard let version = SemanticVersion(seen), running.compare(version) == .orderedDescending else { return nil }
        return seen
    }

    /// The version to save once this launch has dealt with its notes. Going back to an older
    /// version keeps the newer one, so nothing is announced twice.
    public static func saving(saved: String?, current: String?) -> String? {
        guard let current, let running = SemanticVersion(current) else { return saved }
        guard let saved, let version = SemanticVersion(saved), version.compare(running) == .orderedDescending else { return current }
        return saved
    }
}

/// What gets a picture above a version's notes.
public struct ReleaseHighlights: Equatable, Sendable {
    public struct Rename: Equatable, Sendable {
        public let old: String
        public let agent: Agent
    }

    public let renames: [Rename]
    public let newAgents: [Agent]

    /// By the version they ship in.
    public static let all: [String: ReleaseHighlights] = [
        "0.3.0": ReleaseHighlights(
            renames: [Rename(old: "Cursor", agent: .cursor), Rename(old: "Windsurf", agent: .devin)],
            newAgents: [.grokCLI, .openClaw, .warp, .crush, .kilo, .junie]
        )
    ]

    /// The highlights for one section. Before a release they belong to the unreleased section.
    public static func of(_ release: ReleaseNotes, in releases: [ReleaseNotes]) -> ReleaseHighlights? {
        if let version = release.version { return all[version] }
        let released = Set(releases.compactMap(\.version))
        return all.first { !released.contains($0.key) }?.value
    }
}
