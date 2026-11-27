// Compares rendered screenshots with committed baselines, or records new baselines.
// Built and run by scripts/snapshots.sh:
//
//   snapshot-diff record  <rendered-dir> <baseline-dir> [--keep-others]
//   snapshot-diff compare <rendered-dir> <baseline-dir> <diff-dir>
//
// Baselines are stored at half of 1x. A rendered image is scaled down by the display's backing scale
// (a Retina Mac writes 2x files, a CI runner may write 1x) and by 2 more before it is compared or
// recorded.
//
// The comparison is perceptual rather than byte for byte. Both images are cut into 4 by 4 pixel
// blocks. A block counts as changed when its average colour difference passes `blockTolerance`, so
// antialiasing and font hinting that move a few pixels inside a glyph do not register. An image
// fails when more than `maxChangedBlocks` of its blocks changed, or when its size differs.

import AppKit
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

let blockSize = 4
/// Average difference per colour channel, 0 to 1, above which a block counts as changed.
let blockTolerance = 0.07
/// Share of changed blocks, 0 to 1, above which an image fails.
let maxChangedBlocks = 0.01

struct Pixels {
    var width: Int
    var height: Int
    var data: [UInt8]  // RGBA, premultiplied, sRGB
}

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(2)
}

func load(_ url: URL) -> CGImage? {
    guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
    return CGImageSourceCreateImageAtIndex(source, 0, nil)
}

func pixels(of image: CGImage, width: Int, height: Int) -> Pixels {
    var data = [UInt8](repeating: 0, count: width * height * 4)
    let space = CGColorSpace(name: CGColorSpace.sRGB)!
    data.withUnsafeMutableBytes { buffer in
        let context = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                bytesPerRow: width * 4, space: space,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
    }
    return Pixels(width: width, height: height, data: data)
}

func write(_ pixels: Pixels, to url: URL) {
    var data = pixels.data
    let space = CGColorSpace(name: CGColorSpace.sRGB)!
    let image: CGImage? = data.withUnsafeMutableBytes { buffer in
        CGContext(data: buffer.baseAddress, width: pixels.width, height: pixels.height, bitsPerComponent: 8,
                  bytesPerRow: pixels.width * 4, space: space,
                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)?.makeImage()
    }
    guard let image, let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)
    else { fail("Can't write \(url.path)") }
    CGImageDestinationAddImage(destination, image, nil)
    guard CGImageDestinationFinalize(destination) else { fail("Can't write \(url.path)") }
}

/// The scale the rendered files were written at.
func backingScale() -> Int {
    if let override = ProcessInfo.processInfo.environment["ATLAS_SNAPSHOT_SCALE"], let value = Int(override), value > 0 { return value }
    return Int(NSScreen.main?.backingScaleFactor ?? 1)
}

/// The image at the baseline size.
func normalized(_ image: CGImage, scale: Int) -> Pixels {
    pixels(of: image, width: max(1, image.width / scale), height: max(1, image.height / scale))
}

func pngs(in folder: URL) -> [String] {
    let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
    return names.filter { $0.hasSuffix(".png") && !$0.hasSuffix("-diff.png") }.sorted()
}

let arguments = CommandLine.arguments
guard arguments.count >= 4 else { fail("usage: snapshot-diff record|compare <rendered> <baseline> [<diff>]") }
let rendered = URL(fileURLWithPath: arguments[2], isDirectory: true)
let baselines = URL(fileURLWithPath: arguments[3], isDirectory: true)
/// Baselines keep half the pixels of a 1x window, which holds the PNGs to roughly 40 KB each. Layout,
/// colour and text weight still show at that size.
let shrink = 2
let scale = backingScale() * shrink

