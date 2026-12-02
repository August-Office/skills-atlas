import Foundation
import Testing
@testable import AtlasCore

/// One real copy and links for multi-agent installs, Tidy Up, and the restart reminder.
struct InstallOnceTests {
    let home: TestHome
    init() throws { home = try TestHome() }

    private static func isLink(_ url: URL) -> Bool {
        (try? FileManager.default.destinationOfSymbolicLink(atPath: url.path)) != nil
    }

    /// Installs `source` the way the install sheet does: the real copy first, then a link for every other folder.
    private func installOnce(_ agents: Set<Agent>, install: (Agent) async throws -> String) async throws -> LinkedInstallPlan {
        let targets = await home.library.installTargets(for: agents, project: nil)
        let plan = try #require(LinkedInstallPlan(targets: targets, project: nil))
        let name = try await install(plan.real.agent)
        for target in plan.links { try await home.library.linkInstall(name: name, from: plan.real.agent, to: target.agent) }
        return plan
    }

    private func source(_ body: String = "# Steps") throws -> URL {
        try home.makeSkill(at: "Downloads/notes", name: "notes", body: body)
    }

    @Test func multiAgentInstallMakesOneFolderAndLinks() async throws {
        defer { home.cleanUp() }
        let folder = try source()
        let plan = try await installOnce([.claude, .codex, .cursor]) { agent in
            try await home.library.install(folder: folder, agent: agent, project: nil)
        }
        let shared = home.home.appending(path: ".agents/skills/notes")
        #expect(plan.real.folder.standardizedFileURL.path == home.home.appending(path: ".agents/skills").path)
        #expect(!Self.isLink(shared))
        #expect(FileManager.default.fileExists(atPath: shared.appending(path: "SKILL.md").path))
        for target in plan.links {
            let link = target.folder.appending(path: "notes")
            #expect(Self.isLink(link))
            #expect(try FileManager.default.destinationOfSymbolicLink(atPath: link.path) == shared.standardizedFileURL.path)
        }

        // Every chosen agent reads the same SKILL.md, and every location carries the receipt.
        let skill = try #require(await home.library.scan().skills.first { $0.manifest.name == "notes" })
        #expect(Set(skill.locations.map { $0.file.resolvingSymlinksInPath().path }).count == 1)
        let agents = Set(skill.locations.flatMap(\.agents))
        #expect(agents.isSuperset(of: [.claude, .codex, .cursor]))
        #expect(skill.versionGroups.count == 1)
        for location in skill.locations {
            let receipt = await home.library.receipt(for: location)
            #expect(receipt?.source == folder.path)
            #expect(receipt?.fingerprint == location.fingerprint)
            #expect(!location.hasLocalModifications)
        }
    }

    @Test func neverAddsTheSharedFolderWhenItWasntChosen() async throws {
        defer { home.cleanUp() }
        let folder = try source()
        let plan = try await installOnce([.claude, .kiro]) { agent in
            try await home.library.install(folder: folder, agent: agent, project: nil)
        }
        #expect(!FileManager.default.fileExists(atPath: home.home.appending(path: ".agents/skills/notes").path))
        // The real copy goes in the first folder the plan chose; the other agent gets a link to it.
        #expect(plan.links.count == 1)
        #expect(!Self.isLink(plan.real.folder.appending(path: "notes")))
        #expect(Self.isLink(try #require(plan.links.first).folder.appending(path: "notes")))
        #expect(Set([plan.real.agent] + plan.links.map(\.agent)) == [.claude, .kiro])
    }

    @Test func projectInstallsAndSingleFoldersKeepCopies() async throws {
        defer { home.cleanUp() }
        let project = home.home.appending(path: "Code/app")
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        let targets = await home.library.installTargets(for: [.claude, .kiro], project: project)
        #expect(targets.count > 1)
        #expect(LinkedInstallPlan(targets: targets, project: project) == nil)
        let single = await home.library.installTargets(for: [.claude], project: nil)
        #expect(LinkedInstallPlan(targets: single, project: nil) == nil)
    }

