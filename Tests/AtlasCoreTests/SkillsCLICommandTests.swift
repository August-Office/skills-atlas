import Testing
@testable import AtlasCore

@Suite struct SkillsCLICommandTests {
    private func github(_ command: SkillsCLICommand) -> GitHubReference? {
        if case .github(let reference) = command.source { reference } else { nil }
    }

    @Test func readsTheSkillsShInstallLine() throws {
        let command = try SkillsCLICommand("npx skills@latest add emilkowalski/skills")
        let reference = try #require(github(command))
        #expect(reference.owner == "emilkowalski" && reference.repo == "skills" && reference.ref == nil && reference.path.isEmpty)
        #expect(command.selectsAllSkills && command.agents.isEmpty && !command.global)
    }

    @Test(arguments: [
        "npx skills add emilkowalski/skills", "npx -y skills add emilkowalski/skills", "$ npx skills add emilkowalski/skills",
        "pnpm dlx skills add emilkowalski/skills", "bunx skills add emilkowalski/skills", "bun x skills add emilkowalski/skills",
        "yarn dlx skills@1.2.0 add emilkowalski/skills", "skills add emilkowalski/skills", "npx skills add github:emilkowalski/skills",
        "npx skills add https://github.com/emilkowalski/skills", "npx skills add github.com/emilkowalski/skills.git",
    ])
    func acceptsRunnersAndSourceSpellings(_ line: String) throws {
        let reference = try #require(github(try SkillsCLICommand(line)))
        #expect(reference.owner == "emilkowalski" && reference.repo == "skills")
    }

    @Test func readsSkillsAgentsAndScope() throws {
        let command = try SkillsCLICommand(
            #"npx skills add vercel-labs/agent-skills --skill frontend-design -s "Convex Best Practices" -a claude-code codex -a aider-desk -g -y"#
        )
        #expect(command.skills == ["frontend-design", "Convex Best Practices"])
        #expect(command.agents == [.claude, .codex])
        #expect(command.unknownAgents == ["aider-desk"])
        #expect(command.global && !command.selectsAllSkills)
        let equals = try SkillsCLICommand("npx skills add owner/repo --skill=one --agent=cursor")
        #expect(equals.skills == ["one"] && equals.agents == [.cursor])
        #expect(try SkillsCLICommand("npx skills add owner/repo --skill '*'").selectsAllSkills)
    }

    @Test func atSignIsASkillUnlessItIsAPin() throws {
        let skill = try SkillsCLICommand("npx skills add vercel-labs/agent-skills@web-design-guidelines")
        #expect(skill.skills == ["web-design-guidelines"] && github(skill)?.ref == nil)
        let tag = try SkillsCLICommand("npx skills add owner/repo@v1.2.3 --skill my-skill")
        #expect(github(tag)?.ref == "v1.2.3" && tag.skills == ["my-skill"])
        let sha = String(repeating: "a1", count: 20)
        #expect(github(try SkillsCLICommand("npx skills add owner/repo@\(sha)"))?.ref == sha)
        #expect(try SkillsCLICommand("npx skills add owner/repo@v2").skills == ["v2"])
        let branch = try SkillsCLICommand("npx skills add owner/repo#main@helper")
        #expect(github(branch)?.ref == "main" && branch.skills == ["helper"])
    }

    @Test func readsFoldersAndTreeLinks() throws {
        let folder = try #require(github(try SkillsCLICommand("npx skills add owner/repo/skills/helper")))
        #expect(folder.path == "skills/helper")
        let tree = try #require(github(try SkillsCLICommand(
            "npx skills add https://github.com/vercel-labs/agent-skills/tree/main/skills/web-design-guidelines"
        )))
        #expect(tree.ref == "main" && tree.path == "skills/web-design-guidelines")
    }

    @Test func passesOtherGitHostsToGit() throws {
        let gitlab = try SkillsCLICommand("npx skills add https://gitlab.com/org/repo")
        #expect(gitlab.source == .git("https://gitlab.com/org/repo"))
        #expect(try SkillsCLICommand("npx skills add git@github.com:owner/repo.git").source == .git("git@github.com:owner/repo.git"))
        #expect(try SkillsCLICommand("npx skills add gitlab:org/repo").source == .git("https://gitlab.com/org/repo"))
    }

    @Test func refusesWhatItCannotOrShouldNotRead() {
        #expect(throws: SkillsCLICommand.ParseError.shellSyntax) { try SkillsCLICommand("npx skills add owner/repo && rm -rf ~") }
        #expect(throws: SkillsCLICommand.ParseError.shellSyntax) { try SkillsCLICommand("npx skills add $(whoami)/repo") }
        #expect(throws: SkillsCLICommand.ParseError.shellSyntax) { try SkillsCLICommand("npx skills add owner/repo; echo hi") }
        #expect(throws: SkillsCLICommand.ParseError.localPath) { try SkillsCLICommand("npx skills add ./my-skills") }
        #expect(throws: SkillsCLICommand.ParseError.missingSource) { try SkillsCLICommand("npx skills add -g") }
        #expect(throws: SkillsCLICommand.ParseError.notAnAddCommand) { try SkillsCLICommand("npx skills install") }
        #expect(throws: SkillsCLICommand.ParseError.notAnAddCommand) { try SkillsCLICommand("npx create-react-app demo") }
        #expect(throws: SkillsCLICommand.ParseError.missingValue("--skill")) { try SkillsCLICommand("npx skills add owner/repo --skill") }
        #expect(throws: SkillsCLICommand.ParseError.unsupportedSource("owner/../repo")) { try SkillsCLICommand("npx skills add owner/../repo") }
    }

    @Test func recognisesCommandsButNotLinks() {
        #expect(SkillsCLICommand.looksLikeCommand("npx skills@latest add emilkowalski/skills"))
        #expect(SkillsCLICommand.looksLikeCommand("  $ skills add a/b"))
        #expect(!SkillsCLICommand.looksLikeCommand("https://github.com/emilkowalski/skills"))
        #expect(!SkillsCLICommand.looksLikeCommand("emilkowalski/skills"))
    }
}
