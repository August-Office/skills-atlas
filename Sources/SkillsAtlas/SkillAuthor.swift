import AtlasCore
import Foundation

/// Who made a skill. Prefers the `author` the skill declares in SKILL.md, then the owner of the
/// source it was installed from (GitHub or Skills.sh).
struct SkillAuthor: Equatable {
    enum Origin { case manifest, source }

    let name: String
    let origin: Origin
    /// The author's profile when the name came from a GitHub source.
    let profile: URL?

    var help: String {
        switch origin {
        case .manifest: "Author declared in SKILL.md"
        case .source: "Owner of the source this copy was installed from"
        }
    }
}

extension SkillLocation {
    var author: SkillAuthor? {
        if let name = manifest.metadata["author"]?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty {
            return SkillAuthor(name: name, origin: .manifest, profile: nil)
        }
        if let owner = Self.githubOwner(provenance) ?? directorySkill?.source.split(separator: "/").first.map(String.init),
           !owner.isEmpty {
            return SkillAuthor(name: owner, origin: .source, profile: URL(string: "https://github.com/\(owner)"))
        }
        return nil
    }

    private static func githubOwner(_ provenance: String?) -> String? {
        guard let provenance, provenance.hasPrefix("github.com/") else { return nil }
        let parts = provenance.split(separator: "/")
        return parts.count >= 2 ? String(parts[1]) : nil
    }
}

extension Skill {
    var author: SkillAuthor? {
        locations.lazy.compactMap(\.author).first { $0.origin == .manifest }
            ?? locations.lazy.compactMap(\.author).first
    }
}
