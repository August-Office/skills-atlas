import Accessibility
import AppKit
import AtlasCore
import KeyboardShortcuts
import SwiftUI

extension KeyboardShortcuts.Name {
    /// No shortcut until the person records one in Settings, so Atlas never takes a key from another app.
    /// Main-actor bound because `Name` isn't Sendable in KeyboardShortcuts 1.15.
    @MainActor static let quickFind = Self("quickFind")
}

/// Ranks library skills for Quick Find. Name matches beat author and description matches, so
/// typing the start of a skill's name puts it first.
@MainActor
enum QuickFindSearch {
    static let limit = 8

    /// What a query looks through, worked out once per catalog: the author, the installers and the
    /// name words don't change between keystrokes, but finding them walks every copy of the skill.
    private struct Entry {
        let skill: Skill
        let displayName: String
        let names: [String]
        let words: [String]
        let author: String
        let description: String
        let installers: [String]
        let haystack: String

        init(_ skill: Skill) {
            self.skill = skill
            displayName = skill.displayName
            names = displayName == skill.manifest.name ? [displayName] : [displayName, skill.manifest.name]
            words = names.flatMap { $0.split(whereSeparator: { " -_./:".contains($0) }).map(String.init) }
            author = skill.author?.name ?? ""
            description = skill.manifest.description
            installers = skill.activeLocations.compactMap { $0.installer?.name }
            haystack = [displayName, skill.manifest.name, author, description].joined(separator: " ")
        }
    }

    private static var entries: (version: Int, count: Int, values: [Entry])?
    private static var last: (version: Int, query: String, recent: [String: Date], skills: [Skill])?

    static func results(_ skills: [Skill], version: Int, query: String, recent: [String: Date]) -> [Skill] {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        // The panel asks again for every arrow key and redraw; the answer only changes with these.
        if let last, last.version == version, last.query == query, last.recent == recent { return last.skills }
        let found = rank(skills, version: version, query: query, recent: recent)
        last = (version, query, recent, found)
        return found
    }

    private static func rank(_ skills: [Skill], version: Int, query: String, recent: [String: Date]) -> [Skill] {
        if entries?.version != version || entries?.count != skills.count {
            entries = (version, skills.count, skills.filter { !$0.isCacheOnly }.map(Entry.init))
        }
        let entries = entries?.values ?? []
        guard !query.isEmpty else {
            // Nothing typed: the skills opened most recently, then the rest by name.
            return Array(entries.sorted { a, b in
                switch (recent[a.skill.id], recent[b.skill.id]) {
                case let (x?, y?): x > y
                case (.some, nil): true
                case (nil, .some): false
                default: a.displayName.localizedStandardCompare(b.displayName) == .orderedAscending
                }
            }.prefix(limit).map(\.skill))
        }
        let ranked = entries.compactMap { entry in score(entry, query).map { (entry, $0) } }
        return ranked.sorted { a, b in
            if a.1 != b.1 { return a.1 < b.1 }
            let (x, y) = (recent[a.0.skill.id] ?? .distantPast, recent[b.0.skill.id] ?? .distantPast)
            if x != y { return x > y }
            return a.0.displayName.localizedStandardCompare(b.0.displayName) == .orderedAscending
        }
        .prefix(limit).map(\.0.skill)
    }

    /// Lower is better; nil when nothing matches.
    private static func score(_ entry: Entry, _ query: String) -> Int? {
        if entry.names.contains(where: { $0.compare(query, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame }) { return 0 }
        if entry.names.contains(where: { hasPrefix($0, query) }) { return 1 }
        // The start of any word, so "review" finds "code-review".
        if entry.words.contains(where: { hasPrefix($0, query) }) { return 2 }
        if entry.names.contains(where: { $0.localizedStandardContains(query) }) { return 3 }
        if entry.author.localizedStandardContains(query) { return 4 }
        if entry.description.localizedStandardContains(query) { return 5 }
        if entry.installers.contains(where: { $0.localizedStandardContains(query) }) { return 6 }
        // Several words: each must appear somewhere.
        let tokens = query.split(separator: " ")
        if tokens.count > 1, tokens.allSatisfy({ entry.haystack.localizedStandardContains($0) }) { return 6 }
        return nil
    }

    private static func hasPrefix(_ text: String, _ prefix: String) -> Bool {
        text.range(of: prefix, options: [.caseInsensitive, .diacriticInsensitive, .anchored]) != nil
    }
}

/// What the panel shows: the query and which row is chosen. Shared by the view and the panel's key handling.
@MainActor
@Observable
final class QuickFindState {
    var query = "" { didSet { if query != oldValue { selection = 0 } } }
    var selection = 0
    /// Bumped on every show, so the view refocuses the field.
    private(set) var presentation = 0
    /// Whether the panel is on screen. The library window blurs behind it while it is.
    var isPresented = false

