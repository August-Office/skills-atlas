import Foundation

extension UpstreamChanges {
    /// Made-up changes for screenshots: the given copies "removed" or "moved" from a repository,
    /// and a few new skills. Nothing here is read from GitHub.
    public static func sample(locations: [SkillLocation]) -> UpstreamChanges {
        let reference = GitHubReference(owner: "acme", repo: "agent-skills", ref: "main", path: "skills")!
        func candidate(_ location: SkillLocation) -> UpdateCandidate {
            UpdateCandidate(location: location, reference: reference, pathKnown: true, recordedTree: nil,
                            installedFingerprint: nil, lockEntry: nil)
        }
        var changes = UpstreamChanges()
        changes.removed = locations.prefix(2).map { Removed(candidate: candidate($0), path: "skills/" + $0.manifest.name, revision: "sample") }
        changes.moved = locations.dropFirst(2).prefix(1).map {
            Moved(candidate: candidate($0), oldPath: "skills/" + $0.manifest.name, newPath: "tools/" + $0.manifest.name)
        }
        let base = GitHubReference(owner: "acme", repo: "agent-skills", ref: "main")!
        let samples = [("release-notes", "Draft release notes from merged pull requests."),
                       ("db-migrations", "Plan and review database migrations."),
                       ("accessibility-audit", "Check a screen against WCAG and list fixes.")]
        let skills = samples.map { name, text in
            var remote = RemoteSkill(id: "github.com/acme/agent-skills/skills/\(name)", name: name, origin: .github(base),
                                     provenance: ProvenanceRecord(kind: .github, repository: base.repositoryURL.absoluteString, path: "skills/\(name)"))
            remote.description = text
            return NewSkill(folder: "skills/\(name)", name: name, description: text, repository: base, remote: remote)
        }
        changes.repositories = [Repository(reference: base, newSkills: skills, incomplete: false)]
        return changes
    }
}
