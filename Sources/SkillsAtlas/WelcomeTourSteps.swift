import AppKit
import AtlasCore
import KeyboardShortcuts
import SwiftUI

// MARK: - 1 Welcome

/// The scan's progress, then what it found, in the same space.
struct WelcomeScanResult: View {
    @Environment(\.atlasReduceMotion) private var reduceMotion
    let model: LibraryModel
    let library: WelcomeLibrary
    let arrived: Bool

    private static let logoLimit = 8

    var body: some View {
        ZStack(alignment: .top) {
            if arrived {
                VStack(spacing: AtlasSpace.m) {
                    Text(library.summary)
                        .font(AtlasFont.section)
                        .contentTransition(.numericText())
                    if !library.shownLogos(Self.logoLimit).isEmpty { logos }
                }
                .transition(.opacity)
            } else {
                AtlasProgress("Let’s find your skills")
                    .transition(.opacity)
            }
        }
        .frame(height: 70, alignment: .top)
        .animation(reduceMotion ? WelcomeMotion.crossfade : AtlasMotion.easeOut(0.3), value: arrived)
    }

    private var logos: some View {
        let agents = library.shownLogos(Self.logoLimit)
        let rest = library.logoAgents.count - agents.count
        return HStack(spacing: AtlasSpace.l) {
            ForEach(agents) { AgentLogo(agent: $0) }
            if rest > 0 {
                Text("+\(rest)").font(AtlasFont.metadata).foregroundStyle(AtlasColor.muted).monospacedDigit()
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(library.logoAgents.map(\.name).formatted(.list(type: .and)))
    }
}

extension WelcomeLibrary {
    fileprivate var logoAgents: [Agent] { skillCount > 0 ? agentsWithSkills : agents }
    fileprivate func shownLogos(_ limit: Int) -> [Agent] { Array(logoAgents.prefix(limit)) }
}

/// The lines under the sky: the ring on the sources step, and the lit wires on the agents step.
struct WelcomeTracks: View {
    @Environment(\.atlasReduceMotion) private var reduceMotion
    let layout: WelcomeLayout
    let library: WelcomeLibrary
    let sky: WelcomeLayout.SkyState

    var body: some View {
        let path = path
        ZStack {
            Canvas { context, _ in context.stroke(path, with: .color(AtlasColor.border), lineWidth: 1) }
                .id(sky)
                .transition(.opacity)
        }
        .animation(reduceMotion ? WelcomeMotion.crossfade : .easeOut(duration: 0.3), value: sky)
    }

    private var path: Path {
        switch sky.step {
        case .sources:
            let ring = layout.ring
            return Path(ellipseIn: CGRect(x: ring.centre.x - ring.radius, y: ring.centre.y - ring.radius,
                                          width: ring.radius * 2, height: ring.radius * 2))
        case .agents:
            let links = library.samples.isEmpty
                ? [layout.sampleLink(0, of: 1)] + library.shownAgents.indices.map { layout.agentLink($0, of: library.agentRows) }
                : layout.links(sky.sample, library)
            return links.reduce(into: Path()) { $0.addPath($1.path) }
        case .welcome, .find, .ready:
            return Path()
        }
    }
}

// MARK: - 2 Sources

/// A token on the ring for each installer. The ring and the stars along it are drawn by the scene.
struct WelcomeSources: View {
    let layout: WelcomeLayout
    let library: WelcomeLibrary

    var body: some View {
        let arcs = layout.arcs(library.sources)
        ZStack {
            ForEach(Array(library.sources.enumerated()), id: \.element.id) { index, source in
                let angle = arcs[index].middle
                let facing = cos(angle)
                let height = source.detail.isEmpty ? 17 : WelcomeLayout.labelSize.height
                token(source)
                    .help(source.help)
                    .position(layout.onRing(angle))
                    .welcomePart(index + 1)
                    .accessibilityHidden(true)
                VStack(alignment: facing > 0.35 ? .leading : facing < -0.35 ? .trailing : .center, spacing: 1) {
                    Text(source.name).font(AtlasFont.label)
                    if !source.detail.isEmpty {
                        Text(source.detail).font(AtlasFont.caption).foregroundStyle(AtlasColor.muted).monospacedDigit()
                    }
                }
                .lineLimit(1)
                .frame(width: WelcomeLayout.labelSize.width, height: height,
                       alignment: facing > 0.35 ? .leading : facing < -0.35 ? .trailing : .center)
                .contentShape(Rectangle())
                .help(source.help)
                .position(layout.labelCentre(angle, height: height))
                .welcomePart(index + 1)
                .accessibilityElement(children: .combine)
            }
        }
    }

    private func token(_ source: WelcomeLibrary.Source) -> some View {
        Group {
            switch source.mark {
            case .agent(let agent): AgentLogo(agent: agent)
            case .atlas: Image(nsImage: MenuBarOrb.image(alert: false, points: 18))
            case .symbol(let name): Image(systemName: name).font(AtlasFont.system(.body, weight: .medium))
            }
        }
        .modifier(WelcomeToken())
    }
}

/// A round seat for a logo, opaque so the ring and the wires end at its edge.
private struct WelcomeToken: ViewModifier {
    func body(content: Content) -> some View {
        content
            .frame(width: WelcomeLayout.tokenSide, height: WelcomeLayout.tokenSide)
            .background(AtlasColor.canvas, in: Circle())
            .overlay(Circle().strokeBorder(AtlasColor.border))
    }
}

// MARK: - 3 Agents

/// Skills on the left, agents on the right and the orb between them. Choosing a skill lights the
/// wires to the agents that can read it, and the stars move to the lit wires.
struct WelcomeAgents: View {
    @Environment(\.atlasReduceMotion) private var reduceMotion
    let layout: WelcomeLayout
    let library: WelcomeLibrary
    @Binding var sample: Int

    var body: some View {
        let agents = library.shownAgents
        let rows = library.agentRows
        let readers = library.samples.indices.contains(sample) ? library.samples[sample].readers : agents
        ZStack {
            VStack(spacing: WelcomeLayout.rowSpacing) {
                if library.samples.isEmpty {
                    placeholder
                } else {
                    ForEach(Array(library.samples.enumerated()), id: \.element.id) { index, item in row(item, index) }
                }
            }
            .frame(width: layout.sampleWidth)
            .position(x: layout.stage.minX + layout.sampleWidth / 2, y: layout.hub.y)
            .welcomePart(1)
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Skills")

            VStack(spacing: WelcomeLayout.rowSpacing) {
                ForEach(agents) { agent in
                    agentRow(agent.name, reads: readers.contains(agent)) { AgentLogo(agent: agent) }
                }
                if library.hiddenAgentCount > 0 {
                    let others = library.hiddenReaders(of: sample)
                    agentRow("\(others.isEmpty ? library.hiddenAgentCount : others.count) more", reads: !others.isEmpty) {
                        Image(systemName: "ellipsis")
                    }
                    .help(others.map(\.name).formatted(.list(type: .and)))
                }
            }
            .frame(width: WelcomeLayout.agentWidth)
            .position(x: layout.stage.maxX - WelcomeLayout.agentWidth / 2, y: layout.hub.y)
            .welcomePart(3)
            .animation(reduceMotion ? WelcomeMotion.crossfade : AtlasMotion.easeOut(0.25), value: sample)
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Agents")

            if rows == 0 { noAgents }
            arrowKeys
        }
    }

    private func row(_ item: WelcomeLibrary.Sample, _ index: Int) -> some View {
        let selected = index == sample
        let count = item.readers.count
        return Button { sample = index } label: {
            VStack(alignment: .leading, spacing: 1) {
                Text(item.name).font(AtlasFont.rowTitle)
                Text("\(count) \(count == 1 ? "agent" : "agents")")
                    .font(AtlasFont.caption)
                    .foregroundStyle(AtlasColor.muted)
                    .monospacedDigit()
            }
            .lineLimit(1)
            .frame(maxWidth: .infinity, minHeight: layout.rowHeight, alignment: .leading)
        }
        .buttonStyle(AtlasRowButtonStyle())
        .background(selected ? AtlasColor.selected : .clear, in: RoundedRectangle(cornerRadius: AtlasRadius.row, style: .continuous))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(item.name)
        .accessibilityValue(count == 0 ? "No agent on this Mac reads it"
                            : "Read by " + item.readers.map(\.name).formatted(.list(type: .and)))
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction { sample = index }
    }

    private var placeholder: some View {
        Text("Your First Skill")
            .font(AtlasFont.rowTitle)
            .foregroundStyle(AtlasColor.muted)
            .padding(.horizontal, AtlasSpace.s)
            .frame(maxWidth: .infinity, minHeight: layout.rowHeight, alignment: .leading)
            .overlay {
                RoundedRectangle(cornerRadius: AtlasRadius.row, style: .continuous)
                    .strokeBorder(AtlasColor.border, style: StrokeStyle(lineWidth: 1, dash: [4, 4]))
            }
    }

    private func agentRow(_ name: String, reads: Bool, @ViewBuilder mark: () -> some View) -> some View {
        HStack(spacing: AtlasSpace.s) {
            mark().modifier(WelcomeToken())
            Text(name).font(AtlasFont.label).lineLimit(1)
            Spacer(minLength: 0)
        }
        .frame(height: layout.rowHeight)
        .opacity(reads ? 1 : 0.35)
        .accessibilityElement(children: .combine)
        .accessibilityValue(reads ? "Can read it" : "")
    }

    private var noAgents: some View {
        Text("No coding agents found yet")
            .font(AtlasFont.label)
            .foregroundStyle(AtlasColor.muted)
            .multilineTextAlignment(.leading)
            .frame(width: WelcomeLayout.agentWidth, alignment: .leading)
            .position(x: layout.stage.maxX - WelcomeLayout.agentWidth / 2, y: layout.hub.y)
            .welcomePart(3)
    }

    /// ↑ and ↓ choose a skill, as in the library's list.
    private var arrowKeys: some View {
        Group {
            Button("Previous Skill") { sample = max(0, sample - 1) }.keyboardShortcut(.upArrow, modifiers: [])
            Button("Next Skill") { sample = min(max(0, library.samples.count - 1), sample + 1) }.keyboardShortcut(.downArrow, modifiers: [])
        }
        .opacity(0)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

// MARK: - 4 Find

/// The person's own Quick Find shortcut as key caps. Holding a key presses its cap, and the whole
/// shortcut lights them. With no shortcut set, ⌘F, which opens the same search in the library.
struct WelcomeKeys: View {
    @Environment(\.atlasReduceMotion) private var reduceMotion
    let tour: WelcomeTour
    @State private var held: NSEvent.ModifierFlags = []
    @State private var monitor: Any?

    @MainActor static var shortcut: KeyboardShortcuts.Shortcut? { KeyboardShortcuts.getShortcut(for: .quickFind) }

    private struct Cap: Identifiable {
        let symbol: String
        var name: String?
        var modifier: NSEvent.ModifierFlags?
        var id: String { symbol }
    }

    var body: some View {
        let done = tour.triedQuickFind
        VStack(alignment: .leading, spacing: AtlasSpace.m) {
            HStack(spacing: AtlasSpace.s) {
                ForEach(caps) { cap in
                    WelcomeKeyCap(symbol: cap.symbol, name: cap.name, lit: done,
                                  pressed: cap.modifier.map(held.contains) ?? false)
                }
            }
            .accessibilityElement(children: .ignore)
            .help(Self.shortcut == nil ? "Set a Quick Find shortcut in Settings to search from any app."
                                       : "Change the shortcut in Settings, under General.")
            .accessibilityLabel("Shortcut: " + caps.map { $0.name ?? $0.symbol }.joined(separator: " "))

            Label("That’s it", systemImage: "checkmark")
                .font(AtlasFont.label)
                .opacity(done ? 1 : 0)
                .accessibilityHidden(!done)
        }
        .animation(reduceMotion ? WelcomeMotion.crossfade : AtlasMotion.easeOut(0.25), value: done)
        .onAppear(perform: watch)
        .onDisappear {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
        }
        .onChange(of: done) { _, done in
            guard done, NSWorkspace.shared.isVoiceOverEnabled else { return }
            AccessibilityNotification.Announcement("That’s the Quick Find shortcut.").post()
        }
    }

    private func watch() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.flagsChanged, .keyDown]) { event in
            if event.type == .flagsChanged {
                held = event.modifierFlags.intersection([.command, .option, .control, .shift])
                return event
            }
            // The global shortcut arrives through Quick Find. ⌘F, standing in for it, is seen only here.
            guard Self.shortcut == nil, event.modifierFlags.intersection([.command, .option, .control, .shift]) == .command,
                  event.charactersIgnoringModifiers?.lowercased() == "f", tour.takesQuickFindShortcut() else { return event }
            return nil
        }
    }

    private var caps: [Cap] {
        let modifiers: [(NSEvent.ModifierFlags, String, String)] = [
            (.control, "⌃", "control"), (.option, "⌥", "option"), (.shift, "⇧", "shift"), (.command, "⌘", "command")
        ]
        guard let shortcut = Self.shortcut else {
            return [Cap(symbol: "⌘", name: "command", modifier: .command), Cap(symbol: "F")]
        }
        let key = shortcut.description.filter { !"⌃⌥⇧⌘".contains($0) }
        return modifiers.filter { shortcut.modifiers.contains($0.0) }.map { Cap(symbol: $0.1, name: $0.2, modifier: $0.0) }
            + [Cap(symbol: key)]
    }
}

private struct WelcomeKeyCap: View {
    @Environment(\.atlasReduceMotion) private var reduceMotion
    let symbol: String
    let name: String?
    let lit: Bool
    let pressed: Bool