    func reset(query: String) {
        self.query = query
        selection = 0
        presentation += 1
    }
}

/// The system-wide Quick Find panel: a floating search over the library, reachable from any app.
@MainActor
final class QuickFind: NSObject, NSWindowDelegate {
    static let shared = QuickFind()

    /// Set once at launch by SkillsAtlasApp.
    var model: LibraryModel?
    /// The app's openWindow action, kept so Return and the Dock icon can reopen the library window after
    /// it was closed. Set from the app's body, so it's there even when Atlas has no window open.
    var openWindow: OpenWindowAction?

    let state = QuickFindState()
    private var panel: QuickFindPanel?
    private var previousKeyWindow: NSWindow?

    static let width: CGFloat = 640
    /// Room around the card for its shadow: the window is transparent there.
    static let margin: CGFloat = 28
    /// Tall enough for the field, the full list of results and the hints.
    static let height: CGFloat = 600

    var isShown: Bool { panel?.isVisible == true }

    /// Registers the shortcut. Called once from the app's init.
    func register(model: LibraryModel) {
        self.model = model
        Self.retireDefaultShortcut()
        KeyboardShortcuts.onKeyDown(for: .quickFind) { [weak self] in
            MainActor.assumeIsolated {
                guard self?.model?.tour.takesQuickFindShortcut() != true else { return }
                self?.toggle()
            }
        }
    }

    /// Atlas 0.3 and earlier saved ⌥⌘K for everyone at first launch. Clear that saved default once.
    /// Recording ⌥⌘K in Settings afterwards keeps it.
    private static func retireDefaultShortcut() {
        let key = "quickFindDefaultShortcutRetired"
        guard !UserDefaults.standard.bool(forKey: key) else { return }
        UserDefaults.standard.set(true, forKey: key)
        if KeyboardShortcuts.getShortcut(for: .quickFind) == .init(.k, modifiers: [.command, .option]) {
            KeyboardShortcuts.setShortcut(nil, for: .quickFind)
        }
    }

    func toggle() {
        if isShown { close() } else { show() }
    }

    var results: [Skill] {
        guard let model else { return [] }
        return QuickFindSearch.results(model.skills, version: model.skillsVersion, query: state.query, recent: model.recentlyOpened)
    }

    func show(query: String = "") {
        guard let model else { return }
        state.reset(query: query)
        let panel = self.panel ?? makePanel(model: model)
        self.panel = panel
        if previousKeyWindow == nil, let key = NSApp.keyWindow, key !== panel { previousKeyWindow = key }
        position(panel)
        // No fade: it opens from a keyboard shortcut many times a day, and any animation there
        // reads as lag. Becomes key without activating Atlas, so typing works in another app.
        panel.makeKeyAndOrderFront(nil)
        state.isPresented = true
    }

    /// Closes the panel. `restoreFocus` hands the keyboard back to the Atlas window that had it;
    /// false when closing because another window took key status, so that window keeps it.
    func close(restoreFocus: Bool = true) {
        guard let panel, panel.isVisible else { return }
        // Instant, like opening.
        panel.orderOut(nil)
        state.isPresented = false
        let previous = previousKeyWindow
        previousKeyWindow = nil
        guard let previous else { return }
        if restoreFocus {
            // Hand the keyboard back to the Atlas window that had it, when Atlas is the active app.
            if NSApp.isActive, previous.isVisible { previous.makeKey() }
        } else {
            // Key status moves after resign-key, so wait a turn and restore only if nothing else took it.
            Task { @MainActor in
                if NSApp.isActive, NSApp.keyWindow == nil || NSApp.keyWindow === panel, previous.isVisible { previous.makeKey() }
            }
        }
    }

    func moveSelection(by delta: Int) {
        let matches = results
        let count = matches.count
        guard count > 0 else { return }
        state.selection = (state.selection + delta + count) % count
        if NSWorkspace.shared.isVoiceOverEnabled {
            let name = matches[state.selection].displayName
            AccessibilityNotification.Announcement("\(name), \(state.selection + 1) of \(count)").post()
        }
    }

    func openSelection() {
        let results = self.results
        guard results.indices.contains(state.selection) else { return }
        open(results[state.selection].id)
    }

