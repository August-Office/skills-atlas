#if DEBUG
import AppKit
import AtlasCore
import SwiftUI

/// Debug-only: renders the app's own windows to PNG so screens can be reviewed
/// without Screen Recording permission. Enabled by setting `ATLAS_SNAPSHOTS` to a folder.
@MainActor
enum SnapshotCapture {
    static let folder: URL? = ProcessInfo.processInfo.environment["ATLAS_SNAPSHOTS"]
        .map { URL(fileURLWithPath: $0, isDirectory: true) }

    /// `ATLAS_SNAPSHOT_HEIGHT` shows more of a long page than a screen's worth.
    static func prepareWindow(width: CGFloat = 1240, height: CGFloat = 800, resize: Bool = true) {
        let height = ProcessInfo.processInfo.environment["ATLAS_SNAPSHOT_HEIGHT"].flatMap(Double.init).map { CGFloat($0) } ?? height
        guard let window = NSApp.windows.first(where: { $0.isVisible && $0.sheetParent == nil }) else { return }
        if resize {
            // The library window can't go below its minimum, so ask for what it will actually be.
            window.setContentSize(NSSize(width: max(width, window.contentMinSize.width), height: max(height, window.contentMinSize.height)))
        }
        // Inactive windows draw sidebars and selection differently; capture what people see while using the app.
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    /// Finds the sidebar by its position in the window, including when the sidebar is resized.
    static func scrollLeadingScrollView(toBottom: Bool) -> CGFloat {
        guard let root = NSApp.windows.first(where: { $0.isVisible && $0.sheetParent == nil })?.contentView else { preconditionFailure("Missing snapshot window") }
        func scrollViews(in view: NSView) -> [NSScrollView] {
            (view as? NSScrollView).map { [$0] } ?? view.subviews.flatMap(scrollViews(in:))
        }
        let all = scrollViews(in: root)
        guard let scroll = all.first(where: { view in
            let frame = view.convert(view.bounds, to: root)
            return abs(frame.minX - root.bounds.minX) <= 2 && frame.width < root.bounds.width / 2
        }), let document = scroll.documentView else { preconditionFailure("Missing sidebar scroll view") }
        let bottom = max(0, document.frame.height - scroll.contentView.bounds.height)
        let y = document.isFlipped ? (toBottom ? bottom : 0) : (toBottom ? 0 : bottom)
        let start = scroll.contentView.bounds.minY
        scroll.contentView.scroll(to: NSPoint(x: scroll.contentView.bounds.minX, y: y))
        scroll.reflectScrolledClipView(scroll.contentView)
        return abs(scroll.contentView.bounds.minY - start)
    }

    /// Clicks at a point measured from the window's top-left corner, to check where click areas are.
    static func click(x: CGFloat, yFromTop: CGFloat, in target: NSWindow? = nil) {
        guard let window = target ?? NSApp.windows.first(where: { $0.isVisible && $0.sheetParent == nil }),
              let height = window.contentView?.frame.height else { return }
        let point = NSPoint(x: x, y: height - yFromTop)
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            if let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                              windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) {
                window.sendEvent(event)
            }
        }
    }

    static func settle(_ seconds: Double = 0.6) async {
        try? await Task.sleep(for: .seconds(seconds))
    }

    /// In a fixture run, waits until every window has held its size for a moment, so a capture never
    /// catches the window part-way through a resize.
    private static func waitForStableFrames() {
        guard FixtureMode.isActive else { return }
        var previous: [NSRect] = []
        var steady = 0
        for _ in 0..<60 where steady < 4 {
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
            let frames = NSApp.windows.filter(\.isVisible).map(\.frame)
            steady = frames == previous ? steady + 1 : 0
            previous = frames
        }
    }

    /// Photographs a window as the window server shows it, which keeps materials and vibrancy.
    /// The window server can show a window differently from its frame: Mission Control draws it as
    /// a small thumbnail somewhere else on screen, and a run shares the desktop with whoever is
    /// using the Mac. So the image must match the window's size (for a sheet, its parent's), or it's
    /// taken again every 0.4 seconds for up to 10 seconds, long enough for a Mission Control visit
    /// to end. Returns false when no matching image could be taken.
    private static func screenCapture(_ window: NSWindow, to url: URL) -> Bool {
        // The window server gives no window images while the screen is locked, so don't wait for one.
        let session = CGSessionCopyCurrentDictionary() as? [String: Any]
        if session?["CGSSessionScreenIsLocked"] as? Bool == true { return false }
        let scale = window.backingScaleFactor
        // screencapture photographs a sheet together with the window it's attached to.
        let frame = (window.sheetParent ?? window).frame
        let expected = (width: Int(frame.width * scale), height: Int(frame.height * scale))
        var last = "not taken"
        for attempt in 0..<25 {
            if attempt > 0 { RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.4)) }
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
            process.arguments = ["-x", "-o", "-l", "\(window.windowNumber)", url.path]
            guard (try? process.run()) != nil else { return false }
            process.waitUntilExit()
            guard process.terminationStatus == 0,
                  let source = CGImageSourceCreateWithURL(url as CFURL, nil),
                  let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { continue }
            // A pixel either way is rounding, not a thumbnail.
            if abs(image.width - expected.width) <= 1 && abs(image.height - expected.height) <= 1 { return true }
            last = "\(image.width)x\(image.height), expected \(expected.width)x\(expected.height)"
        }
        FileHandle.standardError.write(Data("snapshot: \(url.lastPathComponent) was \(last)\n".utf8))
        try? FileManager.default.removeItem(at: url)
        return false
    }

    static func capture(_ name: String) {
        guard let folder else { return }
        waitForStableFrames()
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let windows = NSApp.windows.filter { $0.isVisible && $0.className != "NSStatusBarWindow" }
        for (index, window) in windows.enumerated() {
            let suffix = window.sheetParent != nil ? "-sheet" : (index == 0 ? "" : "-w\(index)")
            let url = folder.appending(path: "\(name)\(suffix).png")
            // The window server only photographs a window it shows on screen. After sample data
            // changes the layout, give it a moment to order the window front before asking.
            window.orderFrontRegardless()
            for _ in 0..<10 where !window.occlusionState.contains(.visible) {
                RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.1))
            }
            if screenCapture(window, to: url) { continue }
            FileHandle.standardError.write(Data("snapshot: \(name)\(suffix) didn't match its window on screen; drawing the view instead\n".utf8))
            guard let rep = drawnImage(of: window) else { continue }
            try? rep.representation(using: .png, properties: [:])?.write(to: url)
        }
    }

    /// Draws a window the way `screencapture -l` photographs it: at the window's own frame size, with
    /// its sheet on it when it has one. A sheet is drawn on its parent, where the screen shows it.
    private static func drawnImage(of window: NSWindow) -> NSBitmapImageRep? {
        let parent = window.sheetParent ?? window
        guard let parentView = parent.contentView?.superview ?? parent.contentView,
              let rep = parentView.bitmapImageRepForCachingDisplay(in: parentView.bounds) else { return nil }
        parentView.cacheDisplay(in: parentView.bounds, to: rep)
        let sheets = window.sheetParent != nil ? [window] : (parent.attachedSheet.map { [$0] } ?? [])
        guard let context = NSGraphicsContext(bitmapImageRep: rep) else { return rep }
        for sheet in sheets {
            guard let sheetView = sheet.contentView?.superview ?? sheet.contentView,
                  let sheetRep = sheetView.bitmapImageRepForCachingDisplay(in: sheetView.bounds) else { continue }
            sheetView.cacheDisplay(in: sheetView.bounds, to: sheetRep)
            let sheetImage = NSImage(size: sheetView.bounds.size)
            sheetImage.addRepresentation(sheetRep)
            // Both frames are in screen coordinates, so the sheet's offset inside its parent is their difference.
            let origin = NSPoint(x: sheet.frame.minX - parent.frame.minX, y: sheet.frame.minY - parent.frame.minY)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = context
            sheetImage.draw(in: NSRect(origin: origin, size: sheetView.bounds.size))
            NSGraphicsContext.restoreGraphicsState()
        }
        return rep
    }
}

extension SnapshotFixture {
    /// A library that reads only the fixture home and keeps its state in a fresh scratch folder.
    /// The screenshot script gives each fixture launch its own preferences folder.
    /// Returns nil when `ATLAS_SNAPSHOT_FIXTURE` is not set.
    static func makeLibrary() -> Library? {
        guard let home = FixtureMode.home else { return nil }
        let state = FileManager.default.temporaryDirectory
            .appending(path: "skills-atlas-fixture-\(ProcessInfo.processInfo.processIdentifier)", directoryHint: .isDirectory)
        try? FileManager.default.removeItem(at: state)
        return Library(home: home, stateDirectory: state, environment: [:])
    }
}

extension View {
    /// In a fixture run, turns every animation off so a frame is the same each time: no springs, no
    /// entrance stagger. Reduce Motion reads as on (`atlasReduceMotion`), so the orb stays at rest.
    @ViewBuilder func fixtureStill() -> some View {
        if FixtureMode.isActive {
            transaction { $0.disablesAnimations = true }
        } else {
            self
        }
    }
}
#endif
