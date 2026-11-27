import AppKit
import AtlasCore
import CoreText
import SwiftUI

/// Resources outside an app bundle, for `swift run` and tests. Release builds read only from
/// `Bundle.main`, so SwiftPM's `Bundle.module` accessor, which embeds the absolute build folder
/// path, isn't referenced and the path doesn't ship in the binary.
var devResources: Bundle {
    #if DEBUG
    Bundle.module
    #else
    Bundle.main
    #endif
}

/// The type scale: five sizes and three weights, and nothing in the app uses any other. Hierarchy
/// inside a size comes from weight and colour, not from another size a point or two apart.
enum AtlasFont {
    enum Size: CGFloat {
        /// Captions, metadata, badges, code paths and small symbols.
        case caption = 12
        /// Body text, labels, controls and section titles (in semibold).
        case body = 13
        /// Headings inside a page.
        case heading = 22
        /// Page titles.
        case title = 28
        /// Stat figures: the one number a tile is about.
        case figure = 40

        var textStyle: Font.TextStyle {
            switch self {
            case .caption: .caption
            case .body: .body
            case .heading: .title2
            case .title: .title
            case .figure: .largeTitle
            }
        }
    }

    enum Weight: String {
        case regular = "Regular"
        case medium = "Medium"
        case semibold = "SemiBold"

        var system: Font.Weight {
            switch self {
            case .regular: .regular
            case .medium: .medium
            case .semibold: .semibold
            }
        }
    }

    static let compactLabel = sans(.caption, weight: .medium)
    static let caption = sans(.caption)
    static let body = sans(.body)
    /// Was 14 pt; body now, so prose and controls share one size.
    static let detail = body
    static let label = sans(.body, weight: .medium)
    static let rowTitle = label
    static let section = sans(.body, weight: .semibold)
    static let heading = sans(.heading, weight: .semibold)
    static let title = sans(.title, weight: .semibold)
    static let stat = sans(.figure, weight: .semibold)
    /// Source, Markdown and diffs: the only places where a fixed-width face earns its keep.
    static let code = monoFace(.body)
    /// File paths, identifiers, hashes and `file:line` references.
    static let mono = monoFace(.caption)
    /// Counts, dates, sizes and badges: plain Geist reads faster than mono at this size.
    static let metadata = caption

    private static let registered: Void = {
        let folder = Bundle.main.url(forResource: "Fonts", withExtension: nil)
            ?? devResources.url(forResource: "Fonts", withExtension: nil)
        let files = ["Geist-Regular", "Geist-Medium", "Geist-SemiBold", "GeistMono-Regular"]
        for name in files {
            if let url = folder?.appending(path: "\(name).otf") {
                CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
            }
        }
    }()

    static func sans(_ size: Size, weight: Weight = .regular) -> Font {
        _ = registered
        return .custom("Geist-\(weight.rawValue)", size: size.rawValue, relativeTo: size.textStyle)
    }

    static func system(_ size: Size, weight: Weight = .regular) -> Font {
        .system(size: size.rawValue, weight: weight.system)
    }

    private static func monoFace(_ size: Size) -> Font {
        _ = registered
        return .custom("GeistMono-Regular", size: size.rawValue, relativeTo: size.textStyle)
    }
}

extension Text {
    /// Atlas's own messages mark names, keys and code with backticks, like `name` or `taste-skill`.
    /// Those parts draw in Geist Mono without the backticks. Deliberately not Markdown: the messages
    /// quote skill names, which are untrusted, and nothing in them should become a link.
    init(atlasMessage message: String, code: Font = AtlasFont.mono) {
        let parts = message.split(separator: "`", omittingEmptySubsequences: false)
        // An odd number of parts means the backticks pair up; otherwise show the text as written.
        guard parts.count >= 3, parts.count % 2 == 1 else {
            self.init(verbatim: message)
            return
        }
        var attributed = AttributedString()
        for (index, part) in parts.enumerated() {
            var run = AttributedString(String(part))
            if index % 2 == 1 { run.font = code }
            attributed += run
        }
        self.init(attributed)
    }
}

