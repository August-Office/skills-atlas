// Renders the DMG window background: the app footer's horizon (AtlasOrb.horizonCells) on the canvas
// colour, with a small arrow between the two icons. Built together with AtlasArt.swift by
// scripts/make-dmg-background.sh so the orb is the app's own, not a copy.
//
//   dmg-background <out-dir> [light|dark]
//
// Writes bg.png (1x) and bg@2x.png into <out-dir>. Cells are whole device pixels at both scales
// (2 px at 1x, 4 px at 2x), so the dither stays crisp.
import CoreGraphics
import Foundation
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

// AtlasArt.swift reads this from AtlasStyle.swift in the app; nothing here animates.
extension EnvironmentValues {
    var atlasReduceMotion: Bool { true }
}

/// Window content size in points. Keep in step with the bounds in make-dmg.sh.
let width = 900
let height = 440
/// The footer's size: 100 rows at 2 pt, so 450 columns across 900 pt.
let rows = 100
let cellPoints = 2
/// Icon centres, in points from the top left of the content area. Keep in step with make-dmg.sh.
let iconY = 170
let appX = 300
let applicationsX = 600

@main
struct DMGBackground {
    static func main() throws {
        let arguments = CommandLine.arguments
        guard arguments.count >= 2 else {
            FileHandle.standardError.write(Data("usage: dmg-background <out-dir> [light|dark]\n".utf8))
            exit(2)
        }
        let dark = arguments.count > 2 && arguments[2] == "dark"
        let directory = URL(fileURLWithPath: arguments[1], isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try write(render(scale: 1, dark: dark), to: directory.appendingPathComponent("bg.png"))
        try write(render(scale: 2, dark: dark), to: directory.appendingPathComponent("bg@2x.png"))
    }

    static func render(scale: Int, dark: Bool) -> CGImage {
        let w = width * scale, h = height * scale
        let cell = cellPoints * scale
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        let context = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.interpolationQuality = .none

        // The app's canvas colour.
        let canvas: CGFloat = dark ? 10 / 255 : 1
        context.setFillColor(CGColor(srgbRed: canvas, green: canvas, blue: canvas, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: w, height: h))

        // The horizon, centred on the bottom edge. CGContext's origin is bottom left.
        let columns = w / cell
        let cells = AtlasOrb.horizonCells(columns: columns, rows: rows)
        let horizon = AtlasOrb.image(cells, width: columns, height: rows, ink: AtlasOrb.ink(dark: dark), dark: dark)
        context.draw(horizon, in: CGRect(x: (w - columns * cell) / 2, y: 0, width: columns * cell, height: rows * cell))

        // A thin arrow between the icons, in the app's muted gray, on the same cell grid.
        let gray: CGFloat = (dark ? 161 : 102) / 255
        context.setFillColor(CGColor(srgbRed: gray, green: gray, blue: gray, alpha: 1))
        let midX = (appX + applicationsX) / 2 * scale / cell
        let midY = (height - iconY) * scale / cell          // row from the bottom
        let shaft = 10
        func square(_ column: Int, _ row: Int) {
            context.fill(CGRect(x: column * cell, y: row * cell, width: cell, height: cell))
        }
        for column in (midX - shaft)...(midX + shaft) { square(column, midY) }
        for step in 1...4 {                                  // head: two diagonals meeting at the tip
            square(midX + shaft - step, midY + step)
            square(midX + shaft - step, midY - step)
        }
        return context.makeImage()!
    }

    static func write(_ image: CGImage, to url: URL) throws {
        let dpi = Double(image.width) / Double(width) * 72
        let properties: [CFString: Any] = [kCGImagePropertyDPIWidth: dpi, kCGImagePropertyDPIHeight: dpi]
        guard let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
            throw CocoaError(.fileWriteUnknown)
        }
        CGImageDestinationAddImage(destination, image, properties as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw CocoaError(.fileWriteUnknown) }
    }
}
