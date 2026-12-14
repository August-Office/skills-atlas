import Darwin
import Foundation

/// Turns several personal copies of a skill into one folder that every agent reads.
///
/// The convention follows the open-source `skills` CLI (vercel-labs/skills): one real copy, ideally
/// in the shared `~/.agents/skills` folder, and a link to it in each agent folder that doesn't read
/// that copy itself. An agent that already reads the kept folder doesn't need its own copy, so that
/// copy goes to the Trash instead of becoming a link it would load twice.
public struct KeepOneCopyPlan: Identifiable, Sendable {
    public enum Action: Sendable, Hashable {
        /// Replace this folder with a link to the kept copy.
        case link
        /// Move this folder to the Trash: every agent that reads it already reads the kept copy.
        case remove
        /// This copy is already a link; point it at the kept copy.
        case relink
        /// This is the shared folder, holding another version. It goes to the Trash and the kept copy
        /// moves here, so the one real folder is the shared one, as the `skills` CLI keeps it.
        case replaceWithKept
    }

    public struct Step: Identifiable, Sendable {
        public var id: String { location.id }
        public let location: SkillLocation
        public let action: Action
        /// This copy is a different version, so its agents switch to the kept version.
        public let changesVersion: Bool
        /// This copy has edits made after Atlas installed it. They go to the Trash with the folder.
        public let losesLocalEdits: Bool
    }

    public struct Untouched: Identifiable, Sendable {
        public var id: String { location.id }
        public let location: SkillLocation
        public let reason: String
        /// A link to a folder outside the skills folders, such as the person's own repository.
        public var linksToOwnFolder = false
    }

    public var id: String { skillID }
    public let skillID: String
    public let skillName: String
    public let keep: SkillLocation
    public let steps: [Step]
    public let untouched: [Untouched]
    /// When the kept copy moves, whether its old place becomes a link: an agent reads it there but
    /// not in the shared folder, or something Atlas can't repoint still reaches it there. Links
    /// Atlas can repoint are relinked instead, so no agent loads the skill twice.
    public let linksKeptCopyBack: Bool
    /// Where the kept copy lives afterwards: its own folder, or the shared folder it moves into.
    public var home: URL { steps.first { $0.action == .replaceWithKept }?.location.folder ?? keep.folder }
    /// Some copy is a link to the person's own folder. Atlas leaves it, but the kept copy may not be
    /// the one they edit, so this skill needs its own look rather than a bulk change.
    public var leavesOwnFolderLinks: Bool { untouched.contains(where: \.linksToOwnFolder) }
}

public struct KeepOneCopyResult: Sendable {
    struct Change: Sendable {
        let location: SkillLocation
        let trashed: URL?
        let linkTarget: String?
        let history: Library.Seen?
    }

    /// The kept copy's move into the shared folder.
    struct Move: Sendable {
        let from: URL
        let to: URL
        /// Whether a link was left at the old place, set from what was actually created.
        var linkedBack: Bool
        let history: Library.Seen?
        let fromFile: String
        let toFile: String
    }

    let changes: [Change]
    var move: Move? = nil
    public let failures: [(path: String, message: String)]
    public var changedCount: Int { changes.count }

    public var isReversible: Bool { !changes.isEmpty && failures.isEmpty }
}