/// Display text needs tighter tracking than Geist's text-size default to read as one shape.
extension View {
    func atlasTitle() -> some View { font(AtlasFont.title).tracking(-0.5) }
    func atlasHeading() -> some View { font(AtlasFont.heading).tracking(-0.3) }
}

/// The 4 pt grid every padding and stack gap snaps to.
enum AtlasSpace {
    static let xs: CGFloat = 4
    static let s: CGFloat = 8
    static let m: CGFloat = 12
    static let l: CGFloat = 16
    static let xl: CGFloat = 24
    /// Outer gutter of full-width pages (Home, Activity, Health, Updates, Discover).
    static let page: CGFloat = 32
    /// The widest a full-width page's content runs before the rest becomes margin. Every page
    /// uses it, so content edges don't jump when switching pages in a wide window.
    static let pageWidth: CGFloat = 1040
    /// Outer gutter of sheets.
    static let sheet: CGFloat = 24
}

/// Corner radii, one scale for the whole app. Every shape uses continuous corners, which read
/// softer than circular arcs. A shape nested inside another takes the outer radius minus the
/// padding between them, so the two curves stay parallel.
enum AtlasRadius {
    /// The page panel the window's chrome frames, inset `panelInset` from the window edge.
    static let panel: CGFloat = 12
    static let card: CGFloat = 14
    /// Stat tiles and callout boxes: standalone surfaces smaller than a card.
    static let tile: CGFloat = 12
    /// Hover and selection highlights on rows: sidebar, skill list and row buttons. Code blocks.
    static let row: CGFloat = 8
    /// Small controls and fills: a segmented control's thumb, selected list cells, inline callouts.
    static let control: CGFloat = 6
    /// Badges, key caps and inline highlights on a single line of text.
    static let badge: CGFloat = 4
}

/// SF Symbols on the same scale as the surrounding interface.
enum AtlasIcon {
    /// Disclosure and section chevrons.
    static let disclosure = AtlasFont.system(.caption, weight: .semibold)
    /// Trailing "go to" chevrons on navigable rows.
    static let chevron = AtlasFont.system(.caption, weight: .semibold)
}

/// Hover fades in quickly and out slowly, like the system's own list highlight.
/// Color-only, so it stays on with Reduce Motion.
enum AtlasMotion {
    static func hover(_ hovered: Bool) -> Animation { .easeOut(duration: hovered ? 0.08 : 0.2) }
    /// cubic-bezier(0.23, 1, 0.32, 1): starts fast and settles, so feedback lands the moment you act.
    static func easeOut(_ duration: Double) -> Animation { .timingCurve(0.23, 1, 0.32, 1, duration: duration) }
    static let press = easeOut(0.16)
    /// Moving selection indicators: fast, no overshoot. Fires on every click, so it stays short.
    static let selection = Animation.spring(duration: 0.2, bounce: 0)
    static let reducedSelection = Animation.easeOut(duration: 0.12)
    /// Expanding and collapsing a section. No bounce: an overshoot on a height change reads as a wobble.
    static let disclosure = Animation.spring(duration: 0.2, bounce: 0)
}

