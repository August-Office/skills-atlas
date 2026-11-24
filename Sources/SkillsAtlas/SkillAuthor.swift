import AtlasCore
import Foundation

struct SkillAuthor: Equatable {
    enum Origin { case manifest, source }

    let name: String
    let origin: Origin
    /// The author's profile when the name came from a GitHub source.
    let profile: URL?

    var byline: String {
        origin == .manifest ? "By \(name)" : "Published by \(name)"
    }

    var help: String {
        switch origin {
        case .manifest: "Credited in SKILL.md"
        case .source: "Owner of the source this copy was installed from"
        }
    }
}

extension SkillLocation {
    var author: SkillAuthor? {
        if let name = manifest.author {
            return SkillAuthor(name: name, origin: .manifest, profile: nil)
        }
        if let source = provenance.flatMap(GitHubReference.init) ?? directorySkill.flatMap({ GitHubReference($0.source) }) {
            return SkillAuthor(name: source.owner, origin: .source,
                               profile: URL(string: "https://github.com/\(source.owner)"))
        }
        return nil
    }
}

extension Skill {
    var author: SkillAuthor? {
        let credits = activeLocations.compactMap(\.author)
        let declared = credits.filter { $0.origin == .manifest }
        let candidates = declared.isEmpty ? credits : declared
        guard let first = candidates.first,
              candidates.allSatisfy({ $0.name.caseInsensitiveCompare(first.name) == .orderedSame }) else { return nil }
        return first
    }
}
