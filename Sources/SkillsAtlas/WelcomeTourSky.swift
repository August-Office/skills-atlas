import AtlasCore
import SwiftUI

/// Where everything in the tour goes, for one window size. The orb, the sky and the illustrations all
/// read their positions from here, so what moves between steps lands where the next step draws it.
@MainActor
struct WelcomeLayout {
    let size: CGSize

    /// Room for the step dots above and the Continue button below.
    private static let topBar: CGFloat = 76
    private static let bottomBar: CGFloat = 104
    /// The orb's visible radius and the bitmap's side, in bitmap pixels.
    private static let orbRadius: CGFloat = 58
    private static let orbGrid = CGFloat(AtlasOrb.grid)

    /// Where a step's content goes.
    var area: CGRect {
        CGRect(x: 0, y: Self.topBar, width: size.width, height: max(0, size.height - Self.topBar - Self.bottomBar))
    }

    var continueCentre: CGPoint { CGPoint(x: size.width / 2, y: size.height - 60) }

    // MARK: Text beside a stage

    static let copyWidth: CGFloat = 296
    private var content: CGRect {
        let width = min(size.width - AtlasSpace.page * 2 - AtlasSpace.l, 1080)
        return CGRect(x: (size.width - width) / 2, y: area.minY, width: width, height: area.height)
    }
    var copy: CGRect { CGRect(x: content.minX, y: area.minY, width: Self.copyWidth, height: area.height) }
    var stage: CGRect {
        let gap: CGFloat = content.width > 1000 ? 64 : 32
        let minX = copy.maxX + gap
        return CGRect(x: minX, y: area.minY, width: content.maxX - minX, height: area.height)
    }

    /// Room for a larger orb and taller rows beside the text.
    private var isRoomy: Bool { size.height >= 680 && stage.width >= 680 }
    private var stageScale: CGFloat { isRoomy ? 1.5 : 1 }
    /// The orb's visible radius on the stage.
    private var stageRadius: CGFloat { Self.orbRadius * stageScale }

    // MARK: Welcome

    /// Whole half-points per bitmap pixel, so the dither stays crisp at every size.
    private var heroScale: CGFloat { size.height < 680 ? 1.5 : size.height < 920 ? 2 : 2.5 }
    private var heroRadius: CGFloat { Self.orbRadius * heroScale }
    static let welcomeCopyHeight: CGFloat = 148
    private static let heroGap: CGFloat = 40

    private var heroCentre: CGPoint {
        let block = heroRadius * 2 + Self.heroGap + Self.welcomeCopyHeight
        return CGPoint(x: size.width / 2, y: (area.midY - block / 2 + heroRadius).rounded())
    }
    var welcomeCopyCentre: CGPoint {
        CGPoint(x: size.width / 2, y: heroCentre.y + heroRadius + Self.heroGap + Self.welcomeCopyHeight / 2)
    }

    // MARK: Sources

    static let tokenSide: CGFloat = 34
    /// The label outside a token on the ring.
    static let labelSize = CGSize(width: 112, height: 34)
    private static let labelGap: CGFloat = 8

    var ring: (centre: CGPoint, radius: CGFloat) {
        let room = Self.tokenSide / 2 + Self.labelGap
        let radius = min(stage.height / 2 - room - Self.labelSize.height, stage.width / 2 - room - Self.labelSize.width, 220)
        return (CGPoint(x: stage.midX, y: stage.midY), max(96, radius))
    }

    struct Arc {
        let middle: CGFloat
        let span: CGFloat
    }

    /// Each source's share of the ring. The square root keeps one large source from squeezing the
    /// rest, and the floor keeps neighbouring labels apart.
    func arcs(_ sources: [WelcomeLibrary.Source]) -> [Arc] {
        guard !sources.isEmpty else { return [] }
        let floor: CGFloat = 0.72
        let weights = sources.map { CGFloat($0.count + 1).squareRoot() }
        let total = weights.reduce(0, +)
        let spare = max(0, 2 * .pi - floor * CGFloat(sources.count))
        let spans = weights.map { floor + spare * $0 / total }
        // The first, largest source faces up and to the left of the text; the rest follow clockwise.
        var start: CGFloat = (sources.count > 2 ? -.pi / 5 : 0) - spans[0] / 2
        return spans.map { span in
            defer { start += span }
            return Arc(middle: start + span / 2, span: span)
        }
    }

    func onRing(_ angle: CGFloat, radius: CGFloat? = nil) -> CGPoint {
        let ring = self.ring
        let radius = radius ?? ring.radius
        return CGPoint(x: ring.centre.x + cos(angle) * radius, y: ring.centre.y + sin(angle) * radius)
    }

