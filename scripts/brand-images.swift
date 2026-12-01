// Renders the repository's brand images from the app's own orb (AtlasOrb in AtlasArt.swift):
//
//   assets/social-preview.png   1280 x 640, GitHub's link card (Settings > Social preview)
//   assets/avatar.png           1024 x 1024, the organisation's profile picture
//
// Built together with AtlasArt.swift by scripts/make-brand-images.sh. Every orb cell is a whole
// number of pixels, so the dither stays crisp.
import CoreGraphics
import CoreText
import Foundation
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

// AtlasArt.swift reads this from AtlasStyle.swift in the app; nothing here animates.
extension EnvironmentValues {
    var atlasReduceMotion: Bool { true }
}

/// The app's dark canvas, the icon's tile and the muted text colour, as sRGB grays.
let canvas: CGFloat = 10 / 255
let tile: CGFloat = 23 / 255
let ink: CGFloat = 237 / 255
let muted: CGFloat = 161 / 255

@main
struct BrandImages {
    static func main() throws {
        let arguments = CommandLine.arguments
        guard arguments.count == 3 else {
            FileHandle.standardError.write(Data("usage: brand-images <fonts-dir> <out-dir>\n".utf8))
            exit(2)
        }
        let fonts = URL(fileURLWithPath: arguments[1], isDirectory: true)
        for name in ["Geist-SemiBold.otf", "Geist-Regular.otf"] {
            CTFontManagerRegisterFontsForURL(fonts.appending(path: name) as CFURL, .process, nil)
        }
        let out = URL(fileURLWithPath: arguments[2], isDirectory: true)
        try write(socialPreview(), to: out.appending(path: "social-preview.png"))
        try write(avatar(), to: out.appending(path: "avatar.png"))
    }

    /// The dark Home orb at rest, lit from below.
    static let orb = AtlasOrb.frame(direction: OrbMotion.restDirection, glow: 0, pulse: 0, lean: .zero, dark: true)

    static func context(width: Int, height: Int, gray: CGFloat) -> CGContext {
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.interpolationQuality = .none
        context.setFillColor(CGColor(srgbRed: gray, green: gray, blue: gray, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return context
    }

    /// Draws the orb with its centre at (x, y), `cell` pixels per bitmap pixel. CG's origin is bottom left.
    static func drawOrb(in context: CGContext, centerX x: Int, centerY y: Int, cell: Int) {
        let size = AtlasOrb.grid * cell
        context.draw(orb, in: CGRect(x: x - size / 2, y: y - size / 2, width: size, height: size))
    }

    static func socialPreview() -> CGImage {
        let width = 1280, height = 640
        let context = context(width: width, height: height, gray: canvas)
        drawOrb(in: context, centerX: 330, centerY: height / 2, cell: 3)
        let left: CGFloat = 640
        draw("Skills Atlas", font: "Geist-SemiBold", size: 88, gray: ink, x: left, baseline: 358, in: context)
        draw("See which coding agents can read", font: "Geist-Regular", size: 34, gray: muted, x: left, baseline: 290, in: context)
        draw("each skill on your Mac.", font: "Geist-Regular", size: 34, gray: muted, x: left, baseline: 246, in: context)
        return context.makeImage()!
    }

    static func avatar() -> CGImage {
        let size = 1024
        let context = context(width: size, height: size, gray: tile)
        drawOrb(in: context, centerX: size / 2, centerY: size / 2, cell: 5)
        return context.makeImage()!
    }

    static func draw(_ text: String, font name: String, size: CGFloat, gray: CGFloat, x: CGFloat, baseline: CGFloat, in context: CGContext) {
        let font = CTFontCreateWithName(name as CFString, size, nil)
        guard (CTFontCopyPostScriptName(font) as String) == name else {
            FileHandle.standardError.write(Data("missing font \(name)\n".utf8))
            exit(1)
        }
        let attributes: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(srgbRed: gray, green: gray, blue: gray, alpha: 1),
        ]
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attributes))
        context.saveGState()
        context.interpolationQuality = .high
        context.setShouldAntialias(true)
        context.textPosition = CGPoint(x: x, y: baseline)
        CTLineDraw(line, context)
        context.restoreGState()
    }

    static func write(_ image: CGImage, to url: URL) throws {
        guard let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
            throw CocoaError(.fileWriteUnknown)
        }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { throw CocoaError(.fileWriteUnknown) }
    }
}