    /// Brings up the library window on All Skills with this skill selected.
    func open(_ skillID: String) {
        previousKeyWindow = nil
        close()
        showLibrary()
        model?.revealSkillID = skillID
    }

    /// Activates Atlas and brings the library window forward, opening it again if it was closed.
    func showLibrary() {
        NSApp.activate(ignoringOtherApps: true)
        if let window = NSApp.windows.first(where: { $0.identifier?.rawValue.hasPrefix("library") == true
            && ($0.isVisible || $0.isMiniaturized) }) {
            if window.isMiniaturized { window.deminiaturize(nil) }
            window.makeKeyAndOrderFront(nil)
        } else {
            openWindow?(id: "library")
        }
    }

    // Clicking anywhere outside the panel, in Atlas or another app, takes key status away.
    func windowDidResignKey(_ notification: Notification) {
        #if DEBUG
        if SnapshotCapture.folder != nil { return }
        #endif
        close(restoreFocus: false)
    }

    private func makePanel(model: LibraryModel) -> QuickFindPanel {
        let panel = QuickFindPanel(
            contentRect: NSRect(x: 0, y: 0, width: Self.width + Self.margin * 2, height: Self.height),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered, defer: false
        )
        panel.title = "Quick Find"
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary, .transient]
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        // The card draws its own shadow; a window shadow would outline the transparent margin.
        panel.hasShadow = false
        panel.isReleasedWhenClosed = false
        panel.animationBehavior = .none
        panel.delegate = self
        panel.controller = self
        let hosting = NSHostingView(rootView: QuickFindView(model: model, state: state, controller: self))
        hosting.sizingOptions = []
        panel.contentView = hosting
        return panel
    }

    /// Centred on the screen with the pointer, a fifth of the way down, like Spotlight.
    private func position(_ panel: NSPanel) {
        let mouse = NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { NSMouseInRect(mouse, $0.frame, false) }) ?? NSScreen.main else { return }
        let visible = screen.visibleFrame
        let width = min(Self.width + Self.margin * 2, visible.width)
        let height = min(Self.height, visible.height)
        let top = max(visible.minY + height, visible.maxY - (visible.height * 0.18).rounded() + Self.margin)
        panel.setFrame(NSRect(x: (visible.midX - width / 2).rounded(), y: top - height,
                              width: width, height: height), display: true)
    }
}

/// A borderless panel that can take the keyboard. Up, Down, Return and Escape are caught here,
/// before the search field's editor turns them into cursor moves.
final class QuickFindPanel: NSPanel {
    weak var controller: QuickFind?

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, let controller, handle(event, controller) { return }
        super.sendEvent(event)
    }

    private func handle(_ event: NSEvent, _ controller: QuickFind) -> Bool {
        // Leave Return and the arrows to an input method that's still composing text.
        if (firstResponder as? NSTextView)?.hasMarkedText() == true { return false }
        let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
        switch event.keyCode {
        case 125 where modifiers.isEmpty: controller.moveSelection(by: 1)
        case 126 where modifiers.isEmpty: controller.moveSelection(by: -1)
        case 36, 76:
            guard modifiers.isEmpty, firstResponder is NSTextView else { return false }
            controller.openSelection()
        case 53 where modifiers.isEmpty: controller.close()
        default:
            // Control-N and Control-P, as in Spotlight and Emacs-style lists.
            guard modifiers == .control, let key = event.charactersIgnoringModifiers else { return false }
            if key == "n" { controller.moveSelection(by: 1) } else if key == "p" { controller.moveSelection(by: -1) } else { return false }
        }
        return true
    }

    override func cancelOperation(_ sender: Any?) { controller?.close() }
}

private struct QuickFindView: View {
    let model: LibraryModel
    @Bindable var state: QuickFindState
    let controller: QuickFind
    @FocusState private var focused: Bool

    var body: some View {
        let results = QuickFindSearch.results(model.skills, version: model.skillsVersion, query: state.query, recent: model.recentlyOpened)
        // Concentric with the search pill inside it: its 26 pt radius plus the 8 pt inset.
        let shape = RoundedRectangle(cornerRadius: 34, style: .continuous)
        VStack(spacing: 0) {
            field
                .padding(AtlasSpace.s)
            AtlasDivider()
            list(results)
                .padding(AtlasSpace.s)
            if !results.isEmpty {
                AtlasDivider()
                hints
            }
        }
        .frame(maxWidth: QuickFind.width)
        .background(AtlasColor.canvas, in: shape)
        .clipShape(shape)
        .overlay(shape.strokeBorder(AtlasColor.ring).allowsHitTesting(false))
        .shadow(color: .black.opacity(0.16), radius: 22, y: 10)
        .shadow(color: .black.opacity(0.06), radius: 2, y: 1)
        .padding(QuickFind.margin)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .foregroundStyle(AtlasColor.ink)
        .font(AtlasFont.body)
        .onChange(of: state.presentation, initial: true) {
            focused = true
        }
    }