    /// A label's centre: outside its token, pushed off by its own size in the direction it faces.
    func labelCentre(_ angle: CGFloat, height: CGFloat) -> CGPoint {
        let edge = onRing(angle, radius: ring.radius + Self.tokenSide / 2 + Self.labelGap)
        // Fully to the side, above or below well before the angle is, so a corner never meets the token.
        let across = max(-1, min(1, cos(angle) / 0.6)), down = max(-1, min(1, sin(angle) / 0.9))
        return CGPoint(x: edge.x + across * Self.labelSize.width / 2, y: edge.y + down * height / 2)
    }

    // MARK: Agents

    var rowHeight: CGFloat { isRoomy ? 52 : 44 }
    static let rowSpacing: CGFloat = 4
    var sampleWidth: CGFloat { min(220, stage.width * 0.34) }
    static let agentWidth: CGFloat = 164
    var hub: CGPoint {
        let gap = stage.width - sampleWidth - Self.agentWidth
        return CGPoint(x: (stage.minX + sampleWidth + gap / 2).rounded(), y: stage.midY.rounded())
    }

    /// The middle of one row in a column of `count`, centred on the stage.
    func rowMiddle(_ index: Int, of count: Int) -> CGFloat {
        let step = rowHeight + Self.rowSpacing
        return hub.y + (CGFloat(index) - CGFloat(count - 1) / 2) * step
    }

    struct Link {
        let from: CGPoint
        let to: CGPoint

        /// Leaves and arrives level, like a wire between two columns.
        var path: Path {
            Path { path in
                path.move(to: from)
                let middle = (from.x + to.x) / 2
                path.addCurve(to: to, control1: CGPoint(x: middle, y: from.y), control2: CGPoint(x: middle, y: to.y))
            }
        }

        func point(_ t: CGFloat) -> CGPoint {
            let middle = (from.x + to.x) / 2
            let u = 1 - t
            let a = u * u * u, b = 3 * u * u * t, c = 3 * u * t * t, d = t * t * t
            return CGPoint(x: a * from.x + b * middle + c * middle + d * to.x,
                           y: a * from.y + b * from.y + c * to.y + d * to.y)
        }

        var length: CGFloat { hypot(to.x - from.x, to.y - from.y) }
    }

    /// Clear of the orb's aura.
    private var hubRadius: CGFloat { stageRadius + 20 }

    func sampleLink(_ index: Int, of count: Int) -> Link {
        Link(from: CGPoint(x: stage.minX + sampleWidth + AtlasSpace.s, y: rowMiddle(index, of: count)),
             to: CGPoint(x: hub.x - hubRadius, y: hub.y))
    }

    func agentLink(_ index: Int, of count: Int) -> Link {
        Link(from: CGPoint(x: hub.x + hubRadius, y: hub.y),
             to: CGPoint(x: stage.maxX - Self.agentWidth - AtlasSpace.s, y: rowMiddle(index, of: count)))
    }

    // MARK: Find

    static let cardHeight: CGFloat = 237
    /// Sky above the orb, where its rays go.
    private var raysRoom: CGFloat { isRoomy ? 84 : 60 }
    private var orbShowing: CGFloat { stageRadius + 20 }
    var card: CGRect {
        let width = min(440, stage.width - AtlasSpace.l)
        let block = Self.cardHeight + orbShowing + raysRoom
        return CGRect(x: (stage.midX - width / 2).rounded(),
                      y: (stage.midY - block / 2 + orbShowing + raysRoom).rounded(),
                      width: width, height: Self.cardHeight)
    }

    private func sun(_ risen: Bool) -> CGPoint {
        CGPoint(x: card.midX, y: card.minY - (risen ? orbShowing - stageRadius : -6))
    }

    // MARK: Ready

    static let readyHeight: CGFloat = 276
    static let readyWidth: CGFloat = 520
    /// How far the horizon's rim and aura stand above the window's bottom edge.
    private static let horizonRise: CGFloat = 136
    /// The horizon as drawn by AtlasHorizon: a circle of this radius, its centre this far below the edge.
    private static let horizonRadius: CGFloat = 500
    private static let horizonSink: CGFloat = 230 * AtlasHorizon.height / 120

    var ready: CGRect {
        let room = size.height - Self.topBar - Self.horizonRise
        return CGRect(x: (size.width - Self.readyWidth) / 2,
                      y: (Self.topBar + max(0, room - Self.readyHeight) / 2).rounded(),
                      width: Self.readyWidth, height: Self.readyHeight)
    }