    @Test func linkingRefusesWithoutAnInstalledCopyOrOverAnExistingFolder() async throws {
        defer { home.cleanUp() }
        try home.makeSkill(at: ".agents/skills/notes", name: "notes")
        // Not installed by Atlas, so there's no receipt to share.
        await #expect(throws: AtlasError.self) { try await home.library.linkInstall(name: "notes", from: .codex, to: .claude) }
        #expect(!FileManager.default.fileExists(atPath: home.home.appending(path: ".claude/skills/notes").path))

        let folder = try source()
        _ = try await home.library.install(folder: folder, agent: .kiro, project: nil)
        try home.makeSkill(at: ".claude/skills/notes", name: "notes", body: "Mine")
        await #expect(throws: AtlasError.self) { try await home.library.linkInstall(name: "notes", from: .kiro, to: .claude) }
        #expect(try String(contentsOf: home.home.appending(path: ".claude/skills/notes/SKILL.md"), encoding: .utf8).contains("Mine"))
    }

    @Test func updateReplacesTheRealCopyOnceAndKeepsLinkReceipts() async throws {
        defer { home.cleanUp() }
        let github = FakeGitHub(["skills/pdf/SKILL.md": skillText("pdf", body: "Version one")])
        let (client, _) = github.client()
        let staged = try await GitHubSource.stage(GitHubReference("https://github.com/octo/skills/tree/main/skills/pdf")!, client: client)
        _ = try await installOnce([.claude, .codex]) { agent in try await home.library.install(staged, agent: agent, project: nil) }
        let link = home.home.appending(path: ".claude/skills/pdf")
        #expect(Self.isLink(link))

        github.set("skills/pdf/SKILL.md", skillText("pdf", body: "Version two"))
        let candidates = await home.library.updateCandidates(in: home.library.scan().skills)
        // One candidate for the one real copy, not one per agent.
        #expect(candidates.count == 1)
        #expect(candidates.first?.location.folder.standardizedFileURL.path == home.home.appending(path: ".agents/skills/pdf").path)
        let status = try #require(await UpdateChecker(client: client).check(candidates).first)
        #expect(status.state == .updateAvailable)
        let update = try await UpdateChecker(client: client).plan(status)
        try await home.library.applyUpdate(update, decision: update.decisionPreservingLocalChanges)

        #expect(Self.isLink(link))
        #expect(try String(contentsOf: link.appending(path: "SKILL.md"), encoding: .utf8).contains("Version two"))
        let skill = try #require(await home.library.scan().skills.first { $0.manifest.name == "pdf" })
        let claude = try #require(skill.locations.first { $0.agents.contains(.claude) })
        let receipt = try #require(await home.library.receipt(for: claude))
        #expect(receipt.provenance?.tree == status.remoteTree)
        #expect(!claude.hasLocalModifications)
        #expect(await home.library.updateCandidates(in: [skill]).count == 1)
        #expect(await UpdateChecker(client: client).check(home.library.updateCandidates(in: [skill])).first?.state == .upToDate)
    }

    @Test func removingALinkKeepsTheRealCopy() async throws {
        defer { home.cleanUp() }
        let folder = try source()
        _ = try await installOnce([.claude, .codex]) { agent in try await home.library.install(folder: folder, agent: agent, project: nil) }
        let skill = try #require(await home.library.scan().skills.first { $0.manifest.name == "notes" })
        let link = try #require(skill.locations.first { $0.removalKind == .link })
        let real = try #require(skill.locations.first { $0.removalKind == .folder })

        // The real copy alone would strand the link; with the link chosen too, nothing is left behind.
        #expect(real.linksLeftBehind(removing: [real.id], among: skill.locations).map(\.id) == [link.id])
        #expect(real.linksLeftBehind(removing: [real.id, link.id], among: skill.locations).isEmpty)
        #expect(link.linksLeftBehind(removing: [link.id], among: skill.locations).isEmpty)

        try await home.library.moveToTrash(link)
        #expect(!FileManager.default.fileExists(atPath: link.folder.path))
        #expect(FileManager.default.fileExists(atPath: real.file.path))
        let after = try #require(await home.library.scan().skills.first { $0.manifest.name == "notes" })
        #expect(!after.locations.flatMap(\.agents).contains(.claude))
        #expect(after.locations.flatMap(\.agents).contains(.codex))
    }

