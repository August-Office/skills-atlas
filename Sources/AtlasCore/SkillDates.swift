import Foundation

extension SkillManifest {
    static let publicationDateKeys = ["published", "published_at", "published-at", "publishedAt", "datePublished"]
    static let updateDateKeys = ["updated", "updated_at", "updated-at", "updatedAt", "last_updated", "last-updated", "lastUpdated", "dateModified"]

    /// Preserve calendar-only dates as written, including for people west of UTC.
    public var publishedDate: String? { declaredDate(for: Self.publicationDateKeys) }
    public var updatedDate: String? { declaredDate(for: Self.updateDateKeys) }

    private func declaredDate(for keys: [String]) -> String? {
        for key in keys {
            guard let text = metadata[key]?.trimmingCharacters(in: .whitespacesAndNewlines) else { continue }
            if text.wholeMatch(of: /[0-9]{4}-[0-9]{2}-[0-9]{2}/) != nil {
                let formatter = DateFormatter()
                formatter.locale = Locale(identifier: "en_US_POSIX")
                formatter.calendar = Calendar(identifier: .gregorian)
                formatter.timeZone = TimeZone(secondsFromGMT: 0)
                formatter.dateFormat = "yyyy-MM-dd"
                if let date = formatter.date(from: text), formatter.string(from: date) == text { return text }
            } else if let date = (try? Date(text, strategy: .iso8601))
                        ?? (try? Date(text, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true))) {
                return date.formatted(date: .abbreviated, time: .shortened)
            }
        }
        return nil
    }
}

extension Library {
    /// The recorded GitHub source for this copy, including copies reached through links.
    public func historySource(for location: SkillLocation, project: URL?) -> SkillHistorySource? {
        let receipt = receipt(for: location)?.provenance
        if let reference = receipt?.github {
            return SkillHistorySource(reference: reference, pathKnown: receipt?.path != nil, name: location.manifest.name, file: location.file)
        }
        let lock = skillsCLIEntries(project: project).last {
            $0.folder.resolvingSymlinksInPath().standardizedFileURL == location.resolvedFolder.standardizedFileURL
        }
        if let lock, let reference = lock.provenance.github {
            return SkillHistorySource(reference: reference, pathKnown: lock.sourceFolder != nil, name: lock.skillName ?? lock.name, file: location.file)
        }
        guard let reference = location.provenance.flatMap(GitHubReference.init) else { return nil }
        return SkillHistorySource(reference: reference, pathKnown: false, name: location.manifest.name, file: location.file)
    }
}

public struct SkillHistorySource: Sendable {
    public let reference: GitHubReference
    let pathKnown: Bool
    let name: String
    var file: URL?

    public struct History: Sendable {
        public let added: Date?
        public let updated: Date?
        public let url: URL
        public let instructionsOnly: Bool
    }

    public func history(using client: GitHubClient) async throws -> History {
        var target = reference
        if !pathKnown {
            let tree = try await client.tree(reference)
            let manifests = tree.tree.filter { $0.type == "blob" && ($0.path == "SKILL.md" || $0.path.hasSuffix("/SKILL.md")) }
            let blob = file.flatMap { readSmallFile($0, limit: PackageFileReader.manifestLimit) }.map(GitHash.blob)
            let exact = manifests.filter { $0.sha == blob }
            let matches = exact.count == 1 ? exact : manifests.filter {
                $0.path == name + "/SKILL.md" || $0.path.hasSuffix("/" + name + "/SKILL.md")
            }
            guard !tree.truncated, matches.count == 1,
                  let folder = GitHubReference(owner: reference.owner, repo: reference.repo, ref: reference.ref,
                                               path: (matches[0].path as NSString).deletingLastPathComponent) else {
                throw AtlasError("Atlas couldn’t match this skill to a single folder on GitHub.")
            }
            target = folder
        }
        let added = try await client.firstInstructionCommit(target)
        // At the repository root, an unfiltered commit could belong to any other skill or project.
        let instructionsOnly = target.path.isEmpty
        let updated = try await client.lastCommit(target, path: instructionsOnly ? "SKILL.md" : target.path)
        return History(added: added?.date, updated: updated?.date, url: target.webURL(), instructionsOnly: instructionsOnly)
    }
}