    private static let side: CGFloat = 64
    private static let travel: CGFloat = 3

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: AtlasRadius.tile, style: .continuous)
        let down = pressed || lit
        VStack(spacing: 2) {
            Text(symbol).font(name == nil ? AtlasFont.heading : AtlasFont.system(.heading, weight: .medium))
            if let name { Text(name).font(AtlasFont.caption).opacity(0.72) }
        }
        .foregroundStyle(lit ? AtlasColor.canvas : AtlasColor.ink)
        .lineLimit(1)
        .padding(.horizontal, AtlasSpace.s)
        .frame(minWidth: Self.side, minHeight: Self.side)
        .background(lit ? AtlasColor.ink : pressed ? AtlasColor.selected : AtlasColor.canvas, in: shape)
        .overlay(shape.strokeBorder(lit ? AtlasColor.ink : AtlasColor.border))
        .offset(y: down && !reduceMotion ? Self.travel : 0)
        // The cap's side, which the press pushes it into.
        .background { shape.fill(AtlasColor.selected).overlay(shape.strokeBorder(AtlasColor.border)).offset(y: Self.travel) }
        .fixedSize()
        .animation(AtlasMotion.press, value: pressed)
        .animation(AtlasMotion.press, value: lit)
        .padding(.bottom, Self.travel)
    }
}