switch arguments[1] {
case "record":
    try? FileManager.default.createDirectory(at: baselines, withIntermediateDirectories: true)
    // A full run replaces the whole set, so baselines for screens that no longer exist go away.
    // A subset run (--keep-others) replaces only what it rendered and leaves other modes' baselines.
    if !arguments.dropFirst(4).contains("--keep-others") {
        for name in pngs(in: baselines) { try? FileManager.default.removeItem(at: baselines.appending(path: name)) }
    }
    let names = pngs(in: rendered)
    for name in names {
        guard let image = load(rendered.appending(path: name)) else { fail("Can't read \(name)") }
        write(normalized(image, scale: scale), to: baselines.appending(path: name))
    }
    print("Recorded \(names.count) baselines at \(scale / shrink)x, stored at half of 1x, in \(baselines.path)")

case "compare":
    guard arguments.count >= 5 else { fail("compare needs a diff folder") }
    let diffs = URL(fileURLWithPath: arguments[4], isDirectory: true)
    try? FileManager.default.removeItem(at: diffs)
    try? FileManager.default.createDirectory(at: diffs, withIntermediateDirectories: true)
    let expected = pngs(in: baselines)
    let actual = Set(pngs(in: rendered))
    var failures = 0
    for name in expected {
        guard actual.contains(name), let image = load(rendered.appending(path: name)) else {
            print("FAIL  \(name): not rendered")
            failures += 1
            continue
        }
        guard let baselineImage = load(baselines.appending(path: name)) else { fail("Can't read baseline \(name)") }
        var now = normalized(image, scale: scale)
        let was = pixels(of: baselineImage, width: baselineImage.width, height: baselineImage.height)
        // A window of fractional width renders a pixel wider or narrower between machines.
        if now.width != was.width || now.height != was.height,
           abs(now.width - was.width) <= 2, abs(now.height - was.height) <= 2 {
            now = pixels(of: image, width: was.width, height: was.height)
        }
        guard now.width == was.width, now.height == was.height else {
            print("FAIL  \(name): size \(now.width)x\(now.height), baseline \(was.width)x\(was.height)")
            write(now, to: diffs.appending(path: name.replacingOccurrences(of: ".png", with: "-diff.png")))
            failures += 1
            continue
        }
        let columns = (now.width + blockSize - 1) / blockSize
        let rows = (now.height + blockSize - 1) / blockSize
        var changed = Set<Int>()
        for row in 0..<rows {
            for column in 0..<columns {
                var total = 0
                var count = 0
                for y in (row * blockSize)..<min(now.height, (row + 1) * blockSize) {
                    for x in (column * blockSize)..<min(now.width, (column + 1) * blockSize) {
                        let index = (y * now.width + x) * 4
                        for channel in 0..<3 { total += abs(Int(now.data[index + channel]) - Int(was.data[index + channel])) }
                        count += 3
                    }
                }
                if Double(total) / Double(count) / 255 > blockTolerance { changed.insert(row * columns + column) }
            }
        }
        let share = Double(changed.count) / Double(columns * rows)
        let percent = String(format: "%.2f%%", share * 100)
        guard share > maxChangedBlocks else {
            print("ok    \(name): \(percent) of blocks changed")
            continue
        }
        print("FAIL  \(name): \(percent) of blocks changed, limit \(String(format: "%.2f%%", maxChangedBlocks * 100))")
        failures += 1
        // The new render, faded, with the changed blocks in red.
        var diff = now
        for index in stride(from: 0, to: diff.data.count, by: 4) {
            for channel in 0..<3 { diff.data[index + channel] = UInt8((Int(diff.data[index + channel]) + 765) / 4) }
        }
        for block in changed {
            let originX = (block % columns) * blockSize
            let originY = (block / columns) * blockSize
            for y in originY..<min(now.height, originY + blockSize) {
                for x in originX..<min(now.width, originX + blockSize) {
                    let index = (y * now.width + x) * 4
                    diff.data[index] = 235
                    diff.data[index + 1] = 40
                    diff.data[index + 2] = 40
                }
            }
        }
        write(diff, to: diffs.appending(path: name.replacingOccurrences(of: ".png", with: "-diff.png")))
    }
    for name in actual.subtracting(expected) {
        print("FAIL  \(name): no baseline. Run scripts/snapshots.sh --record")
        failures += 1
    }
    print("\(expected.count) compared, \(failures) failed")
    exit(failures == 0 ? 0 : 1)

default:
    fail("unknown command \(arguments[1])")
}
