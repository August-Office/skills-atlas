import AppKit
import AtlasCore
import SwiftUI

/// Agent logos in views use pre-coloured light/dark art: template images get vibrancy in the
/// sidebar and ignore their foreground colour. Menus use template images so they follow highlight.
///
/// Every logo is the same size. Each bundled PNG is cropped to its visible mark first, because the
/// artwork sits on a 640 pt square with different amounts of empty space around it. The longest
/// visible edge then measures `side` points for every agent, including the symbol fallbacks.
struct AgentLogo: View {
    /// The one size for agent logos everywhere. Matches the detail text size.
    static let side: CGFloat = 14

    @Environment(\.colorScheme) private var colorScheme
    let agent: Agent
    /// Replaces the agent's name on hover, where the logo stands for more than the agent.
    var help: String?

    var body: some View {
        Group {
            if let logo = Self.images["\(agent.logo)-\(colorScheme == .dark ? "dark" : "light")"] {
                Image(nsImage: logo)
                    .resizable()
                    .scaledToFit()
            } else {
                Image(systemName: agent.icon)
                    .font(AtlasFont.detail)
            }
        }
        .frame(width: Self.side, height: Self.side)
        // Hovering anywhere in the square, not just the drawn pixels, names the agent.
        .contentShape(Rectangle())
        .help(help ?? agent.name)
        .accessibilityHidden(true)
    }

    /// Menus and pop-up pickers render images at their intrinsic size and ignore `.frame`,
    /// so the image is already `side` points on its longest edge.
    static func menuImage(for agent: Agent) -> Image {
        templates[agent].map { Image(nsImage: $0) } ?? Image(systemName: agent.icon)
    }

    private static let images: [String: NSImage] = {
        guard let directory = Bundle.main.url(forResource: "AgentLogos", withExtension: nil)
            ?? devResources.url(forResource: "AgentLogos", withExtension: nil),
              let files = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        else { return [:] }

        var images: [String: NSImage] = [:]
        for url in files where url.pathExtension == "png" {
            guard let image = NSImage(contentsOf: url), let mark = trimmed(image) else { continue }
            let scale = AgentLogo.side / max(mark.size.width, mark.size.height)
            mark.size = NSSize(width: mark.size.width * scale, height: mark.size.height * scale)
            images[url.deletingPathExtension().lastPathComponent] = mark
        }
        return images
    }()

    private static let templates: [Agent: NSImage] = {
        var templates: [Agent: NSImage] = [:]
        for agent in Agent.allCases {
            guard let image = images["\(agent.logo)-light"]?.copy() as? NSImage else { continue }
            image.isTemplate = true
            templates[agent] = image
        }
        return templates
    }()

    /// Crops the transparent margin around the mark. Returns nil if the image has no visible pixels.
    private static func trimmed(_ image: NSImage) -> NSImage? {
        guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        let width = cg.width
        let height = cg.height
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        var bounds: CGRect?
        pixels.withUnsafeMutableBytes { buffer in
            guard let context = CGContext(
                data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
                bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return }
            context.draw(cg, in: CGRect(x: 0, y: 0, width: width, height: height))

            var minX = width, minY = height, maxX = -1, maxY = -1
            for y in 0..<height {
                for x in 0..<width where buffer[(y * width + x) * 4 + 3] > 8 {
                    minX = min(minX, x)
                    maxX = max(maxX, x)
                    minY = min(minY, y)
                    maxY = max(maxY, y)
                }
            }
            if maxX >= 0 {
                bounds = CGRect(x: minX, y: minY, width: maxX - minX + 1, height: maxY - minY + 1)
            }
        }
        guard let bounds, let cropped = cg.cropping(to: bounds) else { return nil }
        return NSImage(cgImage: cropped, size: .zero)
    }
}

struct AgentLabel: View {
    let agent: Agent
    /// Use inside `Menu` and `Picker` content.
    var inMenu = false

    var body: some View {
        Label {
            Text(agent.name)
        } icon: {
            if inMenu {
                AgentLogo.menuImage(for: agent)
            } else {
                AgentLogo(agent: agent)
            }
        }
    }
}
