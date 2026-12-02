import SwiftUI

/// Background a person reads once, behind a small ⓘ: a tooltip on hover, a popover on click, and
/// read out by VoiceOver. Never for what deletes files, changes other Macs or affects security or privacy:
/// that stays on screen.
struct InfoTip: View {
    let text: String
    @State private var shown = false

    init(_ text: String) { self.text = text }

    var body: some View {
        Button { shown.toggle() } label: {
            Image(systemName: "info.circle")
                .font(AtlasFont.system(.caption))
                .foregroundStyle(AtlasColor.muted)
                .frame(width: 20, height: 20)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(text)
        .accessibilityLabel("More Info")
        .accessibilityHint(text)
        .popover(isPresented: $shown, arrowEdge: .bottom) {
            Text(text)
                .font(AtlasFont.caption)
                .foregroundStyle(AtlasColor.ink)
                .fixedSize(horizontal: false, vertical: true)
                .frame(width: 260, alignment: .leading)
                .padding(AtlasSpace.m)
        }
    }
}

extension View {
    /// Puts an `InfoTip` after a title or label.
    func infoTip(_ text: String) -> some View {
        HStack(spacing: 2) {
            self
            InfoTip(text)
        }
    }
}
