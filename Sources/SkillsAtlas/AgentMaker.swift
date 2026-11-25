import AtlasCore

extension Agent {
    /// Who makes the agent and what kind of tool it is, for the sidebar's second line. Atlas can't
    /// see which model an agent runs (most let you switch), so this names the maker rather than a model.
    /// Custom agents and ones Atlas has no record of return nil and show only their name.
    var maker: String? {
        switch self {
        case .codex: "OpenAI · CLI"
        case .claude: "Anthropic · CLI"
        case .cursor: "Anysphere · Editor"
        case .gemini: "Google · CLI"
        case .openCode: "SST · CLI"
        case .copilot: "GitHub · Editor"
        case .devin: "Cognition · Editor"
        case .cline: "Cline · Extension"
        case .roo: "Roo Code · Extension"
        case .continueDev: "Continue · Extension"
        case .amp: "Amp · CLI"
        case .kiro: "Amazon · Editor"
        case .factory: "Factory · CLI"
        case .goose: "Block · App"
        case .trae: "ByteDance · Editor"
        case .qwen: "Alibaba · CLI"
        case .augment: "Augment · Extension"
        case .antigravity: "Google · Editor"
        case .openHands: "All Hands · CLI"
        case .zed: "Zed · Editor"
        default: nil
        }
    }
}
