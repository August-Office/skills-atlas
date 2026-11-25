import AtlasCore
import SwiftUI

private struct SkillRow: View {
    let skill: Skill

    private var agents: [Agent] {
        let found = Set(skill.locations.filter { $0.scope != .cache }.flatMap(\.agents))
        return Agent.allCases.filter(found.contains)
    }

    var body: some View {
        let agents = self.agents
        let readers = agents.map(\.name).joined(separator: ", ")
        VStack(alignment: .leading, spacing: AtlasSpace.xs) {
            HStack(spacing: 6) {
                Text(skill.displayName)
                    .font(AtlasFont.rowTitle)
                    .lineLimit(1)
                    .help(skill.displayName)
                if skill.hasDifferentInstructions {
                    Image(systemName: "square.on.square")
                        .font(AtlasFont.metadata)
                        .foregroundStyle(AtlasColor.muted)
                        .accessibilityLabel("Multiple instruction versions")
                        .help("Copies of this skill have different instructions")
                }
                Spacer(minLength: 4)
                AgentStrip(agents: agents)
                    .foregroundStyle(AtlasColor.muted)
                    .help("\(skill.locations.count) \(skill.locations.count == 1 ? "copy" : "copies") · \(readers)")
            }
            if let author = skill.author {
                Text(author.byline)
                    .font(AtlasFont.caption)
                    .foregroundStyle(AtlasColor.muted)
                    .lineLimit(1)
                    .help(author.help)
            }
            Text(skill.manifest.description.isEmpty ? "No description" : skill.manifest.description)
                .font(AtlasFont.caption)
                .foregroundStyle(AtlasColor.muted)
                .lineLimit(2)
        }
        .foregroundStyle(AtlasColor.ink)
        .padding(.vertical, 10)
        .accessibilityElement(children: .combine)
        .accessibilityValue("\(skill.locations.count) \(skill.locations.count == 1 ? "copy" : "copies"), \(readers)")
    }
}

/// A skill row that draws its own highlight while several skills are selected.
struct HighlightedSkillRow: View {
    let skill: Skill
    let highlighted: Bool

    var body: some View {
        SkillRow(skill: skill)
            // Reaches past the row insets to fill the whole row, like the list's own highlight.
            .background {
                if highlighted { Rectangle().fill(AtlasColor.selected).padding(.horizontal, -AtlasSpace.l) }
            }
    }
}

/// Compact row of agent logos. Shows which agents can load a skill without reading labels.
struct AgentStrip: View {
    let agents: [Agent]
    /// Logos before the rest collapse into "+N". The full list is in the row's help and accessibility value.
    var limit = 4

    var body: some View {
        HStack(spacing: AtlasSpace.xs) {
            if agents.isEmpty {
                Image(systemName: "shippingbox").font(AtlasFont.caption).foregroundStyle(AtlasColor.muted)
            }
            ForEach(agents.prefix(limit)) { AgentLogo(agent: $0) }
            if agents.count > limit {
                Text("+\(agents.count - limit)")
                    .font(AtlasFont.metadata)
                    .monospacedDigit()
                    .help(agents.dropFirst(limit).map(\.name).formatted(.list(type: .and)))
            }
        }
        .fixedSize()
        .accessibilityHidden(true)
    }
}

struct PackageIcon: View {
    let size: CGFloat

    var body: some View {
        // Glyph and corner scale with the tile, so a small tile isn't crowded by a fixed 22 pt glyph.
        let shape = RoundedRectangle(cornerRadius: (size * 0.23).rounded())
        Image(systemName: "shippingbox")
            .font(.system(size: (size * 0.46).rounded(), weight: .regular))
            .foregroundStyle(AtlasColor.ink)
            .frame(width: size, height: size)
            .background(AtlasColor.inset, in: shape)
            .overlay(shape.strokeBorder(AtlasColor.border))
            .accessibilityHidden(true)
    }
}
