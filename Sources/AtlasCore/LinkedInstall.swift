import Darwin
import Foundation

/// How a personal install reaches several agent folders with one real copy: the copy goes in one
/// folder and every other folder gets a link to it, the layout the open-source `skills` CLI uses.
/// One copy means one thing to update, and no copies drifting apart.
public struct LinkedInstallPlan: Equatable, Sendable {
    /// The folder that gets the real copy.
    public let real: InstallTarget
    /// Folders that get a link to the real copy.
    public let links: [InstallTarget]

    /// Nil unless the install needs more than one folder in personal scope. The real copy goes in
    /// the shared `~/.agents/skills` folder when that folder is one of `targets`, otherwise in the
    /// first. It never adds the shared folder: that would show the skill to agents nobody chose.
    /// Project installs keep separate copies, because a repository would commit the links with
    /// paths that only work on this Mac.
    public init?(targets: [InstallTarget], project: URL?) {
        guard project == nil, targets.count > 1 else { return nil }
        let index = targets.firstIndex { Self.isSharedRoot($0.folder) } ?? 0
        real = targets[index]
        links = targets.enumerated().filter { $0.offset != index }.map(\.element)
    }

    static func isSharedRoot(_ folder: URL) -> Bool {
        folder.standardizedFileURL.path.hasSuffix("/.agents/skills")
    }
}

extension Library {
    /// Links `agent`'s personal folder to the real copy of `name` that Atlas installed for
    /// `realAgent`, and records the same install receipt for the link, so Updates, provenance and
    /// local-change checks work from every agent's folder.
    ///
    /// Refuses when anything is already at the link's place, when the real copy isn't a folder
    /// Atlas installed, or when the link would point at itself through a linked skills folder.
    @discardableResult
    public func linkInstall(name: String, from realAgent: Agent, to agent: Agent) throws -> URL {
        try checkNameNotReserved(name, for: agent)
        let real = destination(for: name, agent: realAgent, project: nil).standardizedFileURL
        let link = destination(for: name, agent: agent, project: nil).standardizedFileURL
        let manager = FileManager.default
        guard isFolder(real), !isSymbolicLink(real), let identity = FileIdentity(real) else {
            throw AtlasError("The copy to link to isn’t at \(abbreviate(real.path)). Install it again.")
        }
        let parent = link.deletingLastPathComponent()
        // A skills folder that is itself a link to the real copy's folder would make the link point at itself.
        guard parent.resolvingSymlinksInPath().standardizedFileURL.path != real.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL.path
        else { throw AtlasError("\(abbreviate(parent.path)) is the same folder as \(abbreviate(real.deletingLastPathComponent().path)), so the agent already has the skill.") }
        guard !exists(link) else { throw AtlasError("A folder already exists at \(link.path). Choose another agent.") }
        try manager.createDirectory(at: parent, withIntermediateDirectories: true)

        var history = try loadHistory()
        let realKey = real.appending(path: "SKILL.md").path
        guard let seen = history.locations[realKey], seen.identity == identity, let installation = seen.installation else {
            throw AtlasError("Atlas has no record of installing \(abbreviate(real.path)), so it won’t link other agents to it.")
        }
        let key = link.appending(path: "SKILL.md").path
        let previous = history.locations[key]
        // The link's receipt names the real folder's identity, which is what a scan reads through the link.
        history.locations[key] = Seen(identity: identity, firstSeen: Date(), installation: installation)
        try saveProgress(&history)
        // symlink(2) fails with EEXIST rather than replace anything that appeared meanwhile.
        guard symlink(real.path, link.path) == 0 else {
            let failure = errno
            history.locations[key] = previous
            try? saveHistory(history)
            if failure == EEXIST { throw AtlasError("A folder already exists at \(link.path). Choose another agent.") }
            throw POSIXError(POSIXErrorCode(rawValue: failure) ?? .EIO)
        }
        return link
    }

    /// After `target` is replaced by a folder with `identity`, receipts of links that pointed at
    /// the old folder move to the new one, so a linked install keeps its source after an update, a
    /// restore, a sync or an undone fix. With `installation`, links that had a receipt get it; nil
    /// keeps each link's own. Links without a receipt keep only their first-seen date. Returns
    /// whether anything changed; the caller saves `history`.
    @discardableResult
    func syncLinkedReceipts(to target: URL, replacing oldIdentity: FileIdentity?, identity: FileIdentity?,
                            installation: Installation?, history: inout History) -> Bool {
        guard let oldIdentity, let identity, oldIdentity != identity else { return false }
        let real = target.resolvingSymlinksInPath().standardizedFileURL.path
        let targetKey = target.appending(path: "SKILL.md").path
        var changed = false
        for (key, seen) in history.locations where key != targetKey && seen.identity == oldIdentity {
            let folder = URL(fileURLWithPath: key).deletingLastPathComponent()
            guard isSymbolicLink(folder), folder.resolvingSymlinksInPath().standardizedFileURL.path == real else { continue }
            history.locations[key] = Seen(identity: identity, firstSeen: seen.firstSeen,
                                          installation: seen.installation.map { installation ?? $0 })
            changed = true
        }
        return changed
    }
}

