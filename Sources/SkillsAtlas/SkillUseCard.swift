import AtlasCore
import SwiftUI

/// How to use a skill in the agents Atlas can ask, and whether they say they loaded it.
struct SkillUseCard: View {
    let skill: Skill
    let model: LibraryModel

    /// Agents that read a copy and that Atlas knows how to ask.
    private var agents: [Agent] {
        let readers = Set(skill.activeLocations.flatMap(\.agents))
        return [Agent.claude, .codex].filter { readers.contains($0) && model.relevantAgents.contains($0) }
    }

    /// Project copies load only inside the project, where Atlas doesn't start agents.
    private var askable: [Agent] {
        agents.filter { agent in
            model.askableAgents.contains(agent)
                && skill.activeLocations.contains { $0.scope != .project && $0.agents.contains(agent) }
        }
    }

    var body: some View {
        let agents = agents
        if !agents.isEmpty {
            DetailGroup(title: "How to Use It") {
                ForEach(agents) { agent in
                    row(agent)
                }
                if !askable.isEmpty { check }
            }
            .task(id: skill.id) { await model.refreshAskableAgents() }
        }
    }

    private func row(_ agent: Agent) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: AtlasSpace.s) {
            AgentLogo(agent: agent)
            VStack(alignment: .leading, spacing: 2) {
                Text(agent.name).font(AtlasFont.label)
                Text(usage(agent))
                    .font(AtlasFont.caption)
                    .foregroundStyle(AtlasColor.muted)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                if let problem = problem(agent) {
                    Text(problem)
                        .font(AtlasFont.caption)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: AtlasSpace.s)
            status(agent)
        }
        .accessibilityElement(children: .combine)
    }

    private var claudeCopy: SkillLocation? {
        skill.activeLocations.first { $0.agents.contains(.claude) }
    }

    private func usage(_ agent: Agent) -> String {
        guard agent == .claude, let copy = claudeCopy else { return "Type $\(skill.manifest.name)" }
        return switch copy.manifest.invocation {
        case .anyone: "Type /\(copy.commandName), or let Claude choose it"
        case .personOnly: "Only when you type /\(copy.commandName). Claude won’t choose it."
        case .agentOnly: "Only when Claude chooses it. It isn’t in the / menu."
        case .nobody: "The skill’s own settings keep it out of the / menu and from Claude."
        }
    }

    @ViewBuilder
    private func status(_ agent: Agent) -> some View {
        switch model.agentLoads[agent]?.state(of: skill) {
        case .loaded?:
            Label("Loaded", systemImage: "checkmark.circle")
                .help("\(agent.name) says it loads this skill. Sessions that were already open keep their old list.")
        case .notListed?:
            Label("Can’t Tell", systemImage: "questionmark.circle")
                .help("Claude Code leaves skills out of its list when only Claude can start them.")
        case .off?:
            Label("Off", systemImage: "minus.circle")
        case .failed?, .missing?:
            Label("Not Loaded", systemImage: "exclamationmark.triangle").foregroundStyle(AtlasColor.warning)
        case nil:
            EmptyView()
        }
    }

    /// What to do when the agent doesn't have it, in one line.
    private func problem(_ agent: Agent) -> String? {
        if let error = model.agentLoadErrors[agent] { return error }
        switch model.agentLoads[agent]?.state(of: skill) {
        case .off?: return "Turned off in \(agent.name)’s settings."
        case .failed(let message)?: return "\(agent.name) couldn’t read it: \(message)"
        case .missing?: return "\(agent.name) didn’t list it. Open Health to check the file, or install it again."
        case .loaded?, .notListed?, nil: return nil
        }
    }

    private var check: some View {
        HStack(spacing: AtlasSpace.s) {
            Button("Check With \(askable.map(\.name).formatted(.list(type: .and)))") {
                Task { await model.askAgents(askable) }
            }
            .buttonStyle(AtlasButtonStyle())
            .disabled(model.askingAgents)
            .help("Ask which skills they loaded")
            if model.askingAgents {
                AtlasProgress("Asking…")
            } else {
                InfoTip("Starts the agent for a moment and asks which skills it loaded. No prompt is sent. Claude Code’s hooks and MCP servers stay off.")
            }
        }
        .padding(.top, AtlasSpace.xs)
    }
}

/// After an install: what to type, since the skill shows up only in a new session.
struct SkillFirstUse: View {
    let skill: Skill
    let model: LibraryModel

    var body: some View {
        VStack(alignment: .leading, spacing: AtlasSpace.m) {
            Text("Start a new session to use it. Open ones keep their old list.")
                .font(AtlasFont.caption)
                .foregroundStyle(AtlasColor.muted)
            SkillUseCard(skill: skill, model: model)
        }
    }
}