/// Quick Find with the person's own skills in it: dim until the shortcut is pressed.
struct WelcomeSearchCard: View {
    @Environment(\.atlasReduceMotion) private var reduceMotion
    let layout: WelcomeLayout
    let model: LibraryModel
    let lit: Bool

    var body: some View {
        let results = QuickFindSearch.results(model.skills, version: model.skillsVersion, query: "", recent: model.recentlyOpened).prefix(3)
        // The panel's own shape: its 26 pt search pill plus the 8 pt inset.
        let shape = RoundedRectangle(cornerRadius: 34, style: .continuous)
        VStack(spacing: 0) {
            HStack(spacing: AtlasSpace.s) {
                Image(systemName: "magnifyingglass").font(AtlasFont.system(.body, weight: .medium)).frame(width: 28)
                Text("Find a skill in your library").font(AtlasFont.detail)
                Spacer(minLength: 0)
            }
            .foregroundStyle(AtlasColor.muted)
            .padding(.leading, 10)
            .frame(height: 52)
            .overlay(Capsule().strokeBorder(lit ? AtlasColor.focus.opacity(0.6) : AtlasColor.border))
            .padding(AtlasSpace.s)
            AtlasDivider()
            VStack(spacing: 0) {
                if results.isEmpty {
                    Text("No skills in your library yet")
                        .font(AtlasFont.caption)
                        .foregroundStyle(AtlasColor.muted)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ForEach(Array(results.enumerated()), id: \.element.id) { index, skill in
                        QuickFindRow(skill: skill, selected: lit && index == 0)
                    }
                    Spacer(minLength: 0)
                }
            }
            .padding(AtlasSpace.s)
            .opacity(lit ? 1 : 0.45)
        }
        .frame(width: layout.card.width, height: layout.card.height)
        .background(AtlasColor.canvas, in: shape)
        .clipShape(shape)
        .overlay(shape.strokeBorder(AtlasColor.border))
        .shadow(color: .black.opacity(lit ? 0.16 : 0.05), radius: lit ? 22 : 8, y: lit ? 10 : 3)
        .position(x: layout.card.midX, y: layout.card.midY)
        .welcomePart(1)
        .animation(reduceMotion ? WelcomeMotion.crossfade : AtlasMotion.easeOut(0.3), value: lit)
        .allowsHitTesting(false)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(results.isEmpty ? "Quick Find, with no skills yet"
                            : "Quick Find, listing " + results.map(\.displayName).formatted(.list(type: .and)))
    }
}

