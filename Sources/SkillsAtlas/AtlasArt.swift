import SwiftUI

/* ─────────────────────────────────────────────────────────
 * ORB INTERACTION STORYBOARD
 *
 * The orb on Home is lit by the pointer, like an eclipse turning
 * toward its light. On its own it only breathes.
 *
 *   always      the aura breathes: reach ±1 px, brightness ±10%,
 *               one slow cycle every 3.6 s, played by Core Animation
 *               as about 13 frames a second, and paused wherever it
 *               can't be seen: window hidden, minimised, covered or on
 *               another Space, or Home scrolled past the orb
 *   rest        lit from below: dark cap on top, glowing rim, aura
 *               strongest round the bottom
 *   pointer in  the lit side and the aura turn to face the pointer
 *               (spring, 0.6 s, no bounce), and the orb leans up to
 *               4 px (6 pt) toward it, further the further away it is,
 *               in whole pixels so the dither grid stays crisp
 *   moving      keeps facing the pointer; every move retargets the
 *               same spring, so it never jumps
 *   coming near aura widens 6 → 9 px and brightens up to 25%
 *               as the pointer comes within 360 pt
 *   pointer out turns and leans back to rest (slower spring, 0.9 s)
 *
 * Reduce Motion: the orb stays at rest and doesn't breathe.
 * ───────────────────────────────────────────────────────── */

enum OrbMotion {
    /// Where the light comes from when the pointer is away: straight below.
    static let restDirection = CGVector(dx: 0, dy: 1)
    /// Turning toward the pointer: quick enough to feel attached, soft enough to feel heavy.
    static let follow = Animation.spring(duration: 0.6, bounce: 0)
    /// Turning back after the pointer leaves: slower, so it reads as settling, not snapping.
    static let settle = Animation.spring(duration: 0.9, bounce: 0)
    /// The aura starts to swell inside this distance from the orb's centre, in points.
    static let nearDistance: CGFloat = 360
    /// One breath of the aura, in seconds.
    static let pulsePeriod: Double = 3.6
    /// How far the orb leans toward the pointer, in bitmap pixels.
    static let maxLean: CGFloat = 4
    /// The pointer distance, in points, at which the lean reaches its maximum.
    static let leanDistance: CGFloat = 420
}

/// Home's hero: a glowing orb, the world Atlas holds up, drawn as a 1-bit bitmap with ordered
/// (Bayer) dithering. A dark cap sits away from the light, the lit body faces it and the edge glows.
/// The orb takes the foreground colour; only the aura round it is coloured, hot at the edge and
/// cooling outward. Shaded live, so the light can follow the pointer.
struct AtlasOrb: View, Animatable {
    /// Unit-ish vector toward the light, in view coordinates (y down). Normalised when drawn.
    var direction: CGVector = OrbMotion.restDirection
    /// 0 at rest, 1 with the pointer close: widens and brightens the aura.
    var glow: CGFloat = 0
    /// Where the aura's breath is, from -1 to 1. Driven by time, not animated.
    var pulse: Double = 0
    /// The orb's lean toward the pointer, in bitmap pixels. Rounded to whole pixels when drawn.
    var lean: CGVector = .zero
    /// Points per bitmap pixel. 1.5 pt is 3 device pixels on a Retina display, so every square stays sharp.
    var pixel: CGFloat = 1.5

    @Environment(\.colorScheme) private var colorScheme

    nonisolated var animatableData: AnimatablePair<AnimatablePair<CGFloat, CGFloat>, AnimatablePair<CGFloat, AnimatablePair<CGFloat, CGFloat>>> {
        get { AnimatablePair(AnimatablePair(direction.dx, direction.dy), AnimatablePair(glow, AnimatablePair(lean.dx, lean.dy))) }
        set {
            direction = CGVector(dx: newValue.first.first, dy: newValue.first.second)
            glow = newValue.second.first
            lean = CGVector(dx: newValue.second.second.first, dy: newValue.second.second.second)
        }
    }

    /// Bitmap size in pixels: the orb plus room for the widest aura.
    nonisolated static let grid = 172

