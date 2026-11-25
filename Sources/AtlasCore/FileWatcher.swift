import CoreServices
import Foundation

/// Reports changes under skill folders using FSEvents. Events are coalesced by the stream latency,
/// so a burst of writes (an install, a `git pull`) arrives as one change.
///
/// Only changes to skill folders and the few files discovery reads are reported; see `EventFilter`.
public enum FileWatcher {
    public static func changes(in targets: [URL], latency: TimeInterval = 0.75) -> AsyncStream<Set<String>> {
        AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            let filter = EventFilter(targets: targets)
            guard !filter.watchPaths.isEmpty else {
                continuation.finish()
                return
            }
            let box = Box(filter: filter, continuation: continuation)
            var context = FSEventStreamContext(
                version: 0, info: Unmanaged.passRetained(box).toOpaque(),
                retain: nil, release: { info in
                    if let info { Unmanaged<Box>.fromOpaque(info).release() }
                },
                copyDescription: nil
            )
            let callback: FSEventStreamCallback = { _, info, count, paths, _, _ in
                guard let info else { return }
                let box = Unmanaged<Box>.fromOpaque(info).takeUnretainedValue()
                let array = unsafeBitCast(paths, to: NSArray.self)
                let changed = (0..<count).compactMap { array[$0] as? String }
                let relevant = box.filter.relevant(changed)
                if !relevant.isEmpty { box.continuation.yield(relevant) }
            }
            guard let stream = FSEventStreamCreate(
                kCFAllocatorDefault, callback, &context, filter.watchPaths as CFArray,
                FSEventStreamEventId(kFSEventStreamEventIdSinceNow), latency,
                FSEventStreamCreateFlags(kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagFileEvents)
            ) else {
                continuation.finish()
                return
            }
            let handle = StreamHandle(stream)
            FSEventStreamSetDispatchQueue(stream, DispatchQueue(label: "Skills Atlas file events", qos: .utility))
            FSEventStreamStart(stream)
            continuation.onTermination = { _ in handle.stop() }
        }
    }

    private final class Box: @unchecked Sendable {
        let filter: EventFilter
        let continuation: AsyncStream<Set<String>>.Continuation

        init(filter: EventFilter, continuation: AsyncStream<Set<String>>.Continuation) {
            self.filter = filter
            self.continuation = continuation
        }
    }

    private final class StreamHandle: @unchecked Sendable {
        private let stream: FSEventStreamRef
        private let lock = NSLock()
        private var stopped = false

        init(_ stream: FSEventStreamRef) { self.stream = stream }

        func stop() {
            lock.withLock {
                guard !stopped else { return }
                stopped = true
                FSEventStreamStop(stream)
                FSEventStreamInvalidate(stream)
                FSEventStreamRelease(stream)
            }
        }
    }
}

/// Decides which FSEvents paths matter. Separate from the stream so it can be tested directly.
///
/// The stream uses file-level events, so each path is the item that changed. A folder target
/// matches changes inside it; a file target matches only itself. A missing target is watched
/// through its nearest existing ancestor below the home folder and matches once it appears.
/// Atlas never watches the home folder itself: it changes constantly, and the library refreshes
/// when the app becomes active anyway.
final class EventFilter: @unchecked Sendable {
    private struct Target {
        let path: String
        var missing: Bool
    }

    private var targets: [Target]
    private let lock = NSLock()
    let watchPaths: [String]

    init(targets urls: [URL], home: URL = FileManager.default.homeDirectoryForCurrentUser) {
        let home = canonicalPath(home.path)
        var targets: [Target] = []
        var watch = Set<String>()
        for path in Set(urls.map { canonicalPath($0.path) }).sorted() {
            var isDirectory: ObjCBool = false
            if FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) {
                targets.append(Target(path: path, missing: false))
                // FSEvents watches folders, so a file is watched through its parent.
                watch.insert(isDirectory.boolValue ? path : (path as NSString).deletingLastPathComponent)
                continue
            }
            var ancestor = (path as NSString).deletingLastPathComponent
            while !FileManager.default.fileExists(atPath: ancestor), ancestor.count > 1 {
                ancestor = (ancestor as NSString).deletingLastPathComponent
            }
            guard ancestor.hasPrefix(home + "/") else { continue }
            targets.append(Target(path: path, missing: true))
            watch.insert(ancestor)
        }
        self.targets = targets
        // FSEvents watches recursively, so nested paths are redundant.
        watchPaths = watch.sorted().filter { path in !watch.contains { path.hasPrefix($0 + "/") } }
    }

    func relevant(_ paths: [String]) -> Set<String> {
        lock.withLock {
            var hits = Set<String>()
            for path in paths {
                for index in targets.indices where path == targets[index].path || path.hasPrefix(targets[index].path + "/") {
                    targets[index].missing = false
                    hits.insert(targets[index].path)
                }
            }
            return hits
        }
    }
}

/// The path FSEvents reports: links resolved with `realpath`, so `/var` becomes `/private/var`.
/// Foundation's `resolvingSymlinksInPath` strips `/private` instead, which never matches events.
/// For a missing path, the longest existing prefix is resolved and the rest kept as written.
func canonicalPath(_ path: String) -> String {
    var head = (path as NSString).standardizingPath
    var tail: [String] = []
    while head.count > 1 {
        if let resolved = realpath(head, nil) {
            defer { free(resolved) }
            return ([String(cString: resolved)] + tail.reversed()).joined(separator: "/")
        }
        tail.append((head as NSString).lastPathComponent)
        head = (head as NSString).deletingLastPathComponent
    }
    return path
}

extension Library {
    /// Paths whose changes can alter the catalog: every skills root, the plugin, settings and
    /// lock files discovery reads, and the real folders behind linked skills.
    nonisolated public func watchTargets(project: URL?, includePluginCache: Bool, linkedFolders: [URL] = []) -> [URL] {
        discovery.watchTargets(project: project, includePluginCache: includePluginCache) + linkedFolders
    }
}