    /// Home's composer, without the scope menu: a tall capsule with the search glyph.
    private var field: some View {
        let shape = Capsule()
        return HStack(spacing: AtlasSpace.s) {
            Image(systemName: "magnifyingglass")
                .font(AtlasFont.system(.body, weight: .medium))
                .foregroundStyle(AtlasColor.muted)
                .frame(width: 28)
                .accessibilityHidden(true)
            TextField("Find a skill in your library", text: $state.query)
                .textFieldStyle(.plain)
                .font(AtlasFont.detail)
                .focused($focused)
                .accessibilityLabel("Quick Find")
            if !state.query.isEmpty {
                Button {
                    state.query = ""
                    focused = true
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(AtlasColor.muted)
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear Search")
            }
        }
        .padding(.leading, 10)
        .padding(.trailing, 12)
        .frame(height: 52)
        .background(AtlasColor.canvas, in: shape)
        .overlay(shape.strokeBorder(focused ? AtlasColor.focus.opacity(0.6) : AtlasColor.border).allowsHitTesting(false))
        .contentShape(shape)
        .onTapGesture { focused = true }
    }

    @ViewBuilder
    private func list(_ results: [Skill]) -> some View {
        if results.isEmpty {
            Group {
                if !model.hasLoaded {
                    AtlasProgress("Scanning this Mac…")
                } else {
                    let query = state.query.trimmingCharacters(in: .whitespacesAndNewlines)
                    Text(query.isEmpty ? "No skills in your library yet" : "No skills match “\(query)”")
                        .font(AtlasFont.caption)
                        .foregroundStyle(AtlasColor.muted)
                }
            }
            .frame(maxWidth: .infinity, minHeight: 64)
        } else {
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(spacing: 2) {
                        ForEach(Array(results.enumerated()), id: \.element.id) { index, skill in
                            Button { controller.open(skill.id) } label: {
                                QuickFindRow(skill: skill, selected: index == state.selection)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            // The field keeps keyboard focus. Up and Down choose, Return opens.
                            .focusable(false)
                            .onContinuousHover { phase in
                                if case .active = phase, state.selection != index { state.selection = index }
                            }
                            .accessibilityAddTraits(index == state.selection ? .isSelected : [])
                            .id(skill.id)
                        }
                    }
                }
                .scrollBounceBehavior(.basedOnSize)
                .frame(maxHeight: CGFloat(results.count) * QuickFindRow.height + CGFloat(results.count - 1) * 2)
                .onChange(of: state.selection) { _, index in
                    if results.indices.contains(index) { proxy.scrollTo(results[index].id) }
                }
            }
        }
    }

    private var hints: some View {
        HStack(spacing: AtlasSpace.m) {
            Text(!state.query.isEmpty ? "Best matches"
                 : model.recentlyOpened.isEmpty ? "Your library, A to Z" : "Recently opened")
            Spacer()
            hint("Choose", keys: "Up and Down Arrows") { Image(systemName: "arrow.up"); Image(systemName: "arrow.down") }
            hint("Open in Library", keys: "Return") { Image(systemName: "return") }
            hint("Close", keys: "Escape") { Text("esc").font(AtlasFont.compactLabel) }
        }
        .font(AtlasFont.caption)
        .foregroundStyle(AtlasColor.muted)
        // 20 pt in, the same as the results' leading edge, and tall enough that the labels clear
        // the card's 34 pt corner curve instead of sitting inside it.
        .padding(.horizontal, AtlasSpace.l + AtlasSpace.xs)
        .frame(height: 40)
        .background(AtlasColor.inset)
    }

    /// A key cap and what it does. Arrows and Return are SF Symbols: Geist draws ↩ as a hook.
    private func hint(_ action: String, keys: String, @ViewBuilder key: () -> some View) -> some View {
        HStack(spacing: 5) {
            HStack(spacing: 1) { key() }
                .font(AtlasFont.system(.caption, weight: .semibold))
                .foregroundStyle(AtlasColor.ink)
                .padding(.horizontal, 5)
                .frame(minWidth: 20, minHeight: 18)
                .background(AtlasColor.canvas, in: RoundedRectangle(cornerRadius: AtlasRadius.badge, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: AtlasRadius.badge, style: .continuous).strokeBorder(AtlasColor.border))
            Text(action)
        }
        // VoiceOver would read the symbols' names ("arrow up"), so name the keys.
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(action): \(keys)")
    }
}