    fileprivate enum Look {
        static let radius: Double = 58
        static let cap: Double = 0.05          // where the dark cap gives way to light, in radii along the light
        static let soft: Double = 0.62         // how gradual that change is
        static let restHalo: Double = 6        // aura falloff in pixels, at rest
        static let nearHalo: Double = 9        // ... with the pointer close
        static let nearBoost: Double = 0.25    // aura brightening with the pointer close
        static let pulseHalo: Double = 1       // the breath's change in aura reach, in pixels
        static let pulseGain: Double = 0.1     // ... and in aura brightness
        /// Aura bands by distance from the edge, in pixels: hot, warm, red, deep red.
        static let bands: [Double] = [2, 4.5, 8]
    }

    /// Aura colours from the edge outward, as sRGB bytes. Light mode uses deeper tones: the palest
    /// band disappears on a white page.
    nonisolated static let darkAura: [(UInt8, UInt8, UInt8)] = [(255, 226, 176), (255, 150, 70), (240, 88, 46), (184, 58, 46)]
    nonisolated static let lightAura: [(UInt8, UInt8, UInt8)] = [(247, 166, 84), (240, 112, 52), (220, 70, 44), (170, 50, 42)]

    var body: some View {
        // One small bitmap, scaled up without smoothing, and cached: while the pointer rests, the
        // breath cycles through a handful of ready frames instead of shading 30,000 pixels each time.
        Image(decorative: frame, scale: 1)
            .resizable()
            .interpolation(.none)
            .frame(width: CGFloat(Self.grid) * pixel, height: CGFloat(Self.grid) * pixel)
            // Decoration: VoiceOver skips it rather than announcing an image with nothing to act on.
            .accessibilityHidden(true)
    }

    /// The breath in this many steps from inhale to exhale: a one-pixel swell needs no more.
    private static let breathSteps = 16
    private static let cacheLimit = 96

    private struct FrameKey: Hashable {
        let direction: SIMD2<Int>, glow: Int, lean: SIMD2<Int>, breath: Int, dark: Bool
    }

    @MainActor private static var frames: [FrameKey: CGImage] = [:]

    private var frame: CGImage {
        let dark = colorScheme == .dark
        let step = Int(((pulse + 1) / 2 * Double(Self.breathSteps - 1)).rounded())
        let breath = Double(step) / Double(Self.breathSteps - 1) * 2 - 1
        let key = FrameKey(direction: SIMD2(Int((direction.dx * 512).rounded()), Int((direction.dy * 512).rounded())),
                           glow: Int((glow * 256).rounded()),
                           lean: SIMD2(Int(lean.dx.rounded()), Int(lean.dy.rounded())),
                           breath: step, dark: dark)
        if let cached = Self.frames[key] { return cached }
        let image = Self.image(Self.render(direction: direction, glow: Double(glow), pulse: breath, lean: lean),
                               ink: inkColour, dark: dark)
        // While the light turns, every frame is new; drop the lot rather than grow without bound.
        if Self.frames.count >= Self.cacheLimit { Self.frames.removeAll(keepingCapacity: true) }
        Self.frames[key] = image
        return image
    }

    /// The orb's own colour: the app's ink, slightly softened, resolved for this appearance.
    private var inkColour: (UInt8, UInt8, UInt8, UInt8) { Self.ink(dark: colorScheme == .dark) }

    nonisolated static func ink(dark: Bool) -> (UInt8, UInt8, UInt8, UInt8) {
        let value: UInt8 = dark ? 237 : 23
        return (value, value, value, 217)  // 85% opacity
    }

    /// One finished frame, for callers outside SwiftUI.
    nonisolated static func frame(direction: CGVector, glow: Double, pulse: Double, lean: CGVector, dark: Bool) -> CGImage {
        image(render(direction: direction, glow: glow, pulse: pulse, lean: lean), ink: ink(dark: dark), dark: dark)
    }

