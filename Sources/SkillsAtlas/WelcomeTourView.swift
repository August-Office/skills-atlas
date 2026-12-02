import Accessibility
import AppKit
import AtlasCore
import SwiftUI

/* ─────────────────────────────────────────────────────────
 * WELCOME TOUR STORYBOARD
 *
 * One orb and one sky, kept on screen for all five steps. Each
 * star is one of the person's skills; a step only rearranges them.
 *
 *  Opening
 *    0ms   orb fades in, lit from below
 *  250ms   title, then line, then scan status (60 ms apart)
 *  while the scan runs, the light travels round the orb
 *  scan done   the light settles below, the stars leave the orb
 *              for the sky, the count takes the progress line's place
 *
 *  Between steps
 *    0ms   old text and illustration fade out (120 ms)
 *    0ms   orb moves to its next place and turns its light
 *    0ms   stars follow in three waves, 45 ms apart
 *   80ms   title, text and the illustration's parts enter from the
 *          side the person is heading to, 14 pt, 45 ms apart
 *
 *  1 Welcome   orb large, sky round it
 *  2 Sources   orb in the middle of a ring, stars sorted by installer
 *  3 Agents    orb between a skill and its agents, stars along the wires.
 *              Choosing another skill re-routes them
 *  4 Find      orb half behind the search card. Holding a key of the
 *              shortcut presses its cap; the whole shortcut raises the
 *              orb, the stars line up as rays and the card lights
 *  5 Ready     orb grows into the horizon, stars spread into a night
 *              sky, and skills that need a look turn ember
 *
 * Every move is a spring without bounce on state, so going back
 * part-way picks up where things are. Reduce Motion: each step
 * crossfades in place, and the light doesn't travel.
 * ───────────────────────────────────────────────────────── */
enum WelcomeMotion {
    /// The orb crossing the window: the one large move, so the slowest.
    static let orb = Animation.spring(duration: 0.75, bounce: 0)
    static func stars(wave: Int) -> Animation { .spring(duration: 0.8, bounce: 0).delay(Double(wave) * 0.045) }
    static let waves = 3
    static let entrance = Animation.spring(duration: 0.45, bounce: 0)
    static let entranceDelay = 0.08
    static let entranceStep = 0.045
    static let travel: CGFloat = 14
    static let exit = Animation.easeOut(duration: 0.12)
    static let crossfade = Animation.easeOut(duration: 0.2)
    /// The light's trip round the orb while the scan runs: one step of it, and how far it turns.
    static let scanStep = 0.4
    static let scanTurn: CGFloat = .pi / 5
    /// How long after opening the first words come in.
    static let opening = 0.25
}

struct WelcomeTourView: View {
    let model: LibraryModel
    let tour: WelcomeTour
    let findSkill: () -> Void

    @Environment(\.atlasReduceMotion) private var reduceMotion
    @AccessibilityFocusState private var focusedHeading: WelcomeTour.Step?
    @FocusState private var primaryFocused: Bool
    @State private var library = WelcomeLibrary()
    @State private var sample = 0
    @State private var opened = false
    /// The scan has finished and its stars may leave the orb.
    @State private var arrived = false
    /// Where the light is on its trip round the orb, while the scan runs.
    @State private var scanAngle: CGFloat = .pi / 2

    private var step: WelcomeTour.Step { tour.step }
    private var sky: WelcomeLayout.SkyState {
        .init(step: step, sample: sample, found: tour.triedQuickFind, arrived: arrived)
    }

    var body: some View {
        GeometryReader { proxy in
            let layout = WelcomeLayout(size: proxy.size)
            ZStack {
                AtlasColor.canvas
                WelcomeTitleBar().frame(width: 0, height: 0).accessibilityHidden(true)
                scene(layout)
                    .id(reduceMotion ? step.rawValue : 0)
                    .transition(.opacity)
                illustration(layout)
                    .id(step)
                    .transition(stepTransition)
                words(layout)
                    .id(step)
                    .transition(stepTransition)
                controls(layout)
            }
            .animation(reduceMotion ? WelcomeMotion.crossfade : WelcomeMotion.exit, value: step)
        }
        .ignoresSafeArea()
        .font(AtlasFont.body)
        .foregroundStyle(AtlasColor.ink)
        .tint(AtlasColor.ink)
        .contentShape(Rectangle())
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Welcome Tour")
        .accessibilityAddTraits(.isModal)
        .onChange(of: model.skillsVersion, initial: true) { library = WelcomeLibrary(model) }
        .onChange(of: model.agentStatuses, initial: true) { library = WelcomeLibrary(model) }
        .onChange(of: step) { announce() }
        .task { open() }
        .task(id: model.hasLoaded && opened) { await followScan() }
    }

