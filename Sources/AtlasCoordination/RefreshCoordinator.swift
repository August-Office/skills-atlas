import AtlasCore
import Foundation

@MainActor
package final class RefreshCoordinator {
    package struct Selection: Equatable {
        package let project: URL?
        package let includePluginCache: Bool
        package let iCloudEnabled: Bool

        package init(project: URL?, includePluginCache: Bool, iCloudEnabled: Bool) {
            self.project = project
            self.includePluginCache = includePluginCache
            self.iCloudEnabled = iCloudEnabled
        }
    }

    private var generation: UInt64 = 0
    private var running = false
    private var waitingForPublication: [CheckedContinuation<Void, Never>] = []
    private var watchGeneration: UInt64 = 0
    private var targets: [URL] = []
    private var watcher: Task<Void, Never>?

    package init() {}
    deinit { watcher?.cancel() }

    /// Invalidate immediately on selection changes, even for an A → B → A transition.
    package func invalidate() { generation &+= 1 }

    package func refresh<Result>(
        prepare: () async -> Void, selection: () -> Selection,
        load: (Selection) async -> Result, publish: (Selection, Result) -> Void
    ) async {
        invalidate()
        guard !running else {
            // Callers such as the file watcher use the published catalog immediately
            // after awaiting refresh. A queued request must wait for that catalog too.
            await withCheckedContinuation { waitingForPublication.append($0) }
            return
        }
        running = true
        defer {
            running = false
            let waiting = waitingForPublication
            waitingForPublication.removeAll()
            for waiter in waiting { waiter.resume() }
        }
        await prepare()
        while true {
            let ticket = generation
            let snapshot = selection()
            let result = await load(snapshot)
            guard ticket == generation, snapshot == selection() else { continue }
            publish(snapshot, result)
            if ticket == generation { return }
        }
    }

    /// A reload can itself retire the watcher. Check its lease again before forwarding
    /// that event to sync, which may now belong to another project.
    @discardableResult
    package func watch(_ paths: [URL], events: ([URL]) -> AsyncStream<Set<String>> = { FileWatcher.changes(in: $0) },
                       reload: @escaping @MainActor () async -> Void,
                       sync: @escaping @MainActor (Set<String>) async -> Void) -> Task<Void, Never> {
        if targets == paths, let watcher { return watcher }
        watchGeneration &+= 1
        let lease = watchGeneration
        targets = paths
        watcher?.cancel()
        let stream = events(paths)
        let task = Task { [weak self] in
            defer { if self?.watchGeneration == lease { self?.watcher = nil } }
            for await changed in stream {
                guard !Task.isCancelled, self?.watchGeneration == lease else { return }
                await reload()
                guard !Task.isCancelled, self?.watchGeneration == lease else { return }
                await sync(changed)
            }
        }
        watcher = task
        return task
    }
}