    nonisolated static func image(_ cells: [UInt8], width: Int = grid, height: Int = grid,
                                  ink: (UInt8, UInt8, UInt8, UInt8), dark: Bool) -> CGImage {
        let aura = dark ? darkAura : lightAura
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        for index in cells.indices where cells[index] != 0 {
            let offset = index * 4
            if cells[index] == 1 {
                // Premultiplied alpha.
                let alpha = UInt16(ink.3)
                bytes[offset] = UInt8(UInt16(ink.0) * alpha / 255)
                bytes[offset + 1] = UInt8(UInt16(ink.1) * alpha / 255)
                bytes[offset + 2] = UInt8(UInt16(ink.2) * alpha / 255)
                bytes[offset + 3] = ink.3
            } else {
                let colour = aura[Int(cells[index]) - 2]
                bytes[offset] = colour.0
                bytes[offset + 1] = colour.1
                bytes[offset + 2] = colour.2
                bytes[offset + 3] = 255
            }
        }
        let provider = CGDataProvider(data: Data(bytes) as CFData)!
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                       space: CGColorSpace(name: CGColorSpace.sRGB)!,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
    }

    // MARK: Shading

    /// 8 × 8 Bayer thresholds, 0...1.
    nonisolated private static let bayer: [Double] = {
        func matrix(_ n: Int) -> [[Int]] {
            if n == 1 { return [[0]] }
            let half = matrix(n / 2)
            var out = Array(repeating: Array(repeating: 0, count: n), count: n)
            for y in 0..<n / 2 {
                for x in 0..<n / 2 {
                    let v = 4 * half[y][x]
                    out[y][x] = v
                    out[y][x + n / 2] = v + 2
                    out[y + n / 2][x] = v + 3
                    out[y + n / 2][x + n / 2] = v + 1
                }
            }
            return out
        }
        return matrix(8).flatMap { $0 }.map { (Double($0) + 0.5) / 64 }
    }()

    nonisolated private static func smooth(_ edge0: Double, _ edge1: Double, _ x: Double) -> Double {
        let t = min(1, max(0, (x - edge0) / (edge1 - edge0)))
        return t * t * (3 - 2 * t)
    }

    /// One cell per pixel, row by row: 0 empty, 1 the orb, 2 and up the aura bands from hot to cool.
    nonisolated static func render(direction: CGVector, glow: Double, pulse: Double, lean: CGVector) -> [UInt8] {
        let length = max(0.0001, hypot(direction.dx, direction.dy))
        let lx = Double(direction.dx / length), ly = Double(direction.dy / length)
        let r0 = Look.radius
        // Whole-pixel lean, so the orb moves in steps of the dither grid instead of blurring.
        let cx = Double(grid) / 2 + Double(lean.dx).rounded()
        let cy = Double(grid) / 2 + Double(lean.dy).rounded()
        let halo = Look.restHalo + (Look.nearHalo - Look.restHalo) * glow + Look.pulseHalo * pulse
        let haloGain = 0.75 * (1 + Look.nearBoost * glow) * (1 + Look.pulseGain * pulse)

        var cells = [UInt8](repeating: 0, count: grid * grid)
        for row in 0..<grid {
            for column in 0..<grid {
                let dx = (Double(column) + 0.5 - cx) / r0
                let dy = (Double(row) + 0.5 - cy) / r0
                let r = (dx * dx + dy * dy).squareRoot()
                let t = dx * lx + dy * ly                       // position along the light
                var light: Double
                if r <= 1 {
                    let body = smooth(Look.cap - Look.soft / 2, Look.cap + Look.soft / 2, t)
                        * (0.5 + 0.3 * smooth(0, 0.9, t))
                    let side = 0.45 + 0.55 * smooth(-0.9, 0.6, t)
                    light = min(1, body + exp(-(1 - r) * r0 / 3.2) * side)
                } else {
                    light = exp(-(r - 1) * r0 / halo) * (0.3 + 0.7 * smooth(-1, 0.7, t)) * haloGain
                }
                // A thin crescent wrapping over the far side, just outside the edge.
                let ax = dx + 0.07 * lx, ay = dy + 0.07 * ly
                let crescent = exp(-abs((ax * ax + ay * ay).squareRoot() - 1) * r0 / 2.2) * smooth(0.25, -0.8, t)
                light = min(1, max(light, crescent))
                // The floor trims stray pixels far out in the aura; inside, the gradient runs all the way.
                if r <= 1 || light >= 0.05, light > bayer[(row % 8) * 8 + column % 8] {
                    if r <= 1 {
                        cells[row * grid + column] = 1
                    } else {
                        let distance = (r - 1) * r0
                        cells[row * grid + column] = UInt8(2 + (Look.bands.firstIndex { distance < $0 } ?? Look.bands.count))
                    }
                }
            }
        }
        return cells
    }
}