enum AtlasColor {
    static let canvas = gray(light: 255, dark: 10)
    static let inset = gray(light: 250, dark: 17)
    /// The window frame: sidebar and toolbar share it, and pages sit on it as a panel.
    static let chrome = gray(light: 249, dark: 19)
    static let fill = gray(light: 245, dark: 27)
    static let selected = gray(light: 235, dark: 38)
    static let border = gray(light: 230, dark: 45)
    /// The edge of a raised surface (the page panel, Quick Find): a light ring in pure black or white
    /// that reads as depth rather than a drawn line.
    static let ring = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            ? NSColor(white: 1, alpha: 0.08) : NSColor(white: 0, alpha: 0.06)
    })
    /// Lines between rows: lighter than card edges, so lists read as one surface.
    static let hairline = gray(light: 238, dark: 34)
    static let focus = gray(light: 86, dark: 176)
    static let muted = gray(light: 102, dark: 161)
    static let ink = gray(light: 23, dark: 237)
    /// Warning and critical findings. Clears 4.5:1 on the chrome in both appearances, so a count
    /// in this colour stays readable at sidebar size.
    static let warning = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            ? NSColor(srgbRed: 1.0, green: 0.627, blue: 0.361, alpha: 1)
            : NSColor(srgbRed: 0.651, green: 0.314, blue: 0.0, alpha: 1)
    })

    private static func gray(light: UInt8, dark: UInt8) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let value = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
            let white = CGFloat(value) / 255
            return NSColor(srgbRed: white, green: white, blue: white, alpha: 1)
        })
    }
}

extension View {
    /// Adds Copy to a short label's context menu. Short labels use this instead of text selection:
    /// many small selectable labels next to plain text and links make the pointer switch between
    /// the arrow and the I-beam as it crosses them. Text selection stays on documents and diffs.
    func copyable(_ text: String) -> some View {
        contextMenu {
            Button("Copy") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(text, forType: .string)
            }
        }
    }
}

struct AtlasDivider: View {
    var body: some View {
        Rectangle().fill(AtlasColor.hairline).frame(height: 1)
            .accessibilityHidden(true)
    }
}

struct AtlasCard<Content: View>: View {
    var fill = AtlasColor.canvas
    @ViewBuilder let content: Content

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: AtlasRadius.card, style: .continuous)
        content
            .background(fill, in: shape)
            .clipShape(shape)
            .overlay(shape.strokeBorder(AtlasColor.border).allowsHitTesting(false))
    }
}

extension View {
    /// A callout box: the inset fill with a border, on the tile radius.
    func atlasCallout() -> some View {
        let shape = RoundedRectangle(cornerRadius: AtlasRadius.tile, style: .continuous)
        return background(AtlasColor.inset, in: shape).overlay(shape.strokeBorder(AtlasColor.border))
    }
}

/// One number in a row of totals: a soft tile with a caption over a large figure. Tiles sit apart
/// rather than inside one ruled box, so each number reads on its own.
struct AtlasStatTile<Title: View>: View {
    let value: Int
    /// Draws the figure in the muted colour, for a zero that shouldn't weigh as much as a real count.
    var quiet = false
    @ViewBuilder let title: Title

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            title
                .font(AtlasFont.caption)
                .foregroundStyle(AtlasColor.muted)
            Text(value, format: .number)
                .atlasStatFigure()
                .foregroundStyle(quiet ? AtlasColor.muted : AtlasColor.ink)
        }
        .atlasStatTileLayout()
        .background(AtlasColor.inset, in: RoundedRectangle(cornerRadius: AtlasRadius.tile, style: .continuous))
        .accessibilityElement(children: .combine)
    }
}

extension View {
    /// The large number on a stat tile.
    func atlasStatFigure() -> some View {
        font(AtlasFont.stat).tracking(-0.6).monospacedDigit().contentTransition(.numericText())
    }

    /// A stat tile's width and padding inside its soft fill.
    func atlasStatTileLayout() -> some View {
        frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, AtlasSpace.l)
            .padding(.vertical, AtlasSpace.l - 2)
    }
}

/// A suggestion with one action: a title, a line of detail and a button at the trailing edge.
struct AtlasActionRow: View {
    let title: String
    let detail: String
    let action: String
    var help = ""
    let perform: () -> Void