// MARK: - 5 Ready

/// What Health and Updates will tell them, with what they say now.
struct WelcomeReady: View {
    let layout: WelcomeLayout
    let model: LibraryModel
    let library: WelcomeLibrary

    var body: some View {
        AtlasCard {
            VStack(spacing: 0) {
                row(.health, "Spots risky or broken skills", health.text, attention: health.attention)
                    .help("Looks for risky scripts, hidden instructions and broken files.")
                AtlasDivider().padding(.horizontal, AtlasSpace.l)
                row(.updates, "Shows when there’s a newer version", updates.text, attention: false)
                    .help("Compares skills with where they came from, when you ask.")
            }
        }
        .frame(width: layout.ready.width)
        .padding(.top, 82)
        .frame(height: layout.ready.height, alignment: .top)
        .position(x: layout.ready.midX, y: layout.ready.midY)
        .welcomePart(2)
    }

    private func row(_ filter: LibraryFilter, _ detail: String, _ status: String, attention: Bool) -> some View {
        HStack(spacing: AtlasSpace.m) {
            Image(systemName: filter.icon)
                .font(AtlasFont.system(.body))
                .frame(width: 20)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(filter.title).font(AtlasFont.label)
                Text(detail).font(AtlasFont.caption).foregroundStyle(AtlasColor.muted)
            }
            Spacer(minLength: AtlasSpace.s)
            Text(status)
                .font(AtlasFont.label)
                .foregroundStyle(attention ? AtlasColor.warning : AtlasColor.muted)
                .monospacedDigit()
                .fixedSize()
        }
        .lineLimit(1)
        .padding(.horizontal, AtlasSpace.l)
        .frame(height: 64)
        .accessibilityElement(children: .combine)
    }

    private var health: (text: String, attention: Bool) {
        if library.skillCount == 0, model.hasLoaded { return ("Nothing to check", false) }
        guard model.healthReport != nil else { return ("Checking…", false) }
        let count = model.healthAttentionCount
        return count == 0 ? ("All clear", false) : ("\(count.formatted()) to review", true)
    }

    private var updates: (text: String, attention: Bool) {
        let count = model.outdatedSkillIDs.count
        if count > 0 { return ("\(count.formatted()) available", false) }
        if UpdatesStore.shared.checking { return ("Checking…", false) }
        return (UpdatesStore.shared.checkedAt == nil ? "Not checked yet" : "Up to date", false)
    }
}

