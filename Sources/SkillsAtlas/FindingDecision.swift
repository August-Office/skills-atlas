import AppKit
import AtlasCore
import SwiftUI

/// What a person can do about a copy's findings, always in the same place: say it's fine, ask an
/// agent, or remove it. Shown above the findings on the Security tab.
struct FindingDecision: View {
    let model: LibraryModel
    let location: SkillLocation
    @State private var copied: String?
    @State private var confirming: [HealthItem] = []

    private var open: [HealthItem] {
        guard let report = model.healthReport else { return [] }
        return (report.items + report.agentOwned).filter(concerns)
    }

    private var marked: [HealthItem] {
        (model.healthReport?.dismissed ?? []).filter { $0.trustedSource == nil && concerns($0) }
    }

    /// Findings in this copy's files. Duplicates and versions are decided elsewhere.
    private func concerns(_ item: HealthItem) -> Bool {
        item.paths.contains(location.folder.path) && !item.findings.isEmpty
    }

    private var skill: Skill? { model.skills.first { $0.locations.contains { $0.id == location.id } } }

    var body: some View {
        let open = open, marked = marked
        if !open.isEmpty || !marked.isEmpty || ownerNote != nil {
            VStack(alignment: .leading, spacing: AtlasSpace.s) {
                if let ownerNote {
                    Text(ownerNote).font(AtlasFont.caption).foregroundStyle(AtlasColor.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
                // The buttons wrap under each other when the inspector is narrow.
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: AtlasSpace.s) { buttons(open, marked) }
                    VStack(alignment: .leading, spacing: AtlasSpace.s) { buttons(open, marked) }
                }
                if let copied {
                    Label(copied, systemImage: "checkmark").font(AtlasFont.caption).foregroundStyle(AtlasColor.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .confirmCriticalOK($confirming, model: model)
        }
    }

    @ViewBuilder
    private func buttons(_ open: [HealthItem], _ marked: [HealthItem]) -> some View {
        if !open.isEmpty {
            Button("Looks OK") {
                if open.contains(where: { $0.severity == .critical }) { confirming = open } else { model.setHealthItems(open, reviewed: true) }
            }
            // Never the prominent choice: dismissing shouldn't be easier than reading.
            .buttonStyle(AtlasButtonStyle())
            .help("Stop counting these until the skill changes")
            if let prompt = open.sorted(by: { $0.severity > $1.severity }).compactMap(\.agentPrompt).first {
                Button("Ask an Agent") { copy(prompt, "Prompt copied. Paste it into Claude Code, Codex or another agent.") }
                    .buttonStyle(AtlasButtonStyle())
                    .help("Copy a question about these lines to paste into an agent")
            }
        } else if !marked.isEmpty {
            Label("Marked as OK", systemImage: "checkmark.circle").font(AtlasFont.label)
            Button("Undo") { model.setHealthItems(marked, reviewed: false) }
                .buttonStyle(AtlasButtonStyle())
                .help("Count these again")
        }
        if let command = location.disablePluginCommand {
            Button("Copy Disable Command") { copy(command, "Copied. Run it in Terminal to turn the plugin off.") }
                .buttonStyle(AtlasButtonStyle())
                .help(command)
        }
        if location.canRemove, let skill {
            Button("Remove…") { model.reviewRemoval(of: skill, location: location) }
                .buttonStyle(AtlasButtonStyle())
                .disabled(model.presentsSheet)
                .help("Review this copy before moving it to the Trash")
        }
    }

    private func copy(_ text: String, _ message: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        copied = message
    }

    private var ownerNote: String? {
        switch location.attribution {
        case .builtIn(let agent): "Built into \(agent.name). Only an update to \(agent.name) can change it."
        case .account(let agent): "\(agent.name) syncs this from your account. Remove or change it there."
        case .plugin(let agent): "Part of a \(agent == .gemini ? "Gemini CLI extension" : "\(agent.name) plugin"). Turn the plugin off to stop using it."
        default: nil
        }
    }
}

extension SkillLocation {
    /// Turns a Claude Code plugin off. Nil when its name could mean anything else to a shell.
    var disablePluginCommand: String? {
        guard scope == .plugin, agents == [.claude], let origin,
              origin.wholeMatch(of: /[A-Za-z0-9][A-Za-z0-9._-]*@[A-Za-z0-9][A-Za-z0-9._-]*/) != nil else { return nil }
        return "claude plugin disable \(origin)"
    }
}

extension View {
    /// Asks before critical findings stop counting.
    func confirmCriticalOK(_ items: Binding<[HealthItem]>, model: LibraryModel) -> some View {
        alert("Mark a Critical Finding as OK?", isPresented: Binding(
            get: { !items.wrappedValue.isEmpty },
            set: { if !$0 { items.wrappedValue = [] } }
        ), presenting: items.wrappedValue) { chosen in
            Button("Looks OK", role: .destructive) { model.setHealthItems(chosen, reviewed: true) }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("Only do this if you’ve read the flagged lines. It stays hidden until the skill changes.")
        }
    }
}
