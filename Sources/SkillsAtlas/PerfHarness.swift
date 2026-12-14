#if DEBUG
import AppKit
import AtlasCore
import SwiftUI

extension Duration {
    var milliseconds: Double {
        Double(components.seconds) * 1000 + Double(components.attoseconds) / 1e15
    }
}

extension LibraryView {
    /// `ATLAS_PERF=<mode>` with `ATLAS_SNAPSHOT_FIXTURE=<dir>` times interactions and prints the
    /// result to stdout, then quits. Use a fixture with about 1,000 skills, kept out of git. Modes:
    /// `select`, `scroll`, `sidebar`, `filter`, `pages`, `markdown` (needs a skill named
    /// zz-big-doc), `highlight` (with `ATLAS_PERF_FILE`), `behaviour`, `home` and `idle-all` (idle
    /// for 20 s so CPU can be sampled from outside), `open-all`, and `all` (the first four).
    func runPerf() async {
        guard let mode = ProcessInfo.processInfo.environment["ATLAS_PERF"] else { return }
        SnapshotCapture.prepareWindow()
        while !model.hasLoaded { await SnapshotCapture.settle(0.2) }
        await SnapshotCapture.settle(2)
        guard let window = NSApp.windows.first(where: { $0.isVisible && $0.sheetParent == nil }) else { return }

        /// Runs the change, then forces SwiftUI and AppKit to lay out and draw it. Returns milliseconds.
        func frame(_ change: () -> Void) -> Double {
            let start = ContinuousClock.now
            change()
            window.contentView?.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            CATransaction.flush()
            return (ContinuousClock.now - start).milliseconds
        }
        func summary(_ name: String, _ values: [Double]) {
            let sorted = values.sorted()
            let mean = values.reduce(0, +) / Double(max(values.count, 1))
            print(String(format: "%@: n=%d mean %.1f ms, median %.1f ms, p95 %.1f ms, max %.1f ms", name, values.count, mean,
                         sorted[sorted.count / 2], sorted[min(sorted.count - 1, Int(Double(sorted.count) * 0.95))], sorted.last ?? 0))
        }
        let modes = mode == "all" ? ["sidebar", "select", "scroll", "filter"] : [mode]
        filter = .all
        await SnapshotCapture.settle(1.5)
        print("skills: \(model.skills.count)")

        for mode in modes {
            switch mode {
            case "filter":
                // The filter and sort alone, with no drawing: the cost one keystroke adds to a body.
                let fresh = SkillListCache()
                let first = ContinuousClock.now
                _ = fresh.visible(model: model, filter: .all, search: "zz", recentOnly: false, sort: .name)
                print(String(format: "filter, first query (builds search text): %.1f ms", (ContinuousClock.now - first).milliseconds))
                var times: [Double] = []
                for query in ["d", "de", "dep", "deploy", "deploy w", "deploy widget", "deploy widget 12", "widget 3", "author 7", "gen-skill-99", "zz", "pdf"] {
                    let start = ContinuousClock.now
                    _ = fresh.visible(model: model, filter: .all, search: query, recentOnly: false, sort: .name)
                    times.append((ContinuousClock.now - start).milliseconds)
                }
                summary("filter + sort, 1,000 skills (no drawing)", times)
            case "quickfind":
                // One Quick Find keystroke: ranking every skill for the query, no drawing.
                var times: [Double] = []
                for query in ["d", "de", "dep", "deploy", "deploy w", "deploy widget", "deploy widget 12", "widget 3", "author 7", "gen-skill-99", "zz", "pdf"] {
                    let start = ContinuousClock.now
                    _ = QuickFindSearch.results(model.skills, version: model.skillsVersion, query: query, recent: [:])
                    times.append((ContinuousClock.now - start).milliseconds)
                }
                summary("quick find query, \(model.skills.count) skills (no drawing)", times)
            case "cache":
                // Opens Plugin Cache and leaves it again the way a click does, with no forced layout, so any
                // "reentrant operation in its NSTableView delegate" warning on stderr comes from the app.
                for _ in 0..<6 {
                    filter = .cache
                    await SnapshotCapture.settle(1)
                    filter = .all
                    await SnapshotCapture.settle(0.5)
                }
            case "select":
                var times: [Double] = []
                let ids = model.skills.filter { !$0.isCacheOnly }.prefix(40).map(\.id)
                for id in ids {
                    times.append(frame { model.selectedSkillID = id })
                    await SnapshotCapture.settle(0.03)
                }
                summary("select (arrow key to next skill)", times)
                model.inspectorTab = .instructions
                var instructionTimes: [Double] = []
                for id in ids {
                    instructionTimes.append(frame { model.selectedSkillID = id })
                    await SnapshotCapture.settle(0.15)
                    instructionTimes[instructionTimes.count - 1] += frame {}
                }
                summary("select on Instructions tab (incl. markdown)", instructionTimes)
                model.inspectorTab = .overview
            case "sidebar":
                var times: [Double] = []
                let filters: [LibraryFilter] = [.all, .favourites, .variants, .home, .all, .health, .all]
                for _ in 0..<5 {
                    for value in filters {
                        times.append(frame { filter = value })
                        await SnapshotCapture.settle(0.05)
                    }
                }
                summary("switch sidebar filter", times)
                filter = .all
            case "scroll":
                guard let scroll = Self.listScrollView(in: window.contentView) else { print("no list scroll view"); break }
                var times: [Double] = []
                let height = scroll.documentView?.frame.height ?? 0
                var y = 0.0
                while y < height - scroll.contentView.bounds.height {
                    times.append(frame {
                        scroll.contentView.scroll(to: NSPoint(x: 0, y: y))
                        scroll.reflectScrolledClipView(scroll.contentView)
                    })
                    y += 40
                }
                summary("scroll (40 pt steps, \(times.count) frames)", times)
                let hitches = times.filter { $0 > 16.7 }.count
                print("scroll hitches over 16.7 ms: \(hitches), total main-thread ms: \(Int(times.reduce(0, +)))")
            case "pages":
                for page in [LibraryFilter.home, .activity, .health, .updates] {
                    filter = page
                    await SnapshotCapture.settle(1.5)
                    var opening: [Double] = []
                    var leaving: [Double] = []
                    for _ in 0..<6 {
                        leaving.append(frame { filter = .all })
                        await SnapshotCapture.settle(0.3)
                        opening.append(frame { filter = page })
                        await SnapshotCapture.settle(0.3)
                    }
                    summary("open \(page.title)", opening)
                    summary("  back to All Skills from \(page.title)", leaving)
                }
                filter = .all
            case "markdown":
                // A 35 KB SKILL.md (zz-big-doc in the big fixture) rendered in the Formatted view.
                guard let big = model.skills.first(where: { $0.manifest.name == "zz-big-doc" }) else { print("no zz-big-doc"); break }
                model.inspectorTab = .instructions
                UserDefaults.standard.set("Formatted", forKey: InstructionView.modeKey)
                var first = 0.0
                var times: [Double] = []
                for round in 0..<6 {
                    UserDefaults.standard.set("Source", forKey: InstructionView.modeKey)
                    _ = frame { model.selectedSkillID = round == 0 ? big.id : nil }
                    await SnapshotCapture.settle(0.5)
                    _ = frame { model.selectedSkillID = big.id }
                    await SnapshotCapture.settle(0.5)
                    let elapsed = frame { UserDefaults.standard.set("Formatted", forKey: InstructionView.modeKey) }
                    if round == 0 { first = elapsed } else { times.append(elapsed) }
                    await SnapshotCapture.settle(0.5)
                }
                print(String(format: "markdown: first render %.1f ms", first))
                summary("markdown: switch to Formatted (35 KB, 60 sections)", times)
                UserDefaults.standard.removeObject(forKey: InstructionView.modeKey)
                model.inspectorTab = .overview
            case "behaviour":
                // Checks that a click selects a row and that revealing a skill scrolls the list to it.
                model.selectedSkillID = nil
                await SnapshotCapture.settle(0.5)
                var picked: [String] = []
                if let table = Self.listScrollView(in: window.contentView)?.documentView as? NSTableView {
                    for row in [3, 5] {
                        table.selectRowIndexes([row], byExtendingSelection: false)
                        await SnapshotCapture.settle(0.5)
                        picked.append("row \(row) -> \(model.selectedSkillID ?? "nil")")
                    }
                    table.selectRowIndexes([1, 2, 3], byExtendingSelection: false)
                    await SnapshotCapture.settle(0.5)
                    picked.append("rows 1-3 -> \(model.multiSelection.sorted().joined(separator: ","))")
                }
                print("behaviour: " + picked.joined(separator: "; "))
                let target = model.skills.filter { !$0.isCacheOnly }[700].id
                model.revealSkillID = target
                await SnapshotCapture.settle(1)
                let scroll = Self.listScrollView(in: window.contentView)
                print("behaviour: reveal \(target) -> selected \(model.selectedSkillID ?? "nil"), scroll offset \(Int(scroll?.contentView.bounds.minY ?? -1))")
            case "highlight":
                // Highlightr on its own queue: how long a 72 KB Swift file takes cold and from the cache, and
                // how long the main actor waits on it (it only awaits).
                let text = (try? String(contentsOf: URL(fileURLWithPath: ProcessInfo.processInfo.environment["ATLAS_PERF_FILE"] ?? "/dev/null"), encoding: .utf8)) ?? ""
                for pass in ["cold", "cached"] {
                    let start = ContinuousClock.now
                    let lines = await CodeHighlighter.shared.highlight(text, language: "swift", dark: false)
                    print(String(format: "highlight %@: %.1f ms for %d lines", pass, (ContinuousClock.now - start).milliseconds, lines?.count ?? 0))
                }
            case "open-all":
                for _ in 0..<40 {
                    _ = frame { filter = .health }
                    await SnapshotCapture.settle(0.05)
                    _ = frame { filter = .all }
                    await SnapshotCapture.settle(0.05)
                }
            case "idle-all":
                print("all skills idle for 20 s, pid \(ProcessInfo.processInfo.processIdentifier)")
                fflush(stdout)
                await SnapshotCapture.settle(20)
            case "home":
                filter = .home
                print("home idle for 20 s, pid \(ProcessInfo.processInfo.processIdentifier)")
                fflush(stdout)
                await SnapshotCapture.settle(20)
            default: break
            }
            fflush(stdout)
        }
        NSApp.terminate(nil)
    }

    private static func listScrollView(in view: NSView?) -> NSScrollView? {
        guard let view else { return nil }
        if let scroll = view as? NSScrollView, scroll.documentView is NSTableView { return scroll }
        for sub in view.subviews { if let found = listScrollView(in: sub) { return found } }
        return nil
    }
}
#endif
