import Foundation

extension Library {
    /// Agents Atlas can read activity for, in registry order.
    public nonisolated static var activityAgents: [Agent] {
        Agent.allCases.filter { $0.definition?.activity != nil }
    }

    /// Reads new activity for `agents` (every supported agent by default) and returns all counts.
    /// Only files that are new or changed since the last refresh are read.
    public func refreshActivity(agents: [Agent]? = nil) async throws -> ActivitySnapshot {
        let selected = agents ?? Self.activityAgents
        let locations = selected.compactMap(activityLocation(for:))
        return try await activityIndex.refresh(locations)
    }

    /// Counts gathered so far, without reading any logs.
    public func activitySnapshot() async -> ActivitySnapshot {
        await activityIndex.snapshot()
    }

    /// Whether activity counts are saved between launches.
    public func isActivityPersistent() async -> Bool {
        await activityIndex.isPersistent
    }

    /// Turns saving on or off. Call this only after the person agrees. Turning it off deletes the
    /// saved counts; the in-memory counts stay until `clearActivity()`.
    public func setActivityPersistence(_ enabled: Bool) async throws {
        try await activityIndex.setPersistent(enabled)
    }

    /// Forgets all collected activity, in memory and on disk.
    public func clearActivity() async throws {
        try await activityIndex.clear()
    }

    /// Reads one agent's history and reports it in the older per-agent shape.
    public func readActivity(source: Agent) async throws -> ActivityReport {
        guard activityLocation(for: source) != nil else {
            throw AtlasError("Atlas can’t read activity for \(source.name) yet.")
        }
        let snapshot = try await refreshActivity(agents: [source])
        return ActivityReport(snapshot: snapshot, agent: source)
    }

    func activityLocation(for agent: Agent) -> ActivityLocation? {
        guard let source = discovery.registry.definition(agent.rawValue)?.activity else { return nil }
        let env = discovery.environment
        func resolve(_ location: RootLocation) -> URL { discovery.resolve(location) }
        switch source {
        case .claudeTranscripts:
            return ActivityLocation(agent: agent, source: source, roots: [discovery.claudeHome.appending(path: "projects")])
        case .geminiSessions:
            return ActivityLocation(agent: agent, source: source, roots: [discovery.geminiHome.appending(path: "tmp")],
                                    projectFolders: GeminiReader.projectFolders(geminiHome: discovery.geminiHome))
        case .codexRollouts:
            return ActivityLocation(agent: agent, source: source, roots: [
                discovery.codexHome.appending(path: "sessions"), discovery.codexHome.appending(path: "archived_sessions")
            ])
        case .openCodeDatabase:
            if let path = env["OPENCODE_DB"], path.hasPrefix("/") {
                return ActivityLocation(agent: agent, source: source, roots: [URL(fileURLWithPath: path)])
            }
            return ActivityLocation(agent: agent, source: source,
                                    roots: [resolve(.environment("XDG_DATA_HOME", fallback: ".local/share", path: "opencode"))])
        case .copilotSessions:
            return ActivityLocation(agent: agent, source: source,
                                    roots: [resolve(.environment("COPILOT_HOME", fallback: ".copilot", path: "session-state"))])
        case .qwenTranscripts:
            return ActivityLocation(agent: agent, source: source, roots: [resolve(.home(".qwen/projects"))])
        }
    }
}
