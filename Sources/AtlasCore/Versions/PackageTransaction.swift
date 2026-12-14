import Darwin
import Foundation

extension Library {
    /// Stored atomically alongside the *old* receipts. A rename changes which identity
    /// occupies the target, even when both packages have the same digest.
    struct PendingPackage: Codable {
        let target: URL
        let staging: URL
        let previousIdentity: FileIdentity?
        let previousDigest: String?
        let next: Seen

        var key: String { target.appending(path: "SKILL.md").path }

        var hasStagingName: Bool {
            let name = staging.lastPathComponent
            return [".atlas-update-", ".atlas-import-"].contains { prefix in
                name.hasPrefix(prefix) && UUID(uuidString: String(name.dropFirst(prefix.count))) != nil
            }
        }
    }

    /// The actor serializes one Library. A second instance opening the same state
    /// directory must not mistake an in-flight swap for a crashed writer.
    func transactionLock() throws -> Int32 {
        try FileManager.default.createDirectory(at: stateDirectory, withIntermediateDirectories: true)
        let fd = open(stateDirectory.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else {
            close(fd)
            throw AtlasError("Atlas is updating this library. Refresh it in a moment.")
        }
        return fd
    }

    func recoverPackage() throws -> History {
        let fd = try transactionLock()
        defer { close(fd) }
        var history = try readHistory()
        guard let pending = history.pendingPackage else { return history }
        let target = pending.target
        let staging = pending.staging
        let problem = AtlasError("Atlas couldn’t verify an interrupted change at \(target.path). Keep both folders and check \(staging.path) before retrying.")
        guard target.isFileURL, staging.isFileURL, target.standardizedFileURL.path != staging.standardizedFileURL.path,
              staging.deletingLastPathComponent().standardizedFileURL.path == target.deletingLastPathComponent().standardizedFileURL.path,
              pending.hasStagingName, let identity = pending.next.identity, identity != pending.previousIdentity,
              let digest = pending.next.installation?.fingerprint else { throw problem }
        func matches(_ folder: URL, _ id: FileIdentity?, _ hash: String?) throws -> Bool {
            guard let id, let hash else {
                var info = stat()
                return id == nil && hash == nil && lstat(folder.path, &info) != 0 && errno == ENOENT
            }
            guard FileIdentity(folder) == id, !isSymbolicLink(folder) else { return false }
            let inventory = try PackageScanner.inventory(of: folder)
            return inventory.fingerprint == hash && !inventory.hasUnrestorableContents
        }
        let committed = try matches(target, identity, digest)
        if committed {
            guard try matches(staging, pending.previousIdentity, pending.previousDigest) else { throw problem }
            apply(pending, to: &history)
        } else {
            guard try matches(target, pending.previousIdentity, pending.previousDigest),
                  try matches(staging, identity, digest) else { throw problem }
        }
        history.pendingPackage = nil
        try writeLockedHistory(&history)
        // Never remove a folder with an unexpected identity or changed contents.
        let cleanupIdentity = committed ? pending.previousIdentity : identity
        let cleanupDigest = committed ? pending.previousDigest : digest
        if let cleanupIdentity, (try? matches(staging, cleanupIdentity, cleanupDigest)) == true {
            try? FileManager.default.removeItem(at: staging)
        }
        return history
    }

    private func apply(_ change: PendingPackage, to history: inout History) {
        history.locations[change.key] = change.next
        _ = syncLinkedReceipts(to: change.target, replacing: change.previousIdentity, identity: change.next.identity,
                               installation: change.next.installation, history: &history)
    }

    /// On entry the caller owns staging. Once the journal is durable, recovery owns
    /// both folders until the final history write succeeds or rollback completes.
    func commitPackage(_ change: PendingPackage, history: inout History, cleanUp: inout Bool) throws {
        let fd = try transactionLock()
        defer { close(fd) }
        let target = change.target
        let staging = change.staging
        var pending = history
        pending.pendingPackage = change
        try writeLockedHistory(&pending)
        history.revision = pending.revision
        cleanUp = false

        let flags = change.previousDigest == nil ? RENAME_EXCL : RENAME_SWAP
        guard renamex_np(staging.path, target.path, UInt32(flags)) == 0 else {
            let failure = errno
            try writeLockedHistory(&history)
            cleanUp = true
            if failure == EEXIST { throw AtlasError("A folder already exists at \(target.path). Choose another agent or project.") }
            throw POSIXError(POSIXErrorCode(rawValue: failure) ?? .EIO)
        }
        if let old = change.previousDigest {
            guard let displaced = try? PackageScanner.inventory(of: staging),
                  displaced.fingerprint == old, !displaced.hasUnrestorableContents,
                  FileIdentity(staging) == change.previousIdentity else {
                guard renamex_np(staging.path, target.path, UInt32(RENAME_SWAP)) == 0 else {
                    throw AtlasError("Atlas couldn’t reverse the change. The other version is at \(staging.path).")
                }
                try writeLockedHistory(&history)
                cleanUp = true
                throw AtlasError("The skill changed while Atlas was replacing it. Nothing was replaced. Try again.")
            }
        }
        apply(change, to: &history)
        try writeLockedHistory(&history)
        cleanUp = true
    }
}
