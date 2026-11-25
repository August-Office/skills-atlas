import CryptoKit
import Foundation

/// Groups discovered copies into skills.
///
/// A name alone isn't an identity: two unrelated authors can both publish `code-review`. Copies of
/// the same name join one skill when any of these hold:
/// - they have the same package fingerprint (identical content),
/// - they are the same folder on disk (a link and its target),
/// - they come from the same known source (a GitHub repository or plugin).
///
/// Copies with no known source are local copies or edits. They join the single attributed group
/// for that name when there is exactly one. When two or more distinct sources share a name, those
/// stay separate skills, and unattributed copies whose content matches none of them stay separate too,
/// because Atlas can't tell which one they came from.
///
/// Plugin-cache copies never split or merge skills. They attach to an active skill with the same
/// content or source; the rest of a name's cache copies form one cache-only entry.
enum SkillGrouping {
    static func group(_ locations: [SkillLocation]) -> [Skill] {
        let byName = Dictionary(grouping: locations) { $0.manifest.name.lowercased() }
        var skills: [Skill] = []
        for (name, copies) in byName {
            // Plugin caches hold old and inactive versions, so they never decide identity.
            let active = copies.filter { $0.scope != .cache }
            var cached = copies.filter { $0.scope == .cache }
            let components = components(of: active)
            let attributed = components.filter { !$0.provenances.isEmpty }
            var groups = attributed.count <= 1
                ? (components.isEmpty ? [] : [components.flatMap(\.members)])
                : components.map(\.members)

            // A cache copy joins an active skill only when its content or source matches.
            for index in groups.indices {
                let keys = Set(groups[index].flatMap(identityKeys))
                let matches = cached.filter { !keys.isDisjoint(with: identityKeys($0)) }
                groups[index] += matches
                cached.removeAll { copy in matches.contains { $0.id == copy.id } }
            }
            groups = groups.map { $0.sorted(by: locationOrder) }

            for members in groups {
                let qualifier = groups.count == 1 ? nil : Self.qualifier(for: members)
                skills.append(Skill(id: qualifier.map { "\(name)@\($0)" } ?? name, locations: members, qualifier: qualifier))
            }
            if !cached.isEmpty {
                let qualifier = groups.isEmpty ? nil : "plugin-cache"
                skills.append(Skill(id: qualifier.map { "\(name)@\($0)" } ?? name,
                                    locations: cached.sorted(by: locationOrder), qualifier: qualifier))
            }
        }
        return skills.sorted {
            let order = $0.manifest.name.localizedStandardCompare($1.manifest.name)
            return order == .orderedSame ? $0.id < $1.id : order == .orderedAscending
        }
    }

    private static func identityKeys(_ copy: SkillLocation) -> [String] {
        var keys = ["folder:" + copy.resolvedFolder.path]
        if let fingerprint = copy.fingerprint { keys.append("content:" + fingerprint) }
        if let provenance = copy.provenance { keys.append("source:" + provenance) }
        return keys
    }

    private struct Component {
        var members: [SkillLocation]
        var provenances: Set<String>
    }

    private static func components(of copies: [SkillLocation]) -> [Component] {
        var parent = Array(copies.indices)
        func find(_ index: Int) -> Int {
            var index = index
            while parent[index] != index {
                parent[index] = parent[parent[index]]
                index = parent[index]
            }
            return index
        }
        func union(_ a: Int, _ b: Int) { parent[find(a)] = find(b) }

        var firstByKey: [String: Int] = [:]
        for (index, copy) in copies.enumerated() {
            for key in identityKeys(copy) {
                if let other = firstByKey[key] { union(index, other) } else { firstByKey[key] = index }
            }
        }
        var grouped: [Int: Component] = [:]
        for (index, copy) in copies.enumerated() {
            let root = find(index)
            grouped[root, default: Component(members: [], provenances: [])].members.append(copy)
            if let provenance = copy.provenance { grouped[root]?.provenances.insert(provenance) }
        }
        return grouped.values.sorted { qualifier(for: $0.members) < qualifier(for: $1.members) }
    }

    /// A stable, readable suffix that tells same-named skills apart.
    static func qualifier(for members: [SkillLocation]) -> String {
        if let source = members.compactMap(\.provenance).min() { return source }
        if let fingerprint = members.compactMap(\.fingerprint).min() {
            return "local-" + fingerprint.dropFirst("sha256:".count).prefix(8)
        }
        let path = members.map(\.resolvedFolder.path).min() ?? ""
        return "local-" + SHA256.hash(data: Data(path.utf8)).hex.prefix(8)
    }

    static func locationOrder(_ first: SkillLocation, _ second: SkillLocation) -> Bool {
        let order: [SkillScope] = [.personal, .project, .account, .plugin, .builtIn, .cache]
        let left = order.firstIndex(of: first.scope) ?? order.count
        let right = order.firstIndex(of: second.scope) ?? order.count
        return left == right ? first.id < second.id : left < right
    }
}

enum Provenance {
    /// Normalises where a copy came from into a comparable source key, or nil when unknown.
    /// Local folders and iCloud receipts say how a copy arrived, not who published it.
    static func key(origin: String?, scope: SkillScope) -> String? {
        guard let origin, !origin.isEmpty else { return nil }
        switch scope {
        case .plugin:
            return "plugin:" + origin.lowercased()
        case .cache:
            let identifier = origin.components(separatedBy: " · ").first ?? origin
            return "plugin:" + identifier.lowercased()
        default:
            break
        }
        guard let url = URL(string: origin), url.scheme?.lowercased() == "https" else { return nil }
        if let skill = DirectorySkill(page: url) {
            let parts = skill.source.components(separatedBy: "/")
            return parts.count == 2 ? "github.com/" + skill.source.lowercased() : skill.source.lowercased()
        }
        if url.host?.lowercased() == "github.com" {
            let parts = url.path.split(separator: "/").prefix(2)
            guard parts.count == 2 else { return nil }
            var repository = parts.joined(separator: "/").lowercased()
            if repository.hasSuffix(".git") { repository.removeLast(4) }
            return "github.com/" + repository
        }
        // A website's discovery index (`…/.well-known/agent-skills/index.json#name`): the site published it.
        if url.path.contains("/.well-known/") { return siteKey(url) }
        return nil
    }

    /// A website's identity: its host, plus the port when there is one.
    static func siteKey(_ url: URL) -> String? {
        guard let host = url.host()?.lowercased() else { return nil }
        return url.port.map { "\(host):\($0)" } ?? host
    }
}
