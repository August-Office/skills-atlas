import AppKit
import AtlasCore
import SwiftUI

/// Agent logos in views use pre-coloured light/dark art: template images get vibrancy in the
/// sidebar and ignore their foreground colour. Menus use template images so they follow highlight.
struct AgentLogo: View {
    @Environment(\.colorScheme) private var colorScheme
    let agent: Agent
    var size: CGFloat = 16

    var body: some View {
        Group {
            if let logo = Self.images["\(agent.rawValue)-\(colorScheme == .dark ? "dark" : "light")"] {
                Image(nsImage: logo)
                    .resizable()
                    .scaledToFit()
            } else {
                Image(systemName: agent.icon)
                    .font(.system(size: size))
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }

    /// Menus and pop-up pickers render images at their intrinsic size and ignore `.frame`,
    /// so they get an image that is already 16 pt.
    static func menuImage(for agent: Agent) -> Image {
        templates[agent].map { Image(nsImage: $0) } ?? Image(systemName: agent.icon)
    }

    private static let images: [String: NSImage] = {
        guard let directory = Bundle.main.url(forResource: "AgentLogos", withExtension: nil)
            ?? Bundle.module.url(forResource: "AgentLogos", withExtension: nil),
              let files = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        else { return [:] }

        var images: [String: NSImage] = [:]
        for url in files where url.pathExtension == "png" {
            guard let image = NSImage(contentsOf: url) else { continue }
            let scale = 16 / max(image.size.width, image.size.height)
            image.size = NSSize(width: image.size.width * scale, height: image.size.height * scale)
            images[url.deletingPathExtension().lastPathComponent] = image
        }
        return images
    }()

    private static let templates: [Agent: NSImage] = {
        var templates: [Agent: NSImage] = [:]
        for agent in Agent.allCases {
            guard let image = images["\(agent.rawValue)-light"]?.copy() as? NSImage else { continue }
            image.isTemplate = true
            templates[agent] = image
        }
        return templates
    }()
}

struct AgentLabel: View {
    let agent: Agent
    var logoSize: CGFloat = 16
    /// Use inside `Menu` and `Picker` content.
    var inMenu = false

    var body: some View {
        Label {
            Text(agent.name)
        } icon: {
            if inMenu {
                AgentLogo.menuImage(for: agent)
            } else {
                AgentLogo(agent: agent, size: logoSize)
            }
        }
    }
}
