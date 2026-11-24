import AppKit
import CoreText
import SwiftUI

enum AtlasFont {
    static let body = sans(13)
    static let detail = sans(14)
    static let caption = sans(12, relativeTo: .caption)
    static let label = sans(13, weight: .medium)
    static let rowTitle = sans(13, weight: .semibold)
    static let section = sans(14, weight: .semibold, relativeTo: .headline)
    static let heading = sans(22, weight: .semibold, relativeTo: .title2)
    static let title = sans(27, weight: .semibold, relativeTo: .title)
    static let code = mono(13, relativeTo: .body)
    static let metadata = mono(11, relativeTo: .caption)

    private enum Weight: String {
        case regular = "Regular"
        case medium = "Medium"
        case semibold = "SemiBold"
    }

    private static let registered: Void = {
        let folder = Bundle.main.url(forResource: "Fonts", withExtension: nil)
            ?? Bundle.module.url(forResource: "Fonts", withExtension: nil)
        let files = ["Geist-Regular", "Geist-Medium", "Geist-SemiBold", "GeistMono-Regular"]
        for name in files {
            if let url = folder?.appending(path: "\(name).otf") {
                CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
            }
        }
    }()

    private static func sans(_ size: CGFloat, weight: Weight = .regular, relativeTo style: Font.TextStyle = .body) -> Font {
        _ = registered
        return .custom("Geist-\(weight.rawValue)", size: size, relativeTo: style)
    }

    private static func mono(_ size: CGFloat, relativeTo style: Font.TextStyle) -> Font {
        _ = registered
        return .custom("GeistMono-Regular", size: size, relativeTo: style)
    }
}

enum AtlasColor {
    static let canvas = gray(light: 255, dark: 10)
    static let inset = gray(light: 250, dark: 17)
    static let fill = gray(light: 245, dark: 27)
    static let selected = gray(light: 235, dark: 38)
    static let border = gray(light: 230, dark: 45)
    static let focus = gray(light: 86, dark: 176)
    static let muted = gray(light: 102, dark: 161)
    static let ink = gray(light: 23, dark: 237)

    private static func gray(light: UInt8, dark: UInt8) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let value = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
            let white = CGFloat(value) / 255
            return NSColor(srgbRed: white, green: white, blue: white, alpha: 1)
        })
    }
}

struct AtlasDivider: View {
    var body: some View {
        Rectangle().fill(AtlasColor.border).frame(height: 1)
            .accessibilityHidden(true)
    }
}

struct AtlasCard<Content: View>: View {
    var fill = AtlasColor.canvas
    @ViewBuilder let content: Content

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 10)
        content
            .background(fill, in: shape)
            .clipShape(shape)
            .overlay(shape.strokeBorder(AtlasColor.border).allowsHitTesting(false))
    }
}

struct AtlasSearchField: View {
    let prompt: String
    let accessibilityTitle: String
    @Binding var text: String
    var focus: FocusState<Bool>.Binding

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 6)
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(AtlasColor.muted)
                .accessibilityHidden(true)
            TextField(prompt, text: $text)
                .textFieldStyle(.plain)
                .accessibilityLabel(accessibilityTitle)
                .focused(focus)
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
        .padding(.leading, 10)
        .padding(.trailing, 6)
        .frame(minHeight: 34)
        .background(AtlasColor.canvas, in: shape)
        .overlay(shape.strokeBorder(focus.wrappedValue ? AtlasColor.focus : AtlasColor.border).allowsHitTesting(false))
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
        @Environment(\.accessibilityReduceMotion) private var reduceMotion
        @State private var hovered = false
        let label: ButtonStyle.Configuration.Label
        let pressed: Bool
        let prominent: Bool

        var body: some View {
            let shape = RoundedRectangle(cornerRadius: 6)
            let isPressed = enabled && pressed
            label
                .font(AtlasFont.label)
                .foregroundStyle(prominent ? AtlasColor.canvas : AtlasColor.ink)
                .padding(.horizontal, 11)
                .frame(minHeight: 32)
                .background(fill, in: shape)
                .overlay(shape.strokeBorder(focused ? AtlasColor.focus : (prominent ? .clear : AtlasColor.border)))
                .animation(reduceMotion ? nil : .easeOut(duration: 0.15)) { button in
                    button.scaleEffect(isPressed ? 0.96 : 1)
                }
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
    @Environment(\.isEnabled) private var enabled
    @Environment(\.isFocused) private var focused
    @State private var hovered = false

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: 6)
        configuration.label
            .padding(.horizontal, 8)
            .frame(minHeight: 34)
            .background(rowFill(pressed: configuration.isPressed), in: shape)
            .overlay(shape.strokeBorder(focused ? AtlasColor.focus : .clear).allowsHitTesting(false))
            .contentShape(shape)
            .onHover { hovered = $0 }
    }

    private func rowFill(pressed: Bool) -> Color {
        if enabled && pressed { return AtlasColor.selected }
        if enabled && hovered { return AtlasColor.fill }
        return .clear
    }
}