extension Skill {
    /// How to keep one copy of this skill, using `version` or Atlas's recommended version. Nil when
    /// there's nothing to change or no personal folder of that version to keep. Without a chosen
    /// version, the next version that has one is used: the newest may exist only in a project or plugin.
    public func keepOneCopyPlan(keeping version: SkillVersionGroup? = nil) -> KeepOneCopyPlan? {
        let candidates = version.map { [$0] } ?? [versionRecommendation?.version, personalFallbackVersion].compactMap { $0 }
        guard let keep = candidates.lazy.compactMap(Self.keeper(in:)).first else { return nil }
        let kept = keep.resolvedFolder.standardizedFileURL.path
        let keptAgents = Set(keep.agents)
        let keepIsRead = keep.availability == .available || keep.availability == .enabled
        // Real personal folders of this skill. A link to anything else points at the person's own
        // folder, such as a repository they edit, and must keep pointing there.
        let skillFolders = Set(locations.filter { $0.scope == .personal && !$0.linked }.map { $0.resolvedFolder.standardizedFileURL.path })

        var steps: [KeepOneCopyPlan.Step] = []
        var untouched: [KeepOneCopyPlan.Untouched] = []
        var readsKept: [SkillLocation] = []
        for location in activeLocations where location.id != keep.id {
            let target = location.resolvedFolder.standardizedFileURL.path
            guard target != kept else { readsKept.append(location); continue }
            func leave(_ reason: String) { untouched.append(.init(location: location, reason: reason)) }
            guard location.scope == .personal else {
                leave(location.scope == .project ? "Project copies belong to the project’s repository." : "\(location.scope.rawValue) copies are managed by their source.")
                continue
            }
            guard location.folder.lastPathComponent == keep.folder.lastPathComponent else {
                leave("The folder has a different name, so a link would change the name agents use.")
                continue
            }
            if location.linked, !skillFolders.contains(target) {
                let place = (target as NSString).abbreviatingWithTildeInPath
                untouched.append(.init(location: location, reason: "Links to your own folder at \(place). Atlas leaves it so your edits keep reaching the agent.",
                                       linksToOwnFolder: true))
                continue
            }
            guard location.canRemove else { leave("Atlas can’t safely move this item."); continue }
            guard location.fingerprint != nil else { leave(CopyMatchSkip.unreadable.explanation); continue }
            if location.linked {
                steps.append(.init(location: location, action: .relink, changesVersion: location.fingerprint != keep.fingerprint, losesLocalEdits: false))
                continue
            }
            if let skip = Skill.matchSkip(location, movingFolders: true) { leave(skip.explanation); continue }
            // Only a copy every one of whose agents reads the kept copy goes to the Trash.
            let covered = keepIsRead && !location.agents.isEmpty && Set(location.agents).isSubset(of: keptAgents)
            steps.append(.init(location: location, action: covered ? .remove : .link, changesVersion: location.fingerprint != keep.fingerprint,
                               losesLocalEdits: location.hasLocalModifications))
        }
        guard !steps.isEmpty else { return nil }
        var linksBack = false
        // Keep the real folder in the shared one when the version chosen lives in an agent's folder.
        if !Self.isSharedFolder(keep.folder),
           let index = steps.firstIndex(where: { Self.isSharedFolder($0.location.folder) && !$0.location.linked && !$0.losesLocalEdits && $0.action != .relink }) {
            let shared = steps[index]
            steps[index] = .init(location: shared.location, action: .replaceWithKept, changesVersion: shared.changesVersion, losesLocalEdits: false)
            // Links to the kept folder would break when it moves, so they follow it. Anything else that
            // reaches it there, such as a project link or a linked skills folder, keeps a link back.
            var stranded = false
            for location in readsKept {
                if location.linked, location.scope == .personal, location.canRemove {
                    steps.append(.init(location: location, action: .relink, changesVersion: false, losesLocalEdits: false))
                } else {
                    stranded = true
                }
            }
            linksBack = stranded || !keptAgents.isSubset(of: shared.location.agents)
        }
        return KeepOneCopyPlan(skillID: id, skillName: displayName, keep: keep, steps: steps, untouched: untouched, linksKeptCopyBack: linksBack)
    }

    /// The version to keep when the recommended one has no personal folder: the highest declared
    /// version among those that have one, else the one the most agents read.
    private var personalFallbackVersion: SkillVersionGroup? {
        let groups = versionGroups.filter { Self.keeper(in: $0) != nil }
        if let newest = Self.highestDeclaredVersion(groups) { return newest }
        func reach(_ group: SkillVersionGroup) -> Int { Set(group.locations.flatMap(\.agents)).count }
        return groups.enumerated().max { (reach($0.element), -$0.offset) < (reach($1.element), -$1.offset) }?.element
    }

    /// The personal folder of `version` to keep: the shared folder first, as the `skills` CLI does;
    /// then the copy the most agents read.
    private static func keeper(in version: SkillVersionGroup) -> SkillLocation? {
        Library.preferredLocation(version.locations.filter {
            $0.scope == .personal && !$0.linked && Skill.matchSkip($0, movingFolders: true) == nil
        })
    }

    static func isSharedFolder(_ folder: URL) -> Bool {
        folder.standardizedFileURL.deletingLastPathComponent().path.hasSuffix("/.agents/skills")
    }
}