    // MARK: The orb

    struct Orb {
        var centre: CGPoint
        var side: CGFloat
        var direction = CGVector(dx: 0, dy: 1)
        var glow: CGFloat = 0
        var opacity: Double = 1
    }

    func orb(_ step: WelcomeTour.Step, found: Bool) -> Orb {
        switch step {
        case .welcome:
            Orb(centre: heroCentre, side: Self.orbGrid * heroScale)
        case .sources:
            // The light goes round from below, to the side, to the top as the tour goes on.
            Orb(centre: ring.centre, side: Self.orbGrid * stageScale, direction: CGVector(dx: 0.8, dy: 0.6))
        case .agents:
            // The light faces where the skill goes.
            Orb(centre: hub, side: Self.orbGrid * stageScale, direction: CGVector(dx: 1, dy: 0))
        case .find:
            // Behind the search card, like a sun about to come up. The shortcut raises it.
            Orb(centre: sun(found), side: Self.orbGrid * stageScale, direction: CGVector(dx: 0, dy: -1), glow: found ? 1 : 0)
        case .ready:
            // Grown until its rim is exactly the horizon's, which takes over as it fades.
            Orb(centre: CGPoint(x: size.width / 2, y: size.height + Self.horizonSink),
                side: Self.orbGrid * Self.horizonRadius / Self.orbRadius,
                direction: CGVector(dx: 0, dy: -1), glow: 0.6, opacity: 0)
        }
    }

    // MARK: The sky

    /// What the stars depend on besides the window's size.
    struct SkyState: Hashable {
        var step: WelcomeTour.Step
        /// The chosen sample's index.
        var sample = 0
        var found = false
        /// False while the scan runs: every star is still inside the orb.
        var arrived = true
    }

    struct Star {
        var point: CGPoint
        var opacity: Double
    }

    /// One star per skill, in `library.stars` order.
    func sky(_ state: SkyState, _ library: WelcomeLibrary, flagged: Set<String>) -> [Star] {
        let hidden = Star(point: orb(state.step, found: state.found).centre, opacity: 0)
        let count = library.stars.count
        guard state.arrived, count > 0 else { return Array(repeating: hidden, count: count) }
        switch state.step {
        case .welcome:
            let words = CGRect(x: size.width / 2 - 270, y: welcomeCopyCentre.y - Self.welcomeCopyHeight / 2 - 12,
                               width: 540, height: size.height)
            return scattered(count, hidden: hidden, round: heroCentre, inner: heroRadius + 40,
                             outer: max(size.height * 0.62, size.width * 0.34), stretch: 1.5) {
                !words.contains($0) && $0.y > Self.topBar && $0.y < size.height - 24
            }
        case .sources:
            return onArcs(library, hidden: hidden)
        case .agents:
            return alongLinks(state, library, hidden: hidden)
        case .find:
            let sun = sun(state.found)
            let card = card.insetBy(dx: -12, dy: -8)
            guard state.found else {
                return scattered(count, hidden: hidden, round: sun, inner: stageRadius + 26, outer: stage.width * 0.42, stretch: 1.25) {
                    $0.y < card.minY && $0.y > stage.minY - 8 && $0.x > stage.minX && $0.x < stage.maxX
                }
            }
            return rays(count, hidden: hidden, from: sun)
        case .ready:
            let words = ready.insetBy(dx: -28, dy: -14)
            let horizon = CGPoint(x: size.width / 2, y: size.height + Self.horizonSink)
            // Flagged skills first, so every one of them finds a place.
            let order = library.stars.indices.sorted { a, b in
                let (x, y) = (flagged.contains(library.stars[a].skillID), flagged.contains(library.stars[b].skillID))
                return x == y ? a < b : x
            }
            var stars = Array(repeating: hidden, count: count)
            var candidate = 0
            for index in order {
                while candidate < count * 6 {
                    let point = CGPoint(x: 20 + Self.random(candidate, 1) * (size.width - 40),
                                        y: Self.topBar + Self.random(candidate, 2) * (size.height - Self.topBar - 20))
                    candidate += 1
                    guard !words.contains(point),
                          hypot(point.x - horizon.x, point.y - horizon.y) > Self.horizonRadius + 36 else { continue }
                    stars[index] = Star(point: point, opacity: 0.35 + 0.55 * Self.random(candidate, 3))
                    break
                }
            }
            return stars
        }
    }