// MARK: - Snapshots

#if DEBUG
extension LibraryView {
    /// `ATLAS_SNAPSHOT_ONLY=welcome`: every step at 1180 × 770, light and dark, the first step and the
    /// busiest at the minimum window, and the steps an empty library changes, in a window of their own.
    func runWelcomeSnapshots() async {
        while model.healthReport == nil { await SnapshotCapture.settle(0.2) }
        let tour = model.tour
        tour.start()
        func shot(_ name: String) async {
            await SnapshotCapture.settle(0.8)
            SnapshotCapture.capture(name)
        }
        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            NSApp.appearance = NSAppearance(named: appearance)
            let mode = appearance == .aqua ? "light" : "dark"
            SnapshotCapture.prepareWindow(width: 1180, height: 770)
            for step in WelcomeTour.Step.allCases {
                tour.go(to: step)
                await shot("welcome-\(step)-\(mode)")
            }
            SnapshotCapture.prepareWindow(width: 1015, height: 560)
            for step in [WelcomeTour.Step.welcome, .agents] {
                tour.go(to: step)
                await shot("welcome-\(step)-\(mode)-1015")
            }
        }
        // The shortcut can't be pressed in a run, so light its keys the way it would.
        NSApp.appearance = NSAppearance(named: .aqua)
        SnapshotCapture.prepareWindow(width: 1180, height: 770)
        tour.go(to: .find)
        tour.noteQuickFindTried()
        await shot("welcome-find-light-pressed")

        // The library and its toolbar come back when the tour closes.
        tour.end()
        await shot("welcome-closed-light")

        // A new Mac: a home with nothing in it, and no apps found.
        let home = FileManager.default.temporaryDirectory.appending(path: "skills-atlas-empty-\(ProcessInfo.processInfo.processIdentifier)",
                                                                    directoryHint: .isDirectory)
        let empty = LibraryModel(library: Library(home: home, stateDirectory: home.appending(path: "state"), environment: [:],
                                                  applications: .none))
        await empty.reload()
        empty.tour.start()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1180, height: 770),
                              styleMask: [.titled, .fullSizeContentView], backing: .buffered, defer: false)
        window.titlebarAppearsTransparent = true
        window.contentView = NSHostingView(rootView: WelcomeTourView(model: empty, tour: empty.tour, findSkill: {}))
        NSApp.windows.filter { $0.isVisible && $0 != window }.forEach { $0.orderOut(nil) }
        window.setContentSize(NSSize(width: 1180, height: 770))
        window.center()
        window.makeKeyAndOrderFront(nil)
        for step in [WelcomeTour.Step.welcome, .sources, .agents, .ready] {
            empty.tour.go(to: step)
            await shot("welcome-\(step)-empty")
        }
        window.orderOut(nil)
    }
}
#endif