extension SkillLocation {
    /// Links among `locations` that lead to this copy's folder and would stop working if it went to
    /// the Trash without them. Only links Atlas can remove count: a whole skills folder linked to
    /// another reads the same folder, so removing the copy is what the person asked for there.
    public func linksLeftBehind(removing chosen: Set<String>, among locations: [SkillLocation]) -> [SkillLocation] {
        guard removalKind == .folder else { return [] }
        let real = resolvedFolder.standardizedFileURL.path
        return locations.filter { other in
            other.id != id && other.removalKind == .link && !chosen.contains(other.id)
                && other.resolvedFolder.standardizedFileURL.path == real
        }
    }
}

extension Library {
    /// Moves `locations` to the Trash like `moveToTrash(_:)`, except a real copy that links among
    /// `all` still lead to. Trashing it would take the skill from the agents behind those links,
    /// which the person didn't choose, so the copy moves into one of the links' places instead
    /// (see `handOff`). Its own agents lose it either way; the others keep it.
    public func moveToTrash(_ locations: [SkillLocation], among all: [SkillLocation]) -> [SkillRemovalFailure] {
        let chosen = Set(locations.map(\.id))
        // Links first, as `moveToTrash(_:)` does, so links chosen alongside their folder don't count.
        let handOffs = locations.compactMap { location -> (SkillLocation, [SkillLocation])? in
            let links = location.linksLeftBehind(removing: chosen, among: all)
            return links.isEmpty ? nil : (location, links)
        }
        let handedOff = Set(handOffs.map(\.0.id))
        var failures = moveToTrash(locations.filter { !handedOff.contains($0.id) })
        for (location, links) in handOffs {
            do { try handOff(location, to: links) } catch {
                failures.append(SkillRemovalFailure(location: location, message: error.localizedDescription))
            }
        }
        return failures
    }

    /// Takes a real copy away from its own agents while `links` keep it: the folder moves into the
    /// first link's place (a link in the shared folder first) and the other links point there. The
    /// folder keeps its identity, so every install receipt stays valid.
    func handOff(_ location: SkillLocation, to links: [SkillLocation]) throws {
        let folder = location.folder.standardizedFileURL
        guard let expected = location.removal, expected.kind == .folder, removableItem(at: folder) == expected,
              (try? inspect(folder: folder).digest) == location.manifest.digest else {
            throw AtlasError("This copy changed on disk. Refresh the library and try again.")
        }
        let ordered = links.filter { LinkedInstallPlan.isSharedRoot($0.folder.deletingLastPathComponent()) }
            + links.filter { !LinkedInstallPlan.isSharedRoot($0.folder.deletingLastPathComponent()) }
        func leadsHere(_ link: SkillLocation) -> Bool {
            link.removal.map { removableItem(at: link.folder.standardizedFileURL) == $0 } == true
                && (try? FileManager.default.destinationOfSymbolicLink(atPath: link.folder.path)).map {
                    URL(fileURLWithPath: $0, relativeTo: link.folder.deletingLastPathComponent()).standardizedFileURL.resolvingSymlinksInPath().path
                } == folder.resolvingSymlinksInPath().path
        }
        guard let heir = ordered.first(where: leadsHere) else {
            throw AtlasError("The links to this copy changed on disk. Refresh the library and try again.")
        }
        let destination = heir.folder.standardizedFileURL
        var history = try loadHistory()
        guard unlink(destination.path) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        guard renamex_np(folder.path, destination.path, UInt32(RENAME_EXCL)) == 0 else {
            let failure = errno
            _ = symlink(folder.path, destination.path)
            throw POSIXError(POSIXErrorCode(rawValue: failure) ?? .EIO)
        }
        let oldKey = folder.appending(path: "SKILL.md").path
        if let seen = history.locations[oldKey] { history.locations[destination.appending(path: "SKILL.md").path] = seen }
        history.locations[oldKey] = nil
        if let key = history.iCloud?.first(where: { $0.value.path == folder.path && $0.value.removedLocally != true })?.key {
            history.iCloud?[key]?.removedLocally = true
        }
        try? saveHistory(history)
        // Every other link now points at the new place. A link is swapped in one rename, so its agent never sees it missing.
        var stranded: [String] = []
        for link in ordered where link.id != heir.id && leadsHere(link) {
            let path = link.folder.standardizedFileURL.path
            let temporary = (path as NSString).deletingLastPathComponent + "/.atlas-link-\(UUID().uuidString)"
            guard symlink(destination.path, temporary) == 0, rename(temporary, path) == 0 else {
                unlink(temporary)
                stranded.append(abbreviate(path))
                continue
            }
        }
        if !stranded.isEmpty {
            throw AtlasError("The copy moved to \(abbreviate(destination.path)), but Atlas couldn’t point \(stranded.joined(separator: ", ")) to it. Link it there in Finder or install the skill again.")
        }
    }

    /// What happens to a real copy that other agents read through links when it is removed alone.
    public nonisolated static func linksLeftBehindMessage(_ links: [SkillLocation]) -> String {
        var seen = Set<Agent>()
        let names = links.flatMap(\.agents).filter { seen.insert($0).inserted }.map(\.name)
        let who = names.isEmpty ? "Other agents" : ListFormatter.localizedString(byJoining: names)
        let verb = names.count == 1 ? "reads" : "read"
        return "\(who) \(verb) this copy through \(links.count == 1 ? "a link" : "links"), so Atlas moves the copy there instead of to the Trash and \(who) \(names.count == 1 ? "keeps" : "keep") the skill. Select \(links.count == 1 ? "the link" : "the links") too to remove it everywhere."
    }
}
