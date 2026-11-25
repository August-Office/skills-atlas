import AtlasCore

extension Agent {
    /// Who makes the agent and what kind of tool it is, for the sidebar's second line. Custom agents
    /// and ones Atlas has no record of return nil and show only their name.
    var maker: String? { definition?.maker }
}

extension AgentState {
    /// The state as the sidebar and Settings word it.
    var title: String {
        switch self {
        case .configured: "Configured"
        case .installed: "Installed"
        case .supported: "Supported"
        case .notDetected: "Not Detected"
        }
    }

    /// One line on what the state means, for tooltips.
    var explanation: String {
        switch self {
        case .configured: "Found on this Mac, with a skills folder."
        case .installed: "Found on this Mac. It has no skills folder yet."
        case .supported: "Atlas reads this agent's folders, but didn't find it on this Mac."
        case .notDetected: "None of this custom agent's folders exist yet."
        }
    }
}