// MARK: - Horizon

extension AtlasOrb {
    /// The landing page's footer horizon: the orb drawn large, only the top of it rising over the
    /// bottom edge in the middle, lit from above. `columns` × `rows` cells, one cell per bitmap pixel.
    /// Same proportions as the website's (radius 300 and centre 230 below the edge, in a band 120
    /// tall), scaled to `rows`.
    nonisolated static func horizonCells(columns: Int, rows: Int) -> [UInt8] {
        let scale = Double(rows) / Horizon.siteHeight
        let r0 = Horizon.siteRadius * scale
        let cx = Double(columns) / 2
        let cy = Double(rows) + Horizon.siteSink * scale
        let lx = 0.0, ly = -1.0                                 // lit from straight above
        let glow = Horizon.glow
        let halo = Look.restHalo + (Look.nearHalo - Look.restHalo) * glow
        let haloGain = 0.75 * (1 + Look.nearBoost * glow)

        var cells = [UInt8](repeating: 0, count: columns * rows)
        for row in 0..<rows {
            for column in 0..<columns {
                // Distances in cells, not radii: the rim and aura keep the small orb's proportions.
                let px = Double(column) + 0.5 - cx, py = Double(row) + 0.5 - cy
                let distance = (px * px + py * py).squareRoot()
                let r = distance / r0
                let t = (px * lx + py * ly) / r0
                var light: Double
                if r <= 1 {
                    let edge = r0 - distance                    // cells inside the rim
                    let body = smooth(Look.cap - Look.soft / 2, Look.cap + Look.soft / 2, t) * (0.5 + 0.3 * smooth(0, 0.9, t))
                    let side = 0.45 + 0.55 * smooth(-0.9, 0.6, t)
                    light = min(1, body + exp(-edge / 3.2) * side)
                } else {
                    light = exp(-(distance - r0) / halo) * (0.3 + 0.7 * smooth(-1, 0.7, t)) * haloGain
                }
                if r <= 1 || light >= 0.05, light > bayer[(row % 8) * 8 + column % 8] {
                    if r <= 1 {
                        cells[row * columns + column] = 1
                    } else {
                        let outside = distance - r0
                        cells[row * columns + column] = UInt8(2 + (Look.bands.firstIndex { outside < $0 } ?? Look.bands.count))
                    }
                }
            }
        }
        return cells
    }

    /// The website's horizon, in its cells: `H = { radius: 300, h: 120, sink: 230 }`, glow 0.6.
    fileprivate enum Horizon {
        static let siteRadius = 300.0
        static let siteHeight = 120.0
        static let siteSink = 230.0
        static let glow = 0.6
    }
}

/// The horizon that ends every full-width page: the same orb as on Home and the website, rising over
/// the bottom edge. Drawn once per width and appearance, and held still.
struct AtlasHorizon: View {
    /// 100 cells: the website's 120-cell band, in proportion, at 2 pt a cell.
    static let height: CGFloat = 200
    /// Points per cell: 2 pt is 4 Retina pixels, so the dither stays crisp.
    static let cell: CGFloat = 2
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        GeometryReader { proxy in
            let columns = max(8, Int(proxy.size.width / Self.cell))
            Image(decorative: Self.image(columns: columns, dark: colorScheme == .dark), scale: 1)
                .resizable()
                .interpolation(.none)
                .frame(width: CGFloat(columns) * Self.cell, height: Self.height)
                .frame(maxWidth: .infinity)
        }
        .frame(height: Self.height)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private struct Key: Hashable { let columns: Int, dark: Bool }
    @MainActor private static var cache: [Key: CGImage] = [:]