extension Library {
    /// Carries out `plan`. Each folder or link goes to the Trash through the same checks as Remove,
    /// so a copy that changed since the scan is left alone; links are then created in their place.
    public func keepOneCopy(_ plan: KeepOneCopyPlan) -> KeepOneCopyResult {
        var target = plan.keep.resolvedFolder.standardizedFileURL.path
        // A manifest check misses edits to supporting files. Check all real folders
        // before the first move, including metadata the fingerprint deliberately omits.
        for copy in [plan.keep] + plan.steps.map(\.location) where !copy.linked {
            guard let expected = copy.fingerprint, let removal = copy.removal,
                  removableItem(at: copy.folder) == removal,
                  let inventory = try? PackageScanner.inventory(of: copy.folder),
                  inventory.fingerprint == expected, !inventory.hasUnrestorableContents else {
                return KeepOneCopyResult(changes: [], failures: [(copy.folder.path,
                    "This copy changed or can’t be safely moved. Refresh the library and review the copies again.")])
            }
        }
        var changes: [KeepOneCopyResult.Change] = []
        var failures: [(path: String, message: String)] = []
        var move: KeepOneCopyResult.Move?
        if let shared = plan.steps.first(where: { $0.action == .replaceWithKept }) {
            // Trash the shared folder's other version, move the kept copy in, and link back if needed.
            let location = shared.location
            let manager = FileManager.default
            do {
                var history = try loadHistory()
                let savedShared = history.locations[location.file.path]
                let savedKept = history.locations[plan.keep.file.path]
                let trashed = try moveToTrash(location)
                // Puts the shared folder's own version back when a later step fails, so its agents keep it.
                func restoreShared() {
                    guard let trashed, (try? manager.moveItem(at: trashed, to: location.folder)) != nil, let savedShared else { return }
                    guard var history = try? loadHistory() else { return }
                    history.locations[location.file.path] = savedShared
                    try? saveHistory(history)
                }
                do {
                    try manager.moveItem(at: plan.keep.folder, to: location.folder)
                } catch {
                    restoreShared()
                    throw error
                }
                if plan.linksKeptCopyBack {
                    do {
                        try manager.createSymbolicLink(atPath: plan.keep.folder.path, withDestinationPath: location.folder.path)
                    } catch {
                        // Some agent or link needs the old place, so undo the move rather than strand it.
                        try? manager.moveItem(at: location.folder, to: plan.keep.folder)
                        restoreShared()
                        throw error
                    }
                }
                history = (try? loadHistory()) ?? history
                history.locations[plan.keep.file.path] = nil
                if let savedKept { history.locations[location.file.path] = savedKept }
                try? saveHistory(history)
                changes.append(.init(location: location, trashed: trashed, linkTarget: nil, history: savedShared))
                move = .init(from: plan.keep.folder, to: location.folder, linkedBack: plan.linksKeptCopyBack, history: savedKept,
                             fromFile: plan.keep.file.path, toFile: location.file.path)
                target = location.folder.standardizedFileURL.path
            } catch {
                // Without the move, linking the rest to the old place would still work, but the
                // person asked for the shared folder; stop and say why.
                return KeepOneCopyResult(changes: [], failures: [(location.folder.path, error.localizedDescription)])
            }
        }
        let oldKept = plan.keep.resolvedFolder.standardizedFileURL.path
        for step in plan.steps where step.action != .replaceWithKept {
            let location = step.location
            let saved = (try? loadHistory())?.locations[location.file.path]
            do {
                let trashed = try moveToTrash(location)
                if step.action == .remove {
                    changes.append(.init(location: location, trashed: trashed, linkTarget: nil, history: saved))
                    continue
                }
                do {
                    try FileManager.default.createSymbolicLink(atPath: location.folder.path, withDestinationPath: target)
                } catch {
                    // Put the folder back rather than leave the agent with nothing.
                    if let trashed { try? FileManager.default.moveItem(at: trashed, to: location.folder) }
                    throw error
                }
                changes.append(.init(location: location, trashed: trashed, linkTarget: target, history: saved))
            } catch {
                failures.append((location.folder.path, error.localizedDescription))
                // A link to the kept copy's old place that couldn't follow it would now point at
                // nothing; a link back keeps it working.
                if var moved = move, !moved.linkedBack, location.resolvedFolder.standardizedFileURL.path == oldKept,
                   (try? FileManager.default.createSymbolicLink(atPath: moved.from.path, withDestinationPath: moved.to.path)) != nil {
                    moved.linkedBack = true
                    move = moved
                }
            }
        }
        var result = KeepOneCopyResult(changes: changes, failures: failures)
        result.move = move
        return result
    }

    /// Removes the links Atlas made and puts every copy back from the Trash, with its install record.
    public func undoKeepOneCopy(_ result: KeepOneCopyResult) -> [(path: String, message: String)] {
        var failures: [(path: String, message: String)] = []
        let manager = FileManager.default
        for change in result.changes.reversed() {
            let path = change.location.folder.path
            do {
                // The shared folder's own version comes back only after the kept copy moves out.
                if let move = result.move, move.to.path == path {
                    if move.linkedBack {
                        guard (try? manager.destinationOfSymbolicLink(atPath: move.from.path)) == move.to.path else {
                            throw AtlasError("Something else is at \((move.from.path as NSString).abbreviatingWithTildeInPath) now, so Atlas left it alone.")
                        }
                        guard unlink(move.from.path) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
                    }
                    try manager.moveItem(at: move.to, to: move.from)
                    var history = try loadHistory()
                    history.locations[move.toFile] = nil
                    if let saved = move.history { history.locations[move.fromFile] = saved }
                    try saveHistory(history)
                }
                if let linkTarget = change.linkTarget {
                    guard (try? FileManager.default.destinationOfSymbolicLink(atPath: path)) == linkTarget else {
                        throw AtlasError("Something else is at this path now, so Atlas left it alone.")
                    }
                    guard unlink(path) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
                }
                guard let trashed = change.trashed, FileManager.default.fileExists(atPath: trashed.path)
                        || (try? FileManager.default.destinationOfSymbolicLink(atPath: trashed.path)) != nil else {
                    throw AtlasError("The copy is no longer in the Trash.")
                }
                try FileManager.default.moveItem(at: trashed, to: change.location.folder)
                if let saved = change.history {
                    var history = try loadHistory()
                    history.locations[change.location.file.path] = saved
                    try saveHistory(history)
                }
            } catch {
                failures.append((path, error.localizedDescription))
            }
        }
        return failures
    }
}