    /// Spread evenly round a point by the golden angle, denser towards it, wherever `allowed` lets them.
    private func scattered(_ count: Int, hidden: Star, round centre: CGPoint, inner: CGFloat, outer: CGFloat, stretch: CGFloat,
                           allowed: (CGPoint) -> Bool) -> [Star] {
        var stars: [Star] = []
        // Some candidates fall on the text, so the spiral is a little longer than the sky.
        let spread = CGFloat(count) * 1.7
        var candidate = 0
        while stars.count < count, candidate < count * 8 + 40 {
            let t = (CGFloat(candidate) + 0.5) / spread
            let angle = CGFloat(candidate) * 2.399963
            let distance = inner + (outer - inner) * pow(t, 0.72) * (0.94 + 0.12 * Self.random(candidate, 4))
            candidate += 1
            let point = CGPoint(x: centre.x + cos(angle) * distance * (1 + (stretch - 1) * min(1, t)), y: centre.y + sin(angle) * distance)
            guard allowed(point), point.x > 20, point.x < size.width - 20 else { continue }
            stars.append(Star(point: point, opacity: max(0.3, 0.95 - 0.6 * Double(min(1, t)))))
        }
        return stars + Array(repeating: hidden, count: count - stars.count)
    }

    /// Each source's skills in rows either side of its token, filling inwards.
    private func onArcs(_ library: WelcomeLibrary, hidden: Star) -> [Star] {
        let arcs = arcs(library.sources)
        let radius = ring.radius
        let spacing = library.starSide + 4
        let clear = (Self.tokenSide / 2 + 10) / radius
        var seen = Array(repeating: 0, count: arcs.count)
        return library.stars.map { star in
            guard arcs.indices.contains(star.source) else { return hidden }
            let arc = arcs[star.source]
            let index = seen[star.source]
            seen[star.source] += 1
            let perRow = max(1, Int((arc.span / 2 - clear - 0.05) * radius / spacing))
            let place = index / 2
            let row = place / perRow
            guard row < 4 else { return hidden }
            let offset = clear + (CGFloat(place % perRow) + 0.5) * spacing / radius
            let angle = arc.middle + (index.isMultiple(of: 2) ? offset : -offset)
            return Star(point: onRing(angle, radius: radius - spacing * (CGFloat(row) + 1.5)), opacity: 1)
        }
    }

    /// Shared out along the lit links by length, so the trail is even from the row to the last agent.
    private func alongLinks(_ state: SkyState, _ library: WelcomeLibrary, hidden: Star) -> [Star] {
        guard library.samples.indices.contains(state.sample) else { return Array(repeating: hidden, count: library.stars.count) }
        let links = links(state.sample, library)
        let total = links.reduce(0) { $0 + $1.length }
        let room = max(1, Int(total / (library.starSide + 4)))
        let count = min(library.stars.count, room)
        var ends: [CGFloat] = []
        for link in links { ends.append((ends.last ?? 0) + link.length) }
        return (0..<library.stars.count).map { index -> Star in
            guard index < count else { return hidden }
            let distance = (CGFloat(index) + 0.5) / CGFloat(count) * total
            let which = ends.firstIndex { distance <= $0 } ?? links.count - 1
            let link = links[which]
            return Star(point: link.point((distance - (ends[which] - link.length)) / max(1, link.length)), opacity: 1)
        }
    }

    /// The links a chosen sample lights: from its row to the orb, then to each shown agent that reads it.
    func links(_ sample: Int, _ library: WelcomeLibrary) -> [Link] {
        guard library.samples.indices.contains(sample) else { return [] }
        let agents = library.shownAgents
        let readers = library.samples[sample].readers
        return [sampleLink(sample, of: library.samples.count)]
            + agents.indices.filter { readers.contains(agents[$0]) }.map { agentLink($0, of: library.agentRows) }
            + (library.hiddenReaders(of: sample).isEmpty ? [] : [agentLink(agents.count, of: library.agentRows)])
    }

    /// Up to thirteen rays over the top of the orb, filled outwards.
    private func rays(_ count: Int, hidden: Star, from sun: CGPoint) -> [Star] {
        let rays = min(13, max(1, count))
        let reach = sun.y - stage.minY + 10
        return (0..<count).map { index in
            let ray = index % rays
            let angle = -CGFloat.pi + (CGFloat(ray) + 0.5) / CGFloat(rays) * .pi
            let distance = stageRadius + 28 * stageScale + CGFloat(index / rays) * 8
            let point = CGPoint(x: sun.x + cos(angle) * distance, y: sun.y + sin(angle) * distance)
            guard distance < reach, point.y < card.minY - 8 else { return Star(point: point, opacity: 0) }
            return Star(point: point, opacity: Double(1 - 0.7 * (distance - stageRadius) / max(1, reach - stageRadius)))
        }
    }

