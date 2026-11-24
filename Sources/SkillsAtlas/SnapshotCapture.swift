#if DEBUG
import AppKit

/// Debug-only: renders the app's own windows to PNG so screens can be reviewed
/// without Screen Recording permission. Enabled by setting `ATLAS_SNAPSHOTS` to a folder.
@MainActor
enum SnapshotCapture {
    static let folder: URL? = ProcessInfo.processInfo.environment["ATLAS_SNAPSHOTS"]
        .map { URL(fileURLWithPath: $0, isDirectory: true) }

    static func prepareWindow(width: CGFloat = 1240, height: CGFloat = 800, resize: Bool = true) {
        guard let window = NSApp.windows.first(where: { $0.isVisible && $0.sheetParent == nil }) else { return }
        if resize { window.setContentSize(NSSize(width: width, height: height)) }
        // Inactive windows draw sidebars and selection differently; capture what people see while using the app.
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    static func settle(_ seconds: Double = 0.6) async {
        try? await Task.sleep(for: .seconds(seconds))
    }

    static func capture(_ name: String) {
        guard let folder else { return }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let windows = NSApp.windows.filter { $0.isVisible && $0.className != "NSStatusBarWindow" }
        for (index, window) in windows.enumerated() {
            let suffix = window.sheetParent != nil ? "-sheet" : (index == 0 ? "" : "-w\(index)")
            let url = folder.appending(path: "\(name)\(suffix).png")
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
            process.arguments = ["-x", "-o", "-l", "\(window.windowNumber)", url.path]
            if (try? process.run()) != nil {
                process.waitUntilExit()
                if process.terminationStatus == 0 { continue }
            }
            guard let view = window.contentView?.superview ?? window.contentView,
                  let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { continue }
            view.cacheDisplay(in: view.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?.write(to: url)
        }
    }
}
#endif