struct QuickFindRow: View {
    static let height: CGFloat = 50
    let skill: Skill
    let selected: Bool
    @AppStorage(AuthorProfiles.settingKey) private var showProfiles = true

    var body: some View {
        let author = skill.author
        HStack(spacing: AtlasSpace.m) {
            mark(author).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: AtlasSpace.s) {
                    Text(skill.displayName)
                        .font(AtlasFont.rowTitle)
                        .lineLimit(1)
                    if let author {
                        Text(author.name)
                            .font(AtlasFont.caption)
                            .foregroundStyle(AtlasColor.muted)
                            .lineLimit(1)
                    }
                }
                Text(skill.manifest.description.isEmpty ? "No description" : skill.manifest.description)
                    .font(AtlasFont.caption)
                    .foregroundStyle(AtlasColor.muted)
                    .lineLimit(1)
            }
            Spacer(minLength: AtlasSpace.s)
            Image(systemName: "return")
                .font(AtlasFont.system(.caption, weight: .semibold))
                .foregroundStyle(AtlasColor.muted)
                .opacity(selected ? 1 : 0)
                .accessibilityHidden(true)
        }
        .padding(.horizontal, AtlasSpace.m)
        .frame(height: Self.height)
        .background(selected ? AtlasColor.selected : .clear, in: RoundedRectangle(cornerRadius: AtlasRadius.row, style: .continuous))
        .accessibilityElement(children: .combine)
    }

    /// Only avatars already loaded this launch: Quick Find never fetches profiles itself.
    @ViewBuilder
    private func mark(_ author: SkillAuthor?) -> some View {
        if let author {
            let image = showProfiles ? author.login.flatMap { AuthorProfiles.shared.loadedAvatar(for: $0) } : nil
            AuthorAvatar(name: author.name, image: image, size: 30)
        } else {
            UncreditedMark()
        }
    }
}

#if DEBUG
extension LibraryView {
    /// `ATLAS_SNAPSHOT_ONLY=quickfind`: the panel with nothing typed and with a sample query, light and dark.
    /// `ATLAS_SNAPSHOT_QUERY` overrides the sample.
    func runQuickFindSnapshots() async {
        let quickFind = QuickFind.shared
        if quickFind.model == nil { quickFind.model = model }
        let sample = ProcessInfo.processInfo.environment["ATLAS_SNAPSHOT_QUERY"]
            ?? model.skills.first { !$0.isCacheOnly }.map { String($0.displayName.prefix(4)) } ?? "review"
        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            NSApp.appearance = NSAppearance(named: appearance)
            let mode = appearance == .aqua ? "light" : "dark"
            for (name, query) in [("empty", ""), ("query", sample)] {
                quickFind.show(query: query)
                await SnapshotCapture.settle(1)
                SnapshotCapture.capture("quickfind-\(mode)-\(name)")
                quickFind.close()
                await SnapshotCapture.settle(0.4)
            }
        }
        quickFind.show(query: sample)
        quickFind.moveSelection(by: 1)
        await SnapshotCapture.settle(0.6)
        SnapshotCapture.capture("quickfind-dark-moved")
        quickFind.close()
        await SnapshotCapture.settle(0.3)
    }
}
#endif

/// While Quick Find is open, the library window behind it blurs and dims a little, so the panel is
/// the one thing in focus, the way a modal search sits over the page. The panel itself still opens
/// instantly; only the backdrop eases in. Reduce Transparency dims without blurring, and Reduce
/// Motion switches it without a fade.
struct QuickFindBackdrop: ViewModifier {
    let presented: Bool
    @Environment(\.atlasReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    private enum Look {
        static let blur: CGFloat = 8
        static let dim = 0.08
        /// Without the blur, a stronger dim does the separating on its own.
        static let solidDim = 0.18
    }

    func body(content: Content) -> some View {
        content
            // Opaque, so the blur doesn't fade the window's own edges to transparent.
            .blur(radius: presented && !reduceTransparency ? Look.blur : 0, opaque: true)
            .overlay {
                Color.black
                    .opacity(presented ? (reduceTransparency ? Look.solidDim : Look.dim) : 0)
                    .ignoresSafeArea()
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
            .animation(reduceMotion ? nil : AtlasMotion.easeOut(0.18), value: presented)
    }
}
