import Foundation
import Testing
@testable import AtlasCore

struct TOMLReaderTests {
    @Test func readsTablesKeysAndStrings() throws {
        let toml = #"""
        # comment with [plugins."fake@x"] enabled = false
        model = "gpt" # trailing comment
        notify = ["a", 'b', """
        c ] = "x"
        """]
        prompt = """
        [plugins."trap@x"]
        enabled = false
        """
        literal = '''
        enabled = true '''
        retries = 3
        ratio = 1.5e3
        when = 1979-05-27 07:32:00Z
        site."quoted.key".deep = true
        inline = { a = { b = [1, 2,], c = "}" }, "d.e" = false }

        [plugins."gmail@openai-curated"]
        enabled = true

        [ plugins . 'off@market' ]  # spaced dotted header
        enabled = false
        mcp_servers.server = { enabled = true }

        [[skills.config]]
        name = "plugin:skill"
        enabled = false

        [[skills.config]]
        path = "/tmp/a/SKILL.md"
        enabled = true
        """#
        let root = try TOMLReader.parse(toml)
        guard case .table(let plugins)? = root["plugins"] else { Issue.record("No plugins"); return }
        #expect(plugins.keys.sorted() == ["gmail@openai-curated", "off@market"])
        #expect(plugins["off@market"].flatMap { if case .table(let t) = $0 { t["enabled"] } else { nil } } == .bool(false))
        guard case .table(let site)? = root["site"], case .table(let quoted)? = site["quoted.key"] else { Issue.record("No site"); return }
        #expect(quoted["deep"] == .bool(true))
        #expect(root["prompt"] == .string("[plugins.\"trap@x\"]\nenabled = false\n"))
        #expect(root["literal"] == .string("enabled = true "))
        #expect(root["retries"] == .other && root["when"] == .other)
        guard case .table(let skills)? = root["skills"], case .array(let entries)? = skills["config"] else { Issue.record("No skills"); return }
        #expect(entries.count == 2)
    }

    @Test func handlesEscapesAndLineContinuations() throws {
        let root = try TOMLReader.parse(#"""
        a = "tab\there \"q\" \u00e9"
        b = """\
            joined \
            line"""
        c = """two quotes at end"""""
        'literal key' = 'C:\path'
        """#)
        #expect(root["a"] == .string("tab\there \"q\" é"))
        #expect(root["b"] == .string("joined line"))
        #expect(root["c"] == .string("two quotes at end\"\""))
        #expect(root["literal key"] == .string(#"C:\path"#))
    }

    @Test(arguments: [
        "a = 1\na = 2",                              // duplicate key
        "[t]\n[t]",                                  // table defined twice
        "a = { b = 1 }\n[a]",                        // inline table reopened
        "a = { b = 1 }\na.c = 2",                    // dotted key into inline table
        "a = [1]\n[[a]]",                            // static array extended
        "a.b = 1\n[a.b]",                            // value used as table
        "a = \"unterminated",
        "a = \"\"\"never closed",
        "[plugins\nenabled = true",
        "a = 1 b = 2",                               // two values on one line
        "a = yes",                                   // bare word
        "= 1",
        "a = [1, 2",
        "a = { b = 1",
        "a = \"bad \\q escape\""
    ])
    func rejectsInvalidDocuments(_ text: String) {
        #expect(throws: TOMLError.self) { try TOMLReader.parse(text) }
    }

    @Test func arraysOfTablesKeepSubtablesApart() throws {
        let root = try TOMLReader.parse("""
        [[fruit]]
        name = "apple"
        [fruit.physical]
        color = "red"
        [[fruit]]
        name = "banana"
        [fruit.physical]
        color = "yellow"
        """)
        guard case .array(let fruit)? = root["fruit"] else { Issue.record("No array"); return }
        #expect(fruit.count == 2)
    }
}

struct CodexEnabledStateTests {
    private func state(_ toml: String, _ id: String) throws -> SkillAvailability? {
        CodexConfig(root: try TOMLReader.parse(toml)).pluginState(id)
    }

    @Test func pluginTablesDecideEnabledState() throws {
        let toml = """
        [plugins."on@market"]
        enabled = true
        [plugins."off@market"]
        enabled = false
        [plugins."bare@market"]
        """
        #expect(try state(toml, "on@market") == .enabled)
        #expect(try state(toml, "off@market") == .disabled)
        #expect(try state(toml, "bare@market") == .enabled)
        // No table: Codex doesn't load it from config, but it may be a remote install.
        #expect(try state(toml, "absent@market") == nil)
        #expect(try state("", "on@market") == nil)
        #expect(try state("[plugins._default]\nenabled = true", "_default") == nil)
    }

    @Test func defaultAndFeatureSwitches() throws {
        let defaults = """
        [plugins._default]
        enabled = false
        [plugins."bare@market"]
        [plugins."on@market"]
        enabled = true
        """
        #expect(try state(defaults, "bare@market") == .disabled)
        #expect(try state(defaults, "on@market") == .enabled)
        #expect(try state("[features]\nplugins = false\n[plugins.\"on@m\"]\nenabled = true", "on@m") == .disabled)
        #expect(try state("[features]\nplugins = \"no\"\n[plugins.\"on@m\"]\nenabled = true", "on@m") == nil)
    }

    @Test func curatedPluginsNeedRemoteCatalogOff() throws {
        let toml = """
        [plugins."gmail@openai-curated"]
        enabled = true
        [plugins."figma@openai-curated"]
        enabled = false
        """
        #expect(try state(toml, "gmail@openai-curated") == nil)
        #expect(try state(toml, "figma@openai-curated") == .disabled)
        #expect(try state("[features]\nremote_plugin = false\n" + toml, "gmail@openai-curated") == .enabled)
    }

    @Test func malformedPluginEntriesGiveUnknown() throws {
        // Codex reads `[plugins]` as one map, so one bad entry voids all of them.
        let toml = """
        [plugins."on@market"]
        enabled = true
        [plugins."odd@market"]
        enabled = "yes"
        """
        #expect(try state(toml, "on@market") == nil)
        #expect(try state("plugins = 3", "on@market") == nil)
        #expect(CodexConfig(file: URL(fileURLWithPath: "/nonexistent/config.toml")) == nil)
    }

    @Test func skillRulesFollowLastMatch() throws {
        let toml = """
        [[skills.config]]
        name = "tools:alpha"
        enabled = false
        [[skills.config]]
        path = "/opt/skills/beta/SKILL.md"
        enabled = false
        [[skills.config]]
        name = "tools:beta"
        enabled = true
        [[skills.config]]
        name = "ignored"
        path = "/both/SKILL.md"
        enabled = false
        """
        let rules = try #require(CodexConfig(root: try TOMLReader.parse(toml)).skillRules())
        #expect(rules.count == 3)
        let switches = SkillSwitches.codex(namespace: "tools", rules: rules)
        let alpha = URL(fileURLWithPath: "/opt/skills/alpha/SKILL.md")
        let beta = URL(fileURLWithPath: "/opt/skills/beta/SKILL.md")
        #expect(switches.availability(.enabled, name: "alpha", file: alpha) == .disabled)
        #expect(switches.availability(.enabled, name: "beta", file: beta) == .enabled)
        #expect(switches.availability(.enabled, name: "gamma", file: alpha) == .enabled)
        #expect(switches.availability(.cached, name: "alpha", file: alpha) == .cached)
        // Without the plugin's manifest name, a name rule can't be matched.
        #expect(SkillSwitches.codex(namespace: nil, rules: rules).availability(.enabled, name: "alpha", file: alpha) == .unknown)
        #expect(try CodexConfig(root: TOMLReader.parse("[[skills.config]]\npath = \"rel/SKILL.md\"\nenabled = false")).skillRules() == nil)
        #expect(try CodexConfig(root: TOMLReader.parse("[[skills.config]]\nname = \"x\"")).skillRules() == nil)
    }

    @Test func activeVersionMatchesCodex() throws {
        let home = try TestHome()
        defer { home.cleanUp() }
        func plugin(_ versions: [String]) throws -> URL {
            let folder = home.home.appending(path: "p-\(UUID().uuidString)")
            for version in versions {
                try FileManager.default.createDirectory(at: folder.appending(path: version), withIntermediateDirectories: true)
            }
            return folder
        }
        #expect(CodexConfig.activeVersion(in: try plugin(["1.9.0", "1.10.0"])) == "1.10.0")
        #expect(CodexConfig.activeVersion(in: try plugin(["2.0.0", "local"])) == "local")
        #expect(CodexConfig.activeVersion(in: try plugin(["1.0.0-beta.2", "1.0.0-beta.10", "1.0.0-alpha"])) == "1.0.0-beta.10")
        #expect(CodexConfig.activeVersion(in: try plugin(["1.0.0-rc.1", "1.0.0"])) == "1.0.0")
        #expect(CodexConfig.activeVersion(in: try plugin(["26.1120.41243", "latest"])) == "latest")
        #expect(CodexConfig.activeVersion(in: try plugin(["abc", "abd"])) == "abd")
        #expect(CodexConfig.activeVersion(in: try plugin(["1.0.0+a", "1.0.0+b"])) == nil)
        #expect(CodexConfig.activeVersion(in: try plugin([])) == nil)
        // A link isn't a directory to Codex, so it never becomes the active version.
        let linked = try plugin(["1.0.0"])
        try FileManager.default.createSymbolicLink(at: linked.appending(path: "9.0.0"), withDestinationURL: linked.appending(path: "1.0.0"))
        #expect(CodexConfig.activeVersion(in: linked) == "1.0.0")
    }

    @Test func scanMarksOnlyTheActiveCachedVersion() async throws {
        let home = try TestHome()
        defer { home.cleanUp() }
        let base = ".codex/plugins/cache/market"
        for (plugin, version) in [("tools", "1.0.0"), ("tools", "2.0.0"), ("off", "1.0.0"), ("unlisted", "1.0.0")] {
            try home.writeJSON(["name": plugin, "version": version], to: "\(base)/\(plugin)/\(version)/.codex-plugin/plugin.json")
            try home.makeSkill(at: "\(base)/\(plugin)/\(version)/skills/\(plugin)-skill", name: "\(plugin)-skill")
        }
        try home.makeSkill(at: "\(base)/tools/2.0.0/skills/quiet", name: "quiet")
        try home.write("""
        [plugins."tools@market"]
        enabled = true
        [plugins."off@market"]
        enabled = false
        [[skills.config]]
        name = "tools:quiet"
        enabled = false
        """, to: home.home.appending(path: ".codex/config.toml"))
        let catalog = await home.library.scan(includePluginCache: true)
        func states(_ name: String) -> [String: SkillAvailability] {
            let locations = catalog.skills.filter { $0.manifest.name == name }.flatMap(\.locations)
            return Dictionary(uniqueKeysWithValues: locations.map { ($0.folder.deletingLastPathComponent().deletingLastPathComponent().lastPathComponent, $0.availability) })
        }
        #expect(states("tools-skill") == ["1.0.0": .cached, "2.0.0": .enabled])
        #expect(states("quiet") == ["2.0.0": .disabled])
        #expect(states("off-skill") == ["1.0.0": .disabled])
        #expect(states("unlisted-skill") == ["1.0.0": .cached])

        try home.write("[plugins.\"tools@market\"]\nenabled = true\n[plugins.\"tools@market\"]\n", to: home.home.appending(path: ".codex/config.toml"))
        let broken = await home.library.scan(includePluginCache: true)
        #expect(broken.skills.flatMap(\.locations).allSatisfy { $0.availability == .cached })
    }

    /// Reads this Mac's Codex config and prints only counts. Opt in with `ATLAS_CODEX_REAL=1`.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["ATLAS_CODEX_REAL"] == "1"))
    func realConfigParses() throws {
        let file = FileManager.default.homeDirectoryForCurrentUser.appending(path: ".codex/config.toml")
        let config = try #require(CodexConfig(file: file))
        guard case .table(let plugins)? = config.root["plugins"] else { Issue.record("No plugins table"); return }
        let states = plugins.keys.map { config.pluginState($0) }
        print("CODEX plugins=\(plugins.count) enabled=\(states.filter { $0 == .enabled }.count) disabled=\(states.filter { $0 == .disabled }.count) unknown=\(states.filter { $0 == nil }.count) skillRules=\(config.skillRules()?.count ?? -1)")
    }
}

struct GeminiEnabledStateTests {
    private let project = "/Users/me/code/app"

    @Test func overridesFollowGeminiGlobRules() {
        let enablement = GeminiEnablement(overrides: [
            "user-off": ["!/Users/me/*"],
            "workspace-off": ["!/Users/me/code/app/*"],
            "exact": ["!/Users/me/code/"],
            "reenabled": ["!/Users/me/*", "/Users/me/code/app/*"],
            "last-wins": ["/Users/me/code/app/*", "!/Users/me/*"],
            "dots": ["!/Users/me/co.e/*"]
        ])
        #expect(enablement.isEnabled("absent", in: project) == true)
        #expect(enablement.isEnabled("user-off", in: project) == false)
        #expect(enablement.isEnabled("user-off", in: "/Users/me") == false)
        #expect(enablement.isEnabled("user-off", in: "/Users/meow") == true)
        #expect(enablement.isEnabled("user-off", in: "/tmp") == true)
        #expect(enablement.isEnabled("workspace-off", in: project) == false)
        #expect(enablement.isEnabled("workspace-off", in: project + "/sub") == false)
        #expect(enablement.isEnabled("workspace-off", in: "/Users/me") == true)
        // Without a trailing `*`, a rule matches only that folder.
        #expect(enablement.isEnabled("exact", in: "/Users/me/code") == false)
        #expect(enablement.isEnabled("exact", in: project) == true)
        #expect(enablement.isEnabled("reenabled", in: project) == true)
        #expect(enablement.isEnabled("reenabled", in: "/Users/me") == false)
        #expect(enablement.isEnabled("last-wins", in: project) == false)
        // `.` is literal, not a regex wildcard.
        #expect(enablement.isEnabled("dots", in: "/Users/me/code/app") == true)
    }

    @Test func readsFileAndRejectsBadSchema() throws {
        let home = try TestHome()
        defer { home.cleanUp() }
        let file = home.home.appending(path: "extension-enablement.json")
        #expect(GeminiEnablement(file: file)?.overrides == [:])
        try home.writeJSON(["ext": ["overrides": ["!/a/*"]]], to: "extension-enablement.json")
        #expect(GeminiEnablement(file: file)?.isEnabled("ext", in: "/a/b") == false)
        for bad in ["{", #"{"ext": {"overrides": "!/a/*"}}"#, #"{"ext": {"overrides": [1]}}"#, #"{"ext": {}}"#, "[]"] {
            try home.write(bad, to: file)
            #expect(GeminiEnablement(file: file) == nil, "\(bad)")
        }
    }

    @Test func settingsCanHideOrObscureExtensionSkills() throws {
        let home = try TestHome()
        defer { home.cleanUp() }
        let user = home.home.appending(path: "user.json")
        let workspace = home.home.appending(path: "workspace.json")
        func verdict(_ userText: String?, _ workspaceText: String? = nil) throws -> GeminiSettings.Verdict {
            try? FileManager.default.removeItem(at: user)
            try? FileManager.default.removeItem(at: workspace)
            if let userText { try home.write(userText, to: user) }
            if let workspaceText { try home.write(workspaceText, to: workspace) }
            return GeminiSettings.verdict(files: [user, workspace])
        }
        #expect(try verdict(nil) == .allowed(disabledSkills: []))
        #expect(try verdict("// comment\n{\"skills\": {\"disabled\": [\"Alpha\"]},}") == .allowed(disabledSkills: ["alpha"]))
        #expect(try verdict(#"{"skills": {"enabled": false}}"#) == .disabled)
        #expect(try verdict(#"{"skills": {"enabled": false}}"#, #"{"skills": {"enabled": true}}"#) == .unknown)
        #expect(try verdict(#"{"admin": {"extensions": {"enabled": false}}}"#) == .disabled)
        #expect(try verdict(#"{"security": {"allowedExtensions": ["github"]}}"#) == .unknown)
        #expect(try verdict(#"{"security": {"allowedExtensions": [], "blockGitExtensions": false}}"#) == .allowed(disabledSkills: []))
        #expect(try verdict(#"{"security": {"blockGitExtensions": true}}"#) == .unknown)
        #expect(try verdict("{ not json") == .unknown)
    }

    private func makeExtension(_ home: TestHome, folder: String, name: String, skill: String) throws {
        try home.writeJSON(["name": name, "version": "1.0.0"], to: ".gemini/extensions/\(folder)/gemini-extension.json")
        try home.makeSkill(at: ".gemini/extensions/\(folder)/skills/\(skill)", name: skill)
    }

    @Test func scanFindsExtensionSkillsWithTheirState() async throws {
        let home = try TestHome()
        defer { home.cleanUp() }
        let project = home.home.appending(path: "work/app")
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        try makeExtension(home, folder: "on", name: "on-ext", skill: "alpha")
        try makeExtension(home, folder: "off-dir", name: "off-ext", skill: "beta")
        try makeExtension(home, folder: "here", name: "workspace-ext", skill: "gamma")
        try makeExtension(home, folder: "on2", name: "named-ext", skill: "delta")
        try home.makeSkill(at: ".gemini/extensions/broken/skills/epsilon", name: "epsilon") // no manifest
        try home.makeSkill(at: ".gemini/extensions/x.lock/skills/zeta", name: "zeta")
        // Overrides are keyed by the manifest name, not the folder name.
        try home.writeJSON([
            "off-ext": ["overrides": ["!\(home.home.path)/*"]],
            "off-dir": ["overrides": ["!\(home.home.path)/*"]],
            "workspace-ext": ["overrides": ["!\(project.path)/*"]]
        ], to: ".gemini/extensions/extension-enablement.json")
        try home.writeJSON(["skills": ["disabled": ["DELTA"]]], to: ".gemini/settings.json")

        func states(_ catalog: Catalog) -> [String: SkillAvailability] {
            Dictionary(uniqueKeysWithValues: catalog.skills.flatMap(\.locations).filter { $0.agents == [.gemini] && $0.scope == .plugin }
                .map { ($0.manifest.name, $0.availability) })
        }
        let personal = await home.library.scan()
        #expect(states(personal) == ["alpha": .enabled, "beta": .disabled, "gamma": .enabled, "delta": .disabled])
        let inProject = await home.library.scan(project: project)
        #expect(states(inProject) == ["alpha": .enabled, "beta": .disabled, "gamma": .disabled, "delta": .disabled])
        #expect(personal.skills.first { $0.manifest.name == "alpha" }?.locations.first?.provenance == "plugin:on-ext")

        try home.write("{ broken", to: home.home.appending(path: ".gemini/extensions/extension-enablement.json"))
        let malformed = await home.library.scan()
        #expect(Set(states(malformed).values) == [.unknown])
    }

    @Test func linkedExtensionsReadSkillsFromTheirSource() async throws {
        let home = try TestHome()
        defer { home.cleanUp() }
        let source = home.home.appending(path: "dev/my-ext")
        try home.writeJSON(["name": "linked-ext", "version": "1.0.0"], to: "dev/my-ext/gemini-extension.json")
        try home.makeSkill(at: "dev/my-ext/skills/linked-skill", name: "linked-skill")
        try home.writeJSON(["type": "link", "source": source.path], to: ".gemini/extensions/linked-ext/.gemini-extension-install.json")
        let catalog = await home.library.scan()
        let location = try #require(catalog.skills.first { $0.manifest.name == "linked-skill" }?.locations.first)
        #expect(location.agents == [.gemini] && location.availability == .enabled)
        #expect(location.folder.path.hasPrefix(source.path))
    }
}