    var body: some View {
        HStack(alignment: .center, spacing: AtlasSpace.m) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(AtlasFont.label)
                Text(detail)
                    .font(AtlasFont.caption)
                    .foregroundStyle(AtlasColor.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: AtlasSpace.s)
            Button(action, action: perform)
                .buttonStyle(AtlasButtonStyle())
                .fixedSize()
                .help(help)
        }
        .accessibilityElement(children: .contain)
    }
}

/// The one loading indicator: a small spinner and a muted line that says what's happening.
/// Labels end in an ellipsis. Pages centre it; inline uses sit beside the control they belong to.
struct AtlasProgress: View {
    let label: String

    init(_ label: String) {
        self.label = label.hasSuffix("…") ? label : label + "…"
    }

    var body: some View {
        HStack(spacing: AtlasSpace.s) {
            ProgressView().controlSize(.small)
            Text(label)
                .font(AtlasFont.caption)
                .foregroundStyle(AtlasColor.muted)
                .lineLimit(1)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
    }
}

/// Every search, filter and address field in the app. Escape clears it.
struct AtlasSearchField: View {
    let prompt: String
    let accessibilityTitle: String
    @Binding var text: String
    var focus: FocusState<Bool>.Binding
    var icon = "magnifyingglass"

    var body: some View {
        let shape = Capsule()
        HStack(spacing: 8) {
            Image(systemName: icon)
                .foregroundStyle(AtlasColor.muted)
                .accessibilityHidden(true)
            TextField(prompt, text: $text)
                .textFieldStyle(.plain)
                .accessibilityLabel(accessibilityTitle)
                .focused(focus)
                .onExitCommand { if !text.isEmpty { text = "" } }
            if !text.isEmpty {
                Button {
                    text = ""
                    focus.wrappedValue = true
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(AtlasColor.muted)
                        .frame(width: 22, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear Search")
            }
        }
        .padding(.leading, 12)
        .padding(.trailing, 6)
        .frame(minHeight: 34)
        .background(AtlasColor.canvas, in: shape)
        .overlay(shape.strokeBorder(focus.wrappedValue ? AtlasColor.focus : AtlasColor.border).allowsHitTesting(false))
        .animation(AtlasMotion.press, value: focus.wrappedValue)
    }
}

extension View {
    /// The press every Atlas button shares: a slight shrink while held. Scoped to the scale, so the
    /// rest of the label doesn't animate with it. Off with Reduce Motion.
    func atlasPressScale(_ pressed: Bool, to scale: CGFloat) -> some View {
        modifier(PressScale(pressed: pressed, scale: scale))
    }
}

private struct PressScale: ViewModifier {
    @Environment(\.atlasReduceMotion) private var reduceMotion
    let pressed: Bool
    let scale: CGFloat

    func body(content: Content) -> some View {
        content.animation(reduceMotion ? nil : AtlasMotion.press) { $0.scaleEffect(pressed ? scale : 1) }
    }
}

struct AtlasButtonStyle: ButtonStyle {
    var prominent = false

    func makeBody(configuration: Configuration) -> some View {
        Control(label: configuration.label, pressed: configuration.isPressed, prominent: prominent)
    }

    private struct Control: View {
        @Environment(\.isEnabled) private var enabled
        @Environment(\.isFocused) private var focused
        @State private var hovered = false
        let label: ButtonStyle.Configuration.Label
        let pressed: Bool
        let prominent: Bool

        var body: some View {
            // Pills, not rounded rectangles: softer, and they read as one family with the toolbar's buttons.
            let shape = Capsule()
            let isPressed = enabled && pressed
            label
                .font(AtlasFont.label)
                // Symbols can't read a weight from the custom font, so they'd render regular beside
                // medium text. Geist Medium is already medium, so the text doesn't change.
                .fontWeight(.medium)
                .foregroundStyle(prominent ? AtlasColor.canvas : AtlasColor.ink)
                .padding(.horizontal, 14)
                .frame(minHeight: 32)
                .background {
                    shape.fill(fill).animation(AtlasMotion.hover(hovered), value: hovered)
                }
                .overlay(shape.strokeBorder(focused ? AtlasColor.focus : (prominent ? .clear : AtlasColor.border)))
                .atlasPressScale(isPressed, to: 0.97)
                .opacity(enabled ? 1 : 0.48)
                .contentShape(shape)
                .onHover { hovered = $0 }
        }

        private var fill: Color {
            if prominent { return AtlasColor.ink.opacity(enabled && pressed ? 0.78 : (enabled && hovered ? 0.88 : 1)) }
            if enabled && pressed { return AtlasColor.selected }
            return enabled && hovered ? AtlasColor.fill : AtlasColor.canvas
        }
    }
}

struct AtlasRowButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        Row(label: configuration.label, pressed: configuration.isPressed)
    }