    private var stepTransition: AnyTransition {
        reduceMotion ? .opacity : .asymmetric(insertion: .identity, removal: .opacity)
    }

    // MARK: Opening

    private func open() {
        primaryFocused = true
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.6)) { opened = true }
        focusedHeading = step
    }

    /// Turns the light until the scan is done, then lets the stars out.
    private func followScan() async {
        guard opened else { return }
        if model.hasLoaded {
            // A quick scan is done before the orb has arrived. Let it.
            if !reduceMotion { try? await Task.sleep(for: .seconds(WelcomeMotion.opening + 0.35)) }
            guard !Task.isCancelled else { return }
            arrived = true
            return
        }
        guard !reduceMotion else { return }
        while !Task.isCancelled {
            withAnimation(.linear(duration: WelcomeMotion.scanStep)) { scanAngle += WelcomeMotion.scanTurn }
            try? await Task.sleep(for: .seconds(WelcomeMotion.scanStep))
        }
    }

    private func announce() {
        focusedHeading = step
        primaryFocused = true
        guard NSWorkspace.shared.isVoiceOverEnabled else { return }
        var text = AttributedString("\(step.position). \(WelcomeCopy(step: step, library: library).title)")
        text.accessibilitySpeechAnnouncementPriority = .high
        AccessibilityNotification.Announcement(text).post()
    }

    // MARK: Scene

    /// The sky, the horizon and the orb: everything that carries on from one step to the next.
    private func scene(_ layout: WelcomeLayout) -> some View {
        var orb = layout.orb(step, found: tour.triedQuickFind)
        if step == .welcome, !arrived, !reduceMotion {
            orb.direction = CGVector(dx: cos(scanAngle), dy: sin(scanAngle))
        }
        let flagged = flaggedSkillIDs
        let stars = layout.sky(sky, library, flagged: flagged)
        return ZStack {
            WelcomeTracks(layout: layout, library: library, sky: sky)
            ForEach(0..<WelcomeMotion.waves, id: \.self) { wave in
                let indices = stars.indices.filter { $0 % WelcomeMotion.waves == wave }
                WelcomeSky(stars: indices.map { stars[$0] }, side: library.starSide,
                           flagged: indices.map { flagged.contains(library.stars[$0].skillID) }, ember: step == .ready)
                    .animation(reduceMotion ? nil : WelcomeMotion.stars(wave: wave), value: sky)
            }
            // A new scan is a new sky, not the old one rearranged.
            .id(library.stars.count)

            AtlasHorizon()
                .opacity(step == .ready ? 1 : 0)
                .animation(reduceMotion ? nil : .easeOut(duration: step == .ready ? 0.35 : 0.2).delay(step == .ready ? 0.35 : 0), value: step)
                .frame(maxHeight: .infinity, alignment: .bottom)

            AtlasOrbLayer(direction: orb.direction, glow: orb.glow)
                .frame(width: orb.side, height: orb.side)
                .position(orb.centre)
                .animation(reduceMotion ? nil : WelcomeMotion.orb, value: sky)
                .opacity(opened ? orb.opacity : 0)
                // Gone only once it has nearly the horizon's size, and back before it shrinks.
                .animation(reduceMotion ? nil : .easeOut(duration: 0.3).delay(step == .ready ? 0.4 : 0), value: step)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private var flaggedSkillIDs: Set<String> {
        let items = model.healthReport?.items ?? []
        return Set(items.filter { $0.severity == .critical || $0.severity == .warning }.flatMap(\.skillIDs))
    }

    // MARK: Steps

    @ViewBuilder
    private func illustration(_ layout: WelcomeLayout) -> some View {
        WelcomeEntering(forward: tour.movesForward) {
            switch step {
            case .welcome: Color.clear.accessibilityHidden(true)
            case .sources: WelcomeSources(layout: layout, library: library)
            case .agents: WelcomeAgents(layout: layout, library: library, sample: $sample)
            case .find: WelcomeSearchCard(layout: layout, model: model, lit: tour.triedQuickFind)
            case .ready: WelcomeReady(layout: layout, model: model, library: library)
            }
        }
    }

    private func words(_ layout: WelcomeLayout) -> some View {
        let copy = WelcomeCopy(step: step, library: library)
        return WelcomeEntering(forward: tour.movesForward, delay: step == .welcome && !arrived ? WelcomeMotion.opening : WelcomeMotion.entranceDelay) {
            switch step {
            case .welcome:
                VStack(spacing: AtlasSpace.xs) {
                    heading(copy.title).welcomePart(0)
                    detail(copy.text).multilineTextAlignment(.center).welcomePart(1)
                    WelcomeScanResult(model: model, library: library, arrived: arrived)
                        .padding(.top, AtlasSpace.l + AtlasSpace.xs)
                        .welcomePart(2)
                }
                .frame(width: 520, height: WelcomeLayout.welcomeCopyHeight, alignment: .top)
                .position(layout.welcomeCopyCentre)
            case .ready:
                VStack(spacing: AtlasSpace.xs) {
                    heading(copy.title).welcomePart(0)
                    detail(copy.text).multilineTextAlignment(.center).welcomePart(1)
                }
                .frame(width: layout.ready.width, height: layout.ready.height, alignment: .top)
                .position(x: layout.ready.midX, y: layout.ready.midY)
            case .sources, .agents, .find:
                VStack(alignment: .leading, spacing: AtlasSpace.s) {
                    heading(copy.title).welcomePart(0)
                    detail(copy.text).welcomePart(1)
                    if step == .find {
                        WelcomeKeys(tour: tour)
                            .padding(.top, AtlasSpace.l)
                            .welcomePart(2)
                    }
                }
                .frame(width: layout.copy.width, height: layout.copy.height, alignment: .leading)
                .position(x: layout.copy.midX, y: layout.copy.midY)
            }
        }
    }

    private func heading(_ text: String) -> some View {
        Text(text)
            .atlasTitle()
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityAddTraits(.isHeader)
            .accessibilityValue(step.position)
            .accessibilityFocused($focusedHeading, equals: step)
    }

    private func detail(_ text: String) -> some View {
        Text(text)
            .font(AtlasFont.body)
            .lineSpacing(3)
            .foregroundStyle(AtlasColor.muted)
            .fixedSize(horizontal: false, vertical: true)
    }

    // MARK: Controls

    private func controls(_ layout: WelcomeLayout) -> some View {
        ZStack {
            HStack {
                Button("Back") { tour.goBack() }
                    .keyboardShortcut(.leftArrow, modifiers: [])
                    .opacity(step == .welcome ? 0 : 1)
                    .disabled(step == .welcome)
                    .accessibilityHidden(step == .welcome)
                    .help("Go back one step (←)")
                Spacer()
                Button("Skip") { tour.end() }
                    .keyboardShortcut(.cancelAction)
                    .opacity(step == .ready ? 0 : 1)
                    // Escape still closes the last step; there's only nothing left to skip.
                    .accessibilityHidden(step == .ready)
                    .allowsHitTesting(step != .ready)
                    .help("Skip the tour (Esc)")
            }
            .buttonStyle(AtlasRowButtonStyle())
            .font(AtlasFont.label)
            .foregroundStyle(AtlasColor.muted)
            .padding(.horizontal, AtlasSpace.l)
            .overlay { WelcomeDots(tour: tour, library: library) }
            .frame(height: 34)
            .position(x: layout.size.width / 2, y: 50)

            let ready = step == .ready
            let choosesSkill = ready && library.skillCount == 0 && model.hasLoaded
            HStack(spacing: AtlasSpace.s) {
                if ready {
                    Button { finish(finding: true) } label: { actionLabel("Find a Skill") }
                        .buttonStyle(AtlasButtonStyle(prominent: choosesSkill))
                        .keyboardShortcut(choosesSkill ? .defaultAction : nil)
                        .help("Search Skills.sh from Home")
                        .transition(.opacity)
                }
                Button {
                    ready ? finish(finding: false) : tour.advance()
                } label: {
                    actionLabel(ready ? "Open Library" : "Continue")
                }
                .buttonStyle(AtlasButtonStyle(prominent: !choosesSkill))
                .keyboardShortcut(choosesSkill ? nil : .defaultAction)
                .focused($primaryFocused)
                .help(ready ? "Close the tour (Return)" : "Go to the next step (Return)")
            }
            .position(ready ? CGPoint(x: layout.ready.midX, y: layout.ready.maxY - 16) : layout.continueCentre)
            .animation(reduceMotion ? nil : WelcomeMotion.orb, value: step)

            // → does what Continue does, until there's nowhere further to go.
            Button("Next Step") { tour.advance() }
                .keyboardShortcut(.rightArrow, modifiers: [])
                .opacity(0)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }

    private func actionLabel(_ title: String) -> some View {
        Text(title).frame(minWidth: 96).contentTransition(.opacity)
    }

    private func finish(finding: Bool) {
        tour.end()
        if finding { findSkill() }
    }
}

/// The tour's words. Titles are also what VoiceOver hears for each dot.
@MainActor
struct WelcomeCopy {
    let step: WelcomeTour.Step
    let library: WelcomeLibrary

    var title: String {
        switch step {
        case .welcome: "Welcome to Skills Atlas"
        case .sources: "Where They Come From"
        case .agents: "One Skill, Many Agents"
        case .find: "Find Any Skill"
        case .ready: "You’re All Set"
        }
    }

    /// One short sentence. The illustration says the rest.
    var text: String {
        switch step {
        case .welcome: "All your agents’ skills, in one place."
        case .sources: library.skillCount == 0 ? "Skills can come from any of these." : "See who added each skill."
        case .agents: library.samples.isEmpty ? "Your agents can share the same skill." : "Choose a skill to see which agents can read it."
        case .find: WelcomeKeys.shortcut == nil ? "Press ⌘F to search your library." : "Press the shortcut to search from any app."
        case .ready: "New skills show up here on their own."
        }
    }
}

/// The step dots: square, like the stars. Each is a button.
private struct WelcomeDots: View {
    @Environment(\.atlasReduceMotion) private var reduceMotion
    let tour: WelcomeTour
    let library: WelcomeLibrary

    var body: some View {
        HStack(spacing: 0) {
            ForEach(WelcomeTour.Step.allCases) { step in
                let current = step == tour.step
                let title = WelcomeCopy(step: step, library: library).title
                Button { tour.go(to: step) } label: {
                    Rectangle()
                        .fill(current ? AtlasColor.ink : AtlasColor.muted.opacity(0.5))
                        .frame(width: current ? 18 : 6, height: 6)
                        .frame(width: current ? 30 : 18, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(WelcomeDotStyle())
                .accessibilityLabel("\(step.position): \(title)")
                .accessibilityAddTraits(current ? .isSelected : [])
                .help(title)
            }
        }
        .animation(reduceMotion ? nil : AtlasMotion.selection, value: tour.step)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Steps")
    }
}

private struct WelcomeDotStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { Dot(label: configuration.label) }

    private struct Dot: View {
        @Environment(\.isFocused) private var focused
        @State private var hovered = false
        let label: ButtonStyle.Configuration.Label

        var body: some View {
            label
                .brightness(hovered ? -0.1 : 0)
                .overlay {
                    if focused { RoundedRectangle(cornerRadius: AtlasRadius.badge, style: .continuous).strokeBorder(AtlasColor.focus) }
                }
                .onHover { hovered = $0 }
        }
    }
}

// MARK: - Entrances

extension EnvironmentValues {
    /// The entrance a step's parts share: whether it has started, how far off they start and when.
    fileprivate var welcomeEntrance: WelcomeEntrance {
        get { self[WelcomeEntrance.self] }
        set { self[WelcomeEntrance.self] = newValue }
    }
}

private struct WelcomeEntrance: EnvironmentKey {
    var shown = true
    var offset: CGFloat = 0
    var delay: Double = 0

    static let defaultValue = WelcomeEntrance()
}

/// Holds a step's parts at their start until it appears, then lets each in on its own delay.
private struct WelcomeEntering<Content: View>: View {
    @Environment(\.atlasReduceMotion) private var reduceMotion
    @State private var shown = false
    let forward: Bool
    let delay: Double
    @ViewBuilder let content: Content

    init(forward: Bool, delay: Double = WelcomeMotion.entranceDelay, @ViewBuilder content: () -> Content) {
        self.forward = forward
        self.delay = delay
        self.content = content()
    }

    var body: some View {
        ZStack { content }
            .environment(\.welcomeEntrance, WelcomeEntrance(shown: shown || reduceMotion,
                                                            offset: forward ? WelcomeMotion.travel : -WelcomeMotion.travel, delay: delay))
            .onAppear { shown = true }
    }
}

extension View {
    /// One part of a step, by its place in the entrance. Keeps its space while it waits.
    func welcomePart(_ index: Int) -> some View { modifier(WelcomePart(index: index)) }
}

private struct WelcomePart: ViewModifier {
    @Environment(\.welcomeEntrance) private var entrance
    let index: Int

    func body(content: Content) -> some View {
        content
            .opacity(entrance.shown ? 1 : 0)
            .offset(x: entrance.shown ? 0 : entrance.offset)
            .animation(WelcomeMotion.entrance.delay(entrance.delay + Double(index) * WelcomeMotion.entranceStep), value: entrance.shown)
    }
}
