import AtlasCoordination
import Foundation
import Testing

@MainActor
struct CoordinationTests {
    private func selection(_ name: String) -> RefreshCoordinator.Selection {
        .init(project: URL(fileURLWithPath: "/" + name), includePluginCache: false, iCloudEnabled: false)
    }

    @Test(arguments: [true, false])
    func switchingDuringSuspendedScanDiscardsOldGeneration(switchBack: Bool) async {
        let coordinator = RefreshCoordinator()
        var current = selection("first")
        var scans = 0
        var published: [Int] = []
        let (started, notify) = AsyncStream<Void>.makeStream()
        let (resume, permit) = AsyncStream<Void>.makeStream()
        let run = Task {
            await coordinator.refresh(prepare: {}, selection: { current }, load: { _ in
                scans += 1
                if scans == 1 {
                    notify.yield()
                    for await _ in resume { break }
                }
                return scans
            }, publish: { snapshot, number in
                #expect(snapshot == current)
                published.append(number)
            })
        }
        for await _ in started { break }
        current = selection("second")
        coordinator.invalidate()
        if switchBack { current = selection("first"); coordinator.invalidate() }
        permit.yield()
        await run.value
        #expect(published == [2])
    }

    @Test func coalescedRefreshWaitsForPublication() async {
        let coordinator = RefreshCoordinator()
        var published = false
        var passes = 0
        let (entered, start) = AsyncStream<Void>.makeStream()
        let (resume, permit) = AsyncStream<Void>.makeStream()
        func refresh() async {
            await coordinator.refresh(prepare: {}, selection: { selection("same") }, load: { _ in
                passes += 1
                if passes == 1 {
                    start.yield()
                    for await _ in resume { break }
                }
            }, publish: { _, _ in published = true })
        }
        let first = Task { await refresh() }
        for await _ in entered { break }
        let release = Task { permit.yield() }
        await refresh()
        #expect(published)
        _ = await release.value
        await first.value
        #expect(passes == 2)
    }

    @Test func retiringWatcherDuringReloadSuppressesOldSync() async {
        let coordinator = RefreshCoordinator()
        let (stream, events) = AsyncStream<Set<String>>.makeStream()
        var forwarded = false
        let retired = coordinator.watch([URL(fileURLWithPath: "/first")], events: { _ in stream }, reload: {
            coordinator.watch([URL(fileURLWithPath: "/second")], events: { _ in AsyncStream { $0.finish() } },
                              reload: {}, sync: { _ in })
        }, sync: { _ in forwarded = true })
        events.yield(["first"])
        events.finish()
        await retired.value
        #expect(retired.isCancelled)
        #expect(!forwarded)
    }

    @Test func syncCoalescesBurstsAndDrainsEventsDuringReload() async {
        let sync = SyncCoordinator()
        var passes = 0
        var reloads = 0
        var changes: [Bool] = []
        func request() async {
            await sync.request(reloadCatalog: false, busyChanged: { changes.append($0) }, enabled: { true }, pass: {
                passes += 1
                if passes == 1 {
                    await request()
                    await request()
                }
                return passes == 1
            }, reload: {
                reloads += 1
                await request()
            })
        }
        await request()
        #expect(passes == 3)
        #expect(reloads == 1)
        #expect(changes == [true, false])
    }
}