    // A view, not state on the style: hover state belongs to each row, not the shared style value.
    private struct Row: View {
        @Environment(\.isEnabled) private var enabled
        @Environment(\.isFocused) private var focused
        @State private var hovered = false
        let label: ButtonStyle.Configuration.Label
        let pressed: Bool

        var body: some View {
            let shape = RoundedRectangle(cornerRadius: AtlasRadius.row, style: .continuous)
            label
                .padding(.horizontal, AtlasSpace.s)
                .frame(minHeight: 34)
                .background {
                    shape.fill(fill).animation(AtlasMotion.hover(hovered), value: hovered)
                }
                .overlay(shape.strokeBorder(focused ? AtlasColor.focus : .clear).allowsHitTesting(false))
                .contentShape(shape)
                .onHover { hovered = $0 }
        }

        private var fill: Color {
            if enabled && pressed { return AtlasColor.selected }
            if enabled && hovered { return AtlasColor.fill }
            return .clear
        }
    }
}

/// Atlas's segmented control: a neutral selected pill that slides between options. The system
/// segmented picker takes the window tint and draws the selection as a heavy dark block.
struct AtlasSegmentedControl<Value: Hashable>: View {
    let title: String
    let options: [Value]
    @Binding var selection: Value
    let label: (Value) -> String
    var help: (Value) -> String? = { _ in nil }

    @Environment(\.atlasReduceMotion) private var reduceMotion
    @Namespace private var indicator

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: AtlasRadius.control + 3, style: .continuous)
        HStack(spacing: 2) {
            ForEach(options, id: \.self) { option in
                let selected = selection == option
                Button { selection = option } label: {
                    Text(label(option))
                        .font(AtlasFont.label)
                        .foregroundStyle(selected ? AtlasColor.ink : AtlasColor.muted)
                        .lineLimit(1)
                        .padding(.horizontal, 10)
                        .frame(minHeight: 26)
                        .contentShape(Rectangle())
                        .background {
                            if selected {
                                let pill = RoundedRectangle(cornerRadius: AtlasRadius.control, style: .continuous)
                                let fill = pill.fill(AtlasColor.canvas).overlay(pill.strokeBorder(AtlasColor.border))
                                if reduceMotion {
                                    fill.transition(.opacity)
                                } else {
                                    fill.matchedGeometryEffect(id: "selection", in: indicator)
                                }
                            }
                        }
                }
                .buttonStyle(.plain)
                .help(help(option) ?? label(option))
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .padding(3)
        .background(AtlasColor.fill, in: shape)
        .overlay(shape.strokeBorder(AtlasColor.border).allowsHitTesting(false))
        .animation(reduceMotion ? AtlasMotion.reducedSelection : AtlasMotion.selection, value: selection)
        .fixedSize()
        .accessibilityElement(children: .contain)
        .accessibilityLabel(title)
    }
}

extension EnvironmentValues {
    /// Reduce Motion, or a snapshot fixture run, which has to hold still. Read this instead of
    /// `accessibilityReduceMotion`.
    var atlasReduceMotion: Bool { accessibilityReduceMotion || FixtureMode.isActive }
}
