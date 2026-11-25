import Foundation

/// What a pasted source names. A link and a Skills CLI command's source go through the same rules,
/// so `example.com` means a website and `https://host/owner/repo` means a git repository in both.
public enum SourceAddress: Hashable, Sendable {
    case github(GitHubReference)
    /// Any other git URL, for `GitSource`, which validates it.
    case git(String)
    /// A site that publishes a discovery index, for `WellKnownSource`.
    case website(String)

    /// Reads a pasted link. Anything that isn't GitHub or a website is passed on as a git URL.
    public init(_ text: String) throws {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let reference = GitHubReference(text) {
            self = .github(reference)
            return
        }
        let lower = text.lowercased()
        if lower.hasPrefix("https://github.com/") || lower.hasPrefix("github.com/") || lower.hasPrefix("https://www.github.com/") {
            throw AtlasError("Paste a link to a GitHub repository, a folder in one, or a SKILL.md file.")
        }
        self = WellKnownSource.matches(text) ? .website(text) : .git(text)
    }
}