    @Test func removingTheRealCopyAloneHandsItToALinkedAgent() async throws {
        defer { home.cleanUp() }
        let folder = try source()
        let plan = try await installOnce([.claude, .kiro, .trae]) { agent in try await home.library.install(folder: folder, agent: agent, project: nil) }
        #expect(plan.links.count == 2)
        let skill = try #require(await home.library.scan().skills.first { $0.manifest.name == "notes" })
        let real = try #require(skill.locations.first { $0.removalKind == .folder })
        let failures = await home.library.moveToTrash([real], among: skill.locations)
        #expect(failures.isEmpty)

        // The real copy's own agent loses it; the agents behind the links keep it, through one folder.
        #expect(!FileManager.default.fileExists(atPath: real.folder.path))
        let after = try #require(await home.library.scan().skills.first { $0.manifest.name == "notes" })
        let agents = Set(after.locations.flatMap(\.agents))
        #expect(!agents.contains(plan.real.agent))
        #expect(agents.isSuperset(of: Set(plan.links.map(\.agent))))
        #expect(Set(after.locations.map { $0.resolvedFolder.standardizedFileURL.path }).count == 1)
        #expect(after.locations.filter { $0.removalKind == .folder }.count == 1)
        for location in after.locations {
            #expect(await home.library.receipt(for: location)?.source == folder.path)
        }
    }