    /// The same value in 0..<1 for the same star every time, so the sky never reshuffles.
    private static func random(_ index: Int, _ salt: Int) -> CGFloat {
        let value = sin(Double(index) * 12.9898 + Double(salt) * 78.233) * 43758.5453
        return CGFloat(value - value.rounded(.down))
    }
}

extension WelcomeLibrary {
    /// Points per star. Few skills make a sparse sky, so they're drawn larger.
    var starSide: CGFloat { stars.count <= 24 ? 5 : stars.count <= 320 ? 3 : 2 }

    static let agentLimit = 6
    /// The agents the tour has room for, the ones with skills first.
    var shownAgents: [Agent] {
        let ordered = agentsWithSkills + agents.filter { !agentsWithSkills.contains($0) }
        return Array(ordered.prefix(agents.count > Self.agentLimit ? Self.agentLimit - 1 : Self.agentLimit))
    }
    var hiddenAgentCount: Int { agents.count - shownAgents.count }
    /// Readers of a sample that share the last row.
    func hiddenReaders(of sample: Int) -> [Agent] {
        guard samples.indices.contains(sample) else { return [] }
        let shown = shownAgents
        return samples[sample].readers.filter { !shown.contains($0) }
    }
    /// Rows in the agents column, with one more for "+4 more".
    var agentRows: Int { shownAgents.count + (hiddenAgentCount > 0 ? 1 : 0) }
}

/// The library as a sky: one square pixel for each skill, like the orb's own. Positions are animated
/// values, so SwiftUI's springs carry every star from one step's shape to the next and pick up
/// mid-flight when the person goes back.
struct WelcomeSky: View {
    let stars: [WelcomeLayout.Star]
    let side: CGFloat
    /// Stars drawn in the warning colour, once `ember` says so.
    let flagged: [Bool]
    let ember: Bool

    var body: some View {
        StarField(values: stars.flatMap { [$0.point.x, $0.point.y, $0.opacity] } + [ember ? 1 : 0], side: side, flagged: flagged)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

private struct StarField: View, Animatable {
    /// x, y and opacity for each star, then how far the flagged ones have turned.
    var values: [Double]
    let side: CGFloat
    let flagged: [Bool]

    nonisolated var animatableData: StarValues {
        get { StarValues(values: values) }
        set { values = newValue.values }
    }

    nonisolated init(values: [Double], side: CGFloat, flagged: [Bool]) {
        self.values = values
        self.side = side
        self.flagged = flagged
    }

    var body: some View {
        let ember = values.last ?? 0
        Canvas { context, _ in
            for index in flagged.indices where index * 3 + 2 < values.count {
                let opacity = min(1, max(0, values[index * 3 + 2]))
                guard opacity > 0.01 else { continue }
                let marked = flagged[index] && ember > 0.01
                let side = marked ? side + 2 * ember : side
                // On the device's pixel grid, so a settled star is a sharp square.
                let rect = CGRect(x: (values[index * 3] * 2).rounded() / 2 - side / 2, y: (values[index * 3 + 1] * 2).rounded() / 2 - side / 2,
                                  width: side, height: side)
                if marked {
                    context.fill(Path(rect), with: .color(AtlasColor.warning.opacity(ember)))
                    if ember < 1 { context.fill(Path(rect), with: .color(AtlasColor.ink.opacity(opacity * (1 - ember)))) }
                } else {
                    context.fill(Path(rect), with: .color(AtlasColor.ink.opacity(opacity)))
                }
            }
        }
    }
}

/// A list of numbers SwiftUI can interpolate. Lists of different lengths add as if the shorter ended in zeros.
struct StarValues: VectorArithmetic {
    var values: [Double]

    static let zero = StarValues(values: [])

    static func + (lhs: Self, rhs: Self) -> Self { combine(lhs, rhs, +) }
    static func - (lhs: Self, rhs: Self) -> Self { combine(lhs, rhs, -) }

    private static func combine(_ lhs: Self, _ rhs: Self, _ operation: (Double, Double) -> Double) -> Self {
        let (a, b) = (lhs.values, rhs.values)
        return StarValues(values: (0..<max(a.count, b.count)).map {
            operation($0 < a.count ? a[$0] : 0, $0 < b.count ? b[$0] : 0)
        })
    }

    mutating func scale(by rhs: Double) {
        for index in values.indices { values[index] *= rhs }
    }

    var magnitudeSquared: Double { values.reduce(0) { $0 + $1 * $1 } }
}
