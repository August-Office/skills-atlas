import AtlasCore
import Foundation

/// User actions wait in order. File events and timer ticks coalesce into one follow-up
/// pass, including events that arrive during the catalog reload.
@MainActor
package final class SyncCoordinator {
    private var busy = false
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private var syncing = false
    private var requested = false
    private var reloadNeeded = false
    private var lastPass = Date.distantPast

    package init() {}

    package func exclusive<T>(busyChanged: (Bool) -> Void, perform: () async -> T) async -> T {
        if busy {
            await withCheckedContinuation { waiters.append($0) }
        } else {
            busy = true
            busyChanged(true)
        }
        defer {
            if waiters.isEmpty {
                busy = false
                busyChanged(false)
            } else {
                waiters.removeFirst().resume()
            }
        }
        return await perform()
    }

    package func request(reloadCatalog: Bool, busyChanged: (Bool) -> Void, enabled: () -> Bool,
                         pass: () async -> Bool, reload: () async -> Void) async {
        requested = true
        reloadNeeded = reloadNeeded || reloadCatalog
        guard !syncing else { return }
        syncing = true
        defer { syncing = false }
        await exclusive(busyChanged: busyChanged) {
            repeat {
                requested = false
                if enabled() {
                    lastPass = Date()
                    if await pass() { reloadNeeded = true }
                }
                if !requested && reloadNeeded {
                    reloadNeeded = false
                    await reload()
                }
            } while requested
        }
    }

    package func monitor(folder: URL, transfersPending: @escaping @MainActor () -> Bool,
                         sync: @escaping @MainActor () async -> Void) async {
        await withTaskGroup(of: Void.self) { group in
            group.addTask {
                for await _ in FileWatcher.changes(in: [folder], latency: 1) {
                    guard !Task.isCancelled else { return }
                    await sync()
                }
            }
            group.addTask { [weak self] in
                while !Task.isCancelled {
                    do { try await Task.sleep(for: .seconds(15)) } catch { return }
                    guard let self else { return }
                    let due = await MainActor.run { transfersPending() || Date().timeIntervalSince(self.lastPass) >= 300 }
                    if due { await sync() }
                }
            }
        }
    }
}