    @MainActor private static func image(columns: Int, dark: Bool) -> CGImage {
        let key = Key(columns: columns, dark: dark)
        if let cached = cache[key] { return cached }
        let rows = Int(height / cell)
        let image = AtlasOrb.image(AtlasOrb.horizonCells(columns: columns, rows: rows), width: columns, height: rows,
                                   ink: AtlasOrb.ink(dark: dark), dark: dark)
        // A live resize makes a new width every frame; keep the cache small.
        if cache.count >= 24 { cache.removeAll(keepingCapacity: true) }
        cache[key] = image
        return image
    }
}

extension View {
    /// Ends a full-width page with the horizon, the way the website's footer does: it scrolls with
    /// the page and appears at the bottom. On a page shorter than the window it sits on the window's
    /// bottom edge rather than halfway up.
    func atlasPageEnd() -> some View { modifier(PageEnd()) }
}

private struct PageEnd: ViewModifier {
    /// The scroll view's visible height, so a short page can still reach the bottom edge.
    @State private var viewport: CGFloat = 0

    func body(content: Content) -> some View {
        VStack(spacing: 0) {
            content
            Spacer(minLength: 0)
            AtlasHorizon()
        }
        .frame(minHeight: viewport, alignment: .top)
        .background {
            Color.clear
                .containerRelativeFrame(.vertical)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { viewport = $0 }
        }
    }
}

// MARK: - Home's live orb

/// Home's orb as a Core Animation layer. The pointer-follow is a SwiftUI spring (brief), but the
/// breath is a looping keyframe animation of the layer's contents, run by the render server:
/// redrawing through SwiftUI made AppKit lay out the whole window on every frame, at a fifth of a CPU.
struct AtlasOrbLayer: NSViewRepresentable, Animatable {
    var direction: CGVector = OrbMotion.restDirection
    var glow: CGFloat = 0
    var lean: CGVector = .zero

    nonisolated var animatableData: AnimatablePair<AnimatablePair<CGFloat, CGFloat>, AnimatablePair<CGFloat, AnimatablePair<CGFloat, CGFloat>>> {
        get { AnimatablePair(AnimatablePair(direction.dx, direction.dy), AnimatablePair(glow, AnimatablePair(lean.dx, lean.dy))) }
        set {
            direction = CGVector(dx: newValue.first.first, dy: newValue.first.second)
            glow = newValue.second.first
            lean = CGVector(dx: newValue.second.second.first, dy: newValue.second.second.second)
        }
    }

    func makeNSView(context: Context) -> OrbLayerView { OrbLayerView() }

    /// Takes the size it's offered, so a frame can draw the orb smaller than its natural 1.5× size.
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: OrbLayerView, context: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions(by: nsView.intrinsicContentSize)
    }

    func updateNSView(_ view: OrbLayerView, context: Context) {
        view.show(OrbLayerView.State(direction: direction, glow: glow, lean: CGVector(dx: lean.dx.rounded(), dy: lean.dy.rounded()),
                                     dark: context.environment.colorScheme == .dark),
                  breathing: !context.environment.atlasReduceMotion)
    }
}

final class OrbLayerView: NSView {
    struct State: Equatable, Sendable {
        var direction: CGVector
        var glow: CGFloat
        var lean: CGVector
        var dark: Bool
    }

    /// Discrete steps per breath; frames change about 13 times a second, enough for a slow swell.
    private static let keyframes = 48
    /// Wait this long after the light stops moving before building the breath.
    private static let settle: Duration = .milliseconds(250)

    private var state: State?
    private var breathing = false
    private var build: Task<Void, Never>?
    /// Whether any of the orb can be seen. The breath only plays while it can.
    private var onScreen = false
    private var observers: [any NSObjectProtocol] = []

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.magnificationFilter = .nearest  // pixel art: no smoothing when scaled up
        layer?.contentsGravity = .resize
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override var intrinsicContentSize: NSSize {
        NSSize(width: CGFloat(AtlasOrb.grid) * 1.5, height: CGFloat(AtlasOrb.grid) * 1.5)
    }