    @Test func undoingAFixKeepsLinkReceipts() async throws {
        defer { home.cleanUp() }
        let source = home.home.appending(path: "Downloads/notes")
        try home.write("---\nname: notes\ndescription: Takes notes.\nallowed-tools: Bash Read\n---\n# Notes\n", to: source.appending(path: "SKILL.md"))
        _ = try await installOnce([.claude, .codex]) { agent in try await home.library.install(folder: source, agent: agent, project: nil) }
        let catalog = await home.library.scan()
        let report = try await HealthAnalyzer(cache: HealthCache()).report(for: catalog, context: HealthContext())
        let plan = home.library.tidyUpPlan(report: report, catalog: catalog)
        #expect(plan.fixes.count == 1)
        #expect(plan.copies.isEmpty)
        let outcome = await home.library.applyHealthFixes(plan.fixes)
        try await home.library.undoHealthFix(try #require(outcome.applied.first))
        let skill = try #require(await home.library.scan().skills.first { $0.manifest.name == "notes" })
        for location in skill.locations {
            #expect(await home.library.receipt(for: location)?.source == source.path)
            #expect(!location.hasLocalModifications)
        }
    }

    // MARK: Tidy Up

    @Test func tidyUpFixesProblemsThenKeepsOneCopyAndUndoes() async throws {
        defer { home.cleanUp() }
        let manifest = "---\nname: notes\ndescription: Takes notes.\nallowed-tools: Bash Read\n---\n# Notes\n"
        let shared = home.home.appending(path: ".agents/skills/notes")
        let claude = home.home.appending(path: ".claude/skills/notes")
        for folder in [shared, claude] { try home.write(manifest, to: folder.appending(path: "SKILL.md")) }
        try home.makeSkill(at: ".claude/skills/solo", name: "solo")

        let catalog = await home.library.scan()
        let report = try await HealthAnalyzer(cache: HealthCache()).report(for: catalog, context: HealthContext())
        let plan = home.library.tidyUpPlan(report: report, catalog: catalog)
        #expect(!plan.fixes.isEmpty)
        #expect(plan.problemCount > 0)
        #expect(plan.copies.map(\.skillName) == ["notes"])
        #expect(plan.summary.contains("1 skill saved twice"))
        #expect(plan.summary.contains("to fix"))

        let outcome = await home.library.applyTidyUp(fixes: plan.fixes, copySkillIDs: Set(plan.copies.map(\.skillID)), project: nil)
        #expect(outcome.failures.isEmpty)
        #expect(outcome.fixes.applied.count == plan.fixes.count)
        #expect(Self.isLink(claude))
        let fixed = try String(contentsOf: shared.appending(path: "SKILL.md"), encoding: .utf8)
        #expect(fixed != manifest)

        let after = await home.library.scan()
        let afterReport = try await HealthAnalyzer(cache: HealthCache()).report(for: after, context: HealthContext())
        #expect(home.library.tidyUpPlan(report: afterReport, catalog: after).isEmpty)

        #expect(await home.library.undoTidyUp(outcome).isEmpty)
        #expect(!Self.isLink(claude))
        for folder in [shared, claude] {
            #expect(try String(contentsOf: folder.appending(path: "SKILL.md"), encoding: .utf8) == manifest)
        }
    }

    @Test func tidyUpSkipsCopiesThatStopMatching() async throws {
        defer { home.cleanUp() }
        try home.makeSkill(at: ".agents/skills/notes", name: "notes")
        try home.makeSkill(at: ".claude/skills/notes", name: "notes")
        let catalog = await home.library.scan()
        let report = try await HealthAnalyzer(cache: HealthCache()).report(for: catalog, context: HealthContext())
        let plan = home.library.tidyUpPlan(report: report, catalog: catalog)
        #expect(plan.fixes.isEmpty)
        #expect(plan.summary == "1 skill saved twice")
        // Someone edits one copy after the review.
        try home.write("---\nname: notes\ndescription: Test instructions\n---\nEdited\n", to: home.home.appending(path: ".claude/skills/notes/SKILL.md"))
        let outcome = await home.library.applyTidyUp(fixes: [], copySkillIDs: Set(plan.copies.map(\.skillID)), project: nil)
        #expect(outcome.copies.isEmpty)
        #expect(outcome.skippedCopies.count == 1)
        #expect(!Self.isLink(home.home.appending(path: ".claude/skills/notes")))
    }

    // MARK: Restart reminder

    @Test func findsRunningAgentsAndTheirApps() async throws {
        defer { home.cleanUp() }
        let processes = RunningAgents {
            [
                RunningProcess(path: "/Users/me/.local/share/claude/versions/2.1.0", arguments: ["claude"]),
                RunningProcess(path: "/Applications/Cursor.app/Contents/MacOS/Cursor", arguments: ["Cursor"]),
                RunningProcess(path: "/Applications/Cursor.app/Contents/Frameworks/Cursor Helper.app/Contents/MacOS/Cursor Helper", arguments: []),
                RunningProcess(path: "/Applications/Kiro.app/Contents/MacOS/Kiro", arguments: ["Kiro"]),
                RunningProcess(path: "/opt/homebrew/bin/node", arguments: ["node", "/opt/homebrew/bin/amp"]),
                RunningProcess(path: "/Applications/Visual Studio Code.app/Contents/MacOS/Electron", arguments: ["Electron"]),
            ]
        }
        // Cline isn't installed yet, so an open VS Code doesn't mean Cline is running.
        let before = await home.library.runningAgents(among: [.claude, .cursor, .kiro, .amp, .gemini, .cline], processes: processes)
        #expect(Set(before.map(\.agent)) == [.claude, .cursor, .kiro, .amp])
        try FileManager.default.createDirectory(at: home.home.appending(path: ".cline"), withIntermediateDirectories: true)
        let running = await home.library.runningAgents(among: [.claude, .cursor, .kiro, .amp, .gemini, .cline], processes: processes)
        let byAgent = Dictionary(uniqueKeysWithValues: running.map { ($0.agent, $0) })
        #expect(Set(byAgent.keys) == [.claude, .cursor, .kiro, .amp, .cline])
        #expect(byAgent[.claude]?.app == nil)
        #expect(byAgent[.cursor]?.app?.path == "/Applications/Cursor.app")
        #expect(byAgent[.kiro]?.app?.path == "/Applications/Kiro.app")
        #expect(byAgent[.cline]?.app?.path == "/Applications/Visual Studio Code.app")
        #expect(await home.library.runningAgents(among: [], processes: processes).isEmpty)
        #expect(await home.library.runningAgents(among: [.claude], processes: .none).isEmpty)

        let two = [RunningAgent(agent: .claude, name: "Claude Code", app: nil), RunningAgent(agent: .cursor, name: "Grok Build", app: nil)]
        #expect(two.restartReminder == "Claude Code and Grok Build are running. Restart them to pick up the change.")
        #expect(Array(two.prefix(1)).restartReminder == "Claude Code is running. Restart it to pick up the change.")
        #expect([RunningAgent]().restartReminder == nil)
    }
}