    // MARK: Visibility

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        if let window {
            // Occlusion covers hidden and minimised windows, other Spaces and windows covered by others.
            observe(NSWindow.didChangeOcclusionStateNotification, from: window)
            if let clip = enclosingScrollView?.contentView {
                clip.postsBoundsChangedNotifications = true
                observe(NSView.boundsDidChangeNotification, from: clip)
            }
        }
        updateVisibility()
    }

    override func viewDidHide() {
        super.viewDidHide()
        updateVisibility()
    }

    override func viewDidUnhide() {
        super.viewDidUnhide()
        updateVisibility()
    }

    private func observe(_ name: Notification.Name, from object: AnyObject) {
        observers.append(NotificationCenter.default.addObserver(forName: name, object: object, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.updateVisibility() }
        })
    }

    private func updateVisibility() {
        let visible = window?.occlusionState.contains(.visible) == true && !isHiddenOrHasHiddenAncestor && isScrolledIntoView
        guard visible != onScreen else { return }
        onScreen = visible
        visible ? resumeBreath() : pauseBreath()
    }

    /// Whether any of the orb is inside its scroll view's visible area. `visibleRect` can't say:
    /// SwiftUI's hosting views don't clip, so it reaches past what the scroll view shows.
    private var isScrolledIntoView: Bool {
        guard let clip = enclosingScrollView?.contentView else { return true }
        return clip.bounds.intersects(convert(bounds, to: clip))
    }

    /// Freezes the layer's clock, so the render server stops drawing new frames until it resumes.
    private func pauseBreath() {
        guard let layer, layer.speed != 0 else { return }
        let now = layer.convertTime(CACurrentMediaTime(), from: nil)
        layer.speed = 0
        layer.timeOffset = now
    }

    /// Restarts the clock where it stopped, so the breath picks up mid-swell instead of jumping.
    private func resumeBreath() {
        guard let layer, layer.speed == 0 else { return }
        let paused = layer.timeOffset
        layer.speed = 1
        layer.timeOffset = 0
        layer.beginTime = 0
        layer.beginTime = layer.convertTime(CACurrentMediaTime(), from: nil) - paused
    }

    // MARK: State

    func show(_ next: State, breathing breathe: Bool) {
        guard next != state || breathe != breathing else { return }
        let moved = next != state
        state = next
        breathing = breathe
        if moved {
            // The light moved: show this frame now, and breathe again once it settles.
            layer?.removeAnimation(forKey: "breath")
            layer?.contents = AtlasOrb.frame(direction: next.direction, glow: next.glow, pulse: 0, lean: next.lean, dark: next.dark)
        }
        build?.cancel()
        guard breathe else {
            layer?.removeAnimation(forKey: "breath")
            return
        }
        build = Task { [weak self] in
            try? await Task.sleep(for: Self.settle)
            guard !Task.isCancelled else { return }
            let steps = 16
            let frames = await Task.detached(priority: .utility) {
                (0..<steps).map { step in
                    AtlasOrb.frame(direction: next.direction, glow: next.glow, pulse: Double(step) / Double(steps - 1) * 2 - 1,
                                   lean: next.lean, dark: next.dark)
                }
            }.value
            guard !Task.isCancelled, let self, self.state == next, self.breathing else { return }
            self.startBreath(frames)
        }
    }

    private func startBreath(_ frames: [CGImage]) {
        // Keyframes evenly spaced in time, each showing the step nearest a sine wave, so the swell
        // eases in and out like a breath.
        let values = (0..<Self.keyframes).map { index -> CGImage in
            let wave = sin(Double(index) / Double(Self.keyframes) * 2 * .pi)
            return frames[Int(((wave + 1) / 2 * Double(frames.count - 1)).rounded())]
        }
        let animation = CAKeyframeAnimation(keyPath: "contents")
        animation.values = values
        animation.calculationMode = .discrete
        animation.duration = OrbMotion.pulsePeriod
        animation.repeatCount = .infinity
        animation.isRemovedOnCompletion = false
        layer?.add(animation, forKey: "breath")
    }
}
