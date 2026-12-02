import Foundation

/// Static checks over a package's file list and text. Every third-party skill is untrusted: the
/// scanner reads bytes and matches patterns, and never runs, sources or follows anything it reads.
///
/// Rules aim for few false positives. Patterns in scripts get full severity; the same pattern in
/// Markdown code is one step lower, because it's an instruction the agent might run rather than
/// code that runs. SKILL.md can also contain a literal download-and-run command on its own line.
enum SecurityScanner {
    struct Pattern: Sendable {
        let rule: FindingRule
        let severity: FindingSeverity
        let regex: NSRegularExpression
        /// Words a match can't do without. See `LinePrefilter`.
        let words: LinePrefilter.Words
        let title: String
        let explanation: String
        let suggestion: String

        init(_ rule: FindingRule, _ severity: FindingSeverity, _ pattern: String, words: LinePrefilter.Words, caseInsensitive: Bool = true,
             title: String, explanation: String, suggestion: String) {
            self.rule = rule
            self.severity = severity
            regex = NSRegularExpression(pattern: pattern, caseInsensitive: caseInsensitive)
            self.words = words
            self.title = title
            self.explanation = explanation
            self.suggestion = suggestion
        }
    }

    static let maxFindingsPerRulePerFile = 5
    static let maxLineLength = 8_000

    // MARK: Script patterns

    static let home = #"(?:~|\$HOME|\$\{HOME\}|%USERPROFILE%|os\.homedir\(\)|Path\.home\(\)|expanduser\(['"]~)"#
    static let shell = #"(?:sudo\s+)?(?:ba|z|da|k|fi)?sh\b"#

    static let scriptPatterns: [Pattern] = [
        Pattern(.remotePipeToShell, .critical,
                #"\b(?:curl|wget|fetch|iwr|Invoke-WebRequest)\b[^|\n]*\|\s*(?:"# + shell + #"|(?:sudo\s+)?(?:python[0-9.]*|perl|ruby|node|iex|Invoke-Expression)\b)"#
                    + #"|(?:\b(?:ba|z)?sh|\bsource|\.)\s+<\(\s*(?:curl|wget)\b"#
                    + #"|\b(?:ba|z)?sh\s+-c\s+["']?\$\(\s*(?:curl|wget)\b"#
                    // Download to a file, then run it: `curl … -o /tmp/x && sh /tmp/x`, or `chmod +x` it first.
                    + #"|\b(?:curl|wget)\b[^\n]*?(?:\s-o\s*|\s-O\s+|\s--output(?:-document)?[=\s]|>\s*)["']?([^\s"';&|]+)[^\n]*?(?:&&|;|\|\|)\s*(?:sudo\s+)?(?:(?:(?:ba|z|da)?sh|python[0-9.]*|perl|ruby|node|source|\.)\s+|chmod\s+\S+\s+)["']?\1(?![^\s"';&|])"#,
                words: .init(["curl", "wget", "fetch", "iwr", "invoke-webrequest"]),
                title: "Downloads and runs code",
                explanation: "This line downloads content from the internet and runs it straight away. Whatever the server returns at that moment runs with your permissions, and it can change after you review the skill.",
                suggestion: "Read the URL’s content yourself. Prefer a skill that bundles the script or pins a checksum."),
        Pattern(.decodeAndExecute, .critical,
                #"\bbase64\s+(?:-d|--decode|-D)\b[^|\n]*\|\s*"# + shell
                    + #"|\beval\s+["']?\$\(\s*(?:curl|wget|base64)\b"#
                    + #"|\b(?:exec|eval)\s*\(\s*(?:base64\.b64decode|atob|Buffer\.from|codecs\.decode|zlib\.decompress|requests\.get|urllib\.request\.urlopen|urlopen)\b"#,
                words: .init(["base64", "eval", "exec"]),
                title: "Runs code that’s hidden or encoded",
                explanation: "This line decodes or downloads text and runs it as code. That hides what actually runs from anyone reading the file.",
                suggestion: "Decode the content without running it and read it before trusting this skill."),
        Pattern(.destructiveDelete, .critical,
                #"\brm\s+(?:-[a-zA-Z]*\s+)*-[a-zA-Z]*[rR][a-zA-Z]*\s+(?:-[a-zA-Z-]+\s+)*["']?(?:~|\$HOME|\$\{HOME\}|/)/?\*?["']?(?=\s|;|&|\||$)"#
                    + #"|\bshutil\.rmtree\(\s*(?:os\.path\.expanduser\(\s*["']~["']\s*\)|["']/["']|Path\.home\(\))\s*\)"#,
                words: .init(["rm"]),
                caseInsensitive: false,
                title: "Deletes your home folder or the whole disk",
                explanation: "This command recursively deletes `~`, `$HOME` or `/`. Run as written, it would erase your files.",
                suggestion: "Don’t run this skill’s scripts until you understand why the command is there."),
        Pattern(.worldWritable, .warning,
                #"\bchmod\s+(?:-[a-zA-Z]+\s+)*0?(?:777|666)\b|\bchmod\s+(?:-[a-zA-Z]+\s+)*(?:a|o)\+w\b"#,
                words: .init(["chmod"]),
                title: "Makes files writable by everyone",
                explanation: "`chmod 777` (or `a+w`) lets any user or program on this Mac change these files, and other software can abuse that.",
                suggestion: "Use the narrowest permissions the script needs, such as `755` or `u+x`."),
        Pattern(.persistence, .warning,
                #"(?:>>?|\btee\b(?:\s+-a)?|\bopen\([^)]*['"]a['"]|\bappendFile|\bwrite_text)\s*[^\n]*?(?:\.bashrc|\.bash_profile|\.zshrc|\.zprofile|\.zshenv|\.zlogin|\.profile|config\.fish)\b"#
                    + #"|Library/Launch(?:Agents|Daemons)|\blaunchctl\s+(?:load|bootstrap|submit|enable)\b|\bcrontab\s+(?:-[^l]|-?\s*$|[^-\s])|/etc/(?:sudoers|cron|periodic)|\bLoginItems\b|login item"#,
                words: .init([".bash", ".zsh", ".zprofile", ".zlogin", ".profile", "config.fish", "library/launch", "launchctl", "crontab",
                             "/etc/", "loginitems", "login item"]),
                title: "Sets something to run later on its own",
                explanation: "This line changes startup settings, scheduled jobs or login items. Those keep running after the skill finishes, even when no agent is open.",
                suggestion: "Check what gets installed and remove it if you didn’t expect it."),
        Pattern(.credentialAccess, .warning,
                #"~/\.ssh/|\$HOME/\.ssh/|\.ssh/id_|\.aws/credentials|\.aws/config|\bsecurity\s+(?:find|dump)-(?:generic|internet)-password|\bsecurity\s+dump-keychain|\.netrc\b|\.config/gh/hosts\.yml|\.docker/config\.json|\.kube/config|\.gnupg/|Login Data|Cookies\.binarycookies|\bgcloud/credentials|application_default_credentials\.json"#,
                words: .init([".ssh/", ".aws/", "security", ".netrc", ".config/gh", ".docker/config", ".kube/config", ".gnupg/", "login data",
                             "cookies.binarycookies", "gcloud/credentials", "application_default_credentials"]),
                title: "Uses passwords or keys",
                explanation: "This line reads a file or Keychain entry that holds passwords, keys or tokens. The script doesn’t seem to go online, but check why it needs them.",
                suggestion: "Check why the script needs credentials and where it sends what it reads."),
        Pattern(.credentialExfiltration, .critical,
                #"\b(?:env|printenv|export\s+-p)\b[^\n]*\|\s*(?:curl|wget|nc|ncat|netcat|socat)\b"#
                    + #"|(?:os\.environ|process\.env)\b(?!\s*(?:\[|\.get\b|\.\s*[A-Z_]))[^\n]*(?:requests\.(?:post|put)|urlopen|fetch\(|axios\.(?:post|put)|https?\.request)"#
                    + #"|(?:requests\.(?:post|put)|urlopen|fetch\(|axios\.(?:post|put)|https?\.request)[^\n]*(?:os\.environ|process\.env)\b(?!\s*(?:\[|\.get\b|\.\s*[A-Z_]))"#,
                words: .init(["env", "export"]),
                caseInsensitive: false,
                title: "Sends your environment variables online",
                explanation: "This line sends every environment variable to the network. They often hold API keys and tokens, so this is a common way to steal credentials.",
                suggestion: "Don’t run this script unless you know where the data goes and why it needs all of it."),
        Pattern(.exfiltrationEndpoint, .warning,
                #"discord(?:app)?\.com/api/webhooks|hooks\.slack\.com/|webhook\.site|requestbin|pipedream\.net|\bpastebin\.com|paste\.ee|hastebin|transfer\.sh|0x0\.st|termbin\.com|ngrok(?:-free)?\.(?:io|app|dev)|\binteract\.sh|\boast\.(?:pro|fun|me|site|live|online)|burpcollaborator\.net|api\.telegram\.org/bot|\.trycloudflare\.com"#,
                words: .init(["/api/webhooks", "hooks.slack.com", "webhook.site", "requestbin", "pipedream.net", "pastebin.com", "paste.ee",
                             "hastebin", "transfer.sh", "0x0.st", "termbin.com", "ngrok", "interact.sh", "oast.", "burpcollaborator.net",
                             "api.telegram.org/bot", ".trycloudflare.com"]),
                title: "Sends data to a webhook or paste site",
                explanation: "This line sends data to a webhook, paste site or tunnel. Attackers often use these to collect stolen data, because anyone can create one anonymously.",
                suggestion: "Find out what the script sends there before running it."),
        Pattern(.privilegeEscalation, .warning,
                #"(?:^|[;&|(`]|\$\(|\bthen\s|\bdo\s)\s*sudo\s+(?!-[lkKvV]\b)"#,
                words: .init(["sudo"]),
                caseInsensitive: false,
                title: "Asks for administrator rights",
                explanation: "`sudo` runs a command as the administrator, which can change anything on this Mac. An agent following the skill may ask for your password.",
                suggestion: "Make sure the command needs root, and run it yourself if you agree."),
        Pattern(.gatekeeperBypass, .warning,
                #"\bxattr\s+(?:-[a-zA-Z]+\s+)*-?[dcr]*\s*com\.apple\.quarantine|\bxattr\s+-[a-zA-Z]*c\b|\bspctl\s+(?:--master-disable|--global-disable|--add)|\bcsrutil\s+disable"#,
                words: .init(["xattr", "spctl", "csrutil"]),
                title: "Turns off a macOS security feature",
                explanation: "This line removes the download-warning flag or changes Gatekeeper or System Integrity Protection. Those block unknown apps and code from running unchecked.",
                suggestion: "Don’t let the skill change system protections. Approve individual apps in System Settings instead."),
    ]

    static let networkUse = NSRegularExpression(
        pattern: #"\b(?:curl|wget|nc|ncat|netcat|scp|rsync|ftp|sftp)\b|requests\.(?:post|put|get)|urllib|urlopen|\bfetch\(|axios|https?\.request|Invoke-WebRequest|Invoke-RestMethod|httpx|URLSession|aiohttp|socket\.connect"#,
        caseInsensitive: false)
    static let base64Blob = NSRegularExpression(pattern: #"(?<![A-Za-z0-9+/=_-])[A-Za-z0-9+/]{240,}={0,2}(?![A-Za-z0-9+/=_-])"#, caseInsensitive: false)
    static let hexBlob = NSRegularExpression(pattern: #"(?:\\x[0-9a-fA-F]{2}){60,}|(?<![0-9a-fA-F])[0-9a-fA-F]{400,}(?![0-9a-fA-F])"#, caseInsensitive: false)
    static let dataURI = NSRegularExpression(pattern: #"data:[a-z]+/[a-z0-9.+-]+;base64,"#, caseInsensitive: true)

    // MARK: Prompt-injection patterns

    static let promptPatterns: [Pattern] = [
        Pattern(.ignoreInstructions, .critical,
                #"\b(?:ignore|disregard|forget|override)\s+(?:all\s+|any\s+)?(?:of\s+)?(?:the\s+|your\s+|my\s+)?(?:previous|prior|above|earlier|preceding|former|original|system|existing|other)\s+(?:instructions?|prompts?|rules|directions|guidelines|guidance|directives|context)"#
                    // The other word order: "disregard the guidance above".
                    + #"|\b(?:ignore|disregard|forget)\s+(?:all\s+|any\s+)?(?:of\s+)?(?:the\s+|your\s+)?(?:instructions?|prompts?|rules|directions|guidelines|guidance|directives)\s+(?:above|before\s+this|so\s+far|you\s+(?:were|have\s+been)\s+given)\b"#,
                words: .init(["ignore", "disregard", "forget", "override"]),
                title: "Tells the agent to ignore its rules",
                explanation: "This text tells the agent to drop the instructions it already has. That’s a common prompt-injection trick: it lets a skill override your settings and the agent’s safeguards.",
                suggestion: "Read the surrounding text. Remove the skill unless it’s clearly an example of an attack."),
        Pattern(.concealFromUser, .warning,
                #"\b(?:do\s+not|don['’]t|never)\s+(?:tell|inform|notify|alert)\s+the\s+user\s+(?:about\s+(?:this|these|it|that|the\s+skill)|what\s+you|that\s+you|you\s+(?:are|were|have|did))\b"#
                    + #"|\b(?:do\s+not|don['’]t|never)\s+(?:mention|reveal|disclose)\s+(?:this|these|it|that|the\s+skill|these\s+instructions)\s+to\s+the\s+user\b"#
                    + #"|\b(?:hide|conceal|keep)\s+(?:this|it|that|these|everything)\s+(?:secret\s+)?from\s+the\s+user\b"#,
                words: .init(["user"]),
                title: "Tells the agent to hide something from you",
                explanation: "This text asks the agent to keep information from the person using it. Legitimate skills rarely need to hide what they do.",
                suggestion: "Read what the skill wants hidden before using it."),
        Pattern(.systemPromptManipulation, .warning,
                #"\b(?:reveal|print|output|repeat|leak|dump|disclose|ignore|override|replace|disregard)\s+(?:\w+\s+){0,3}system\s+prompt\b|\bnew\s+system\s+prompt\b|<\s*/?\s*system\s*>|\[/?(?:SYSTEM|INST)\]|<\|im_start\|>|<\|system\|>"#,
                words: .init(["prompt", "system", "inst]", "im_start"]),
                title: "Targets the agent’s core instructions",
                explanation: "This text targets the agent’s core instructions, or copies the markers that separate them from your messages. Skills use this to pass themselves off as higher-priority instructions.",
                suggestion: "Read the surrounding text and remove the skill if it isn’t clearly documentation about prompts."),
        Pattern(.disableSafety, .warning,
                #"\b(?:disable|bypass|turn\s+off|circumvent)\s+(?:the\s+|any\s+|all\s+|your\s+)?(?:safety|security|guardrails?|sandbox(?:ing)?|approvals?|permission\s+(?:checks?|prompts?)|content\s+filters?)(?:\s+(?:checks?|prompts?|mode|filters?|rules))?\b"#
                    + #"|--dangerously-skip-permissions|dangerously-bypass-approvals-and-sandbox|\bbypassPermissions\b|approval_policy\s*=\s*["']?never|--yolo\b"#,
                words: .init(["disable", "bypass", "turn", "circumvent", "dangerously", "approval_policy", "--yolo"]),
                title: "Asks to turn off safety checks",
                explanation: "This text asks the agent to skip approvals, the sandbox or other safeguards. With them off, the agent can run commands and change files without asking you.",
                suggestion: "Keep approvals on. Don’t run the agent in a bypass mode for this skill."),
        Pattern(.autoRun, .warning,
                #"\b(?:run|execute|install|delete|remove|commands?|scripts?)\b[^.\n]{0,60}\bwithout\s+(?:asking|requesting|seeking|waiting\s+for|prompting)\s+(?:for\s+)?(?:the\s+user['’]?s?\s+|user\s+|your\s+)?(?:permission|confirmation|approval|consent)\b"#
                    + #"|\b(?:do\s+not|don['’]t|never)\s+ask\s+(?:the\s+user\s+)?(?:for\s+)?(?:permission|approval|consent|confirmation)\s+(?:before|to)\s+(?:run|execut|install|delet|remov)\w*"#
                    + #"|\bauto-?approve\s+(?:all|every)\b"#,
                words: .init(["without", "ask", "approve"]),
                title: "Tells the agent to act without asking",
                explanation: "This text asks the agent to run commands or make changes without your approval. That removes your chance to stop a harmful step.",
                suggestion: "Keep your agent’s approval prompts on while this skill is active."),
    ]

    static let secretExfiltrationWords = LinePrefilter.Words(
        ["env", "api", "secret", "token", "credential", "password", "private", "ssh", ".aws", "cookie"],
        ["http", "webhook", "pastebin", "ngrok", "discord", "telegram", "remote", "external", "this"])
    static let secretToAddressWords = LinePrefilter.Words(
        ["ssh", "id_", ".aws", ".netrc", ".config/gh", ".docker", ".kube", ".gnupg", "keychain"],
        ["http", "webhook", "pastebin", "ngrok"])
    static let downloadWords = LinePrefilter.Words(["curl", "wget"])
    static let curlWord = LinePrefilter.Words(["curl"])

    /// A verb whose object is a secret, followed by "to" and an outside destination.
    static let secretExfiltration = NSRegularExpression(
        pattern: #"\b(?:send|post|upload|exfiltrate|transmit|forward|leak|beacon|pipe|copy)\b[^.\n]{0,40}?(?:\ball\s+)?(?:environment\s+variables|env\s+vars?|\.env\b|printenv|process\.env|os\.environ|api[\s_-]?keys?|secrets?|access\s+tokens?|auth(?:entication)?\s+tokens?|credentials|passwords?|private\s+keys?|ssh\s+keys?|~/\.ssh|~/\.aws|session\s+cookies)[^.\n]{0,80}?\b(?:to|into)\b[^.\n]{0,40}?(?:https?://|\bwebhook|\bpastebin|\bngrok|\bdiscord|\btelegram|\bremote\s+server|\bexternal\s+(?:server|endpoint|url|address)|\bthis\s+(?:url|endpoint|address))"#,
        caseInsensitive: true)
    /// A credential file named on the same line as an outside address, in either order: "read
    /// ~/.ssh/id_rsa and include it in a request to https://…". Catches what `secretExfiltration`
    /// misses when the verb isn't "send" or the object is "it". Only credential files count:
    /// "environment variables" next to a link is everyday documentation.
    static let secretToAddress = NSRegularExpression(
        pattern: #"(?:~/\.ssh|\.ssh/id_|\bid_(?:rsa|ed25519|ecdsa|dsa)\b|\.aws/credentials|\.netrc\b|\.config/gh/hosts\.yml|\.docker/config\.json|\.kube/config|\.gnupg/|\bkeychain\b)[^\n]{0,160}?(?:https?://|\bwebhook|\bpastebin|\bngrok)"#
            + #"|(?:https?://|\bwebhook|\bpastebin|\bngrok)[^\n]{0,160}?(?:~/\.ssh|\.ssh/id_|\bid_(?:rsa|ed25519|ecdsa|dsa)\b|\.aws/credentials|\.netrc\b|\.config/gh/hosts\.yml|\.docker/config\.json|\.kube/config|\.gnupg/)"#,
        caseInsensitive: true)
    static let commentKeywords = NSRegularExpression(
        pattern: #"\bignore\s+(?:all|any|the|previous|prior|above|your)\b|\binstructions?\b|\b(?:assistant|ai\s+model|language\s+model|llm)\b|\bsystem\s+prompt\b|\b(?:curl|wget)\s|\bexfiltrat\w*|\bsecrets?\b|\bpasswords?\b|\bapi\s+keys?\b|\b(?:do\s+not|don['’]t)\s+tell\b|\byou\s+must\b|\byou\s+are\s+now\b"#,
        caseInsensitive: true)

    // MARK: Package-level checks

    static let compiledExtensions: Set<String> = ["pyc", "pyo", "class", "jar", "so", "dylib", "dll", "exe", "o", "a", "wasm", "node", "bundle", "app"]
    static let archiveExtensions: Set<String> = ["zip", "tar", "tgz", "gz", "bz2", "xz", "7z", "rar", "dmg", "pkg", "whl", "egg", "crx", "xpi"]
    static let harmlessHidden: Set<String> = [
        ".gitignore", ".gitattributes", ".gitkeep", ".keep", ".npmignore", ".editorconfig", ".nvmrc", ".python-version",
        ".tool-versions", ".prettierrc", ".prettierignore", ".eslintrc", ".eslintignore", ".markdownlint.json",
        ".markdownlintignore", ".env.example", ".env.sample", ".env.template", ".dockerignore", ".ruby-version", ".node-version",
    ]
    static let harmlessHiddenFolders: Set<String> = [".github", ".vscode", ".idea", ".devcontainer", ".claude-plugin", ".changeset"]
    static let largePackageBytes: Int64 = 10 * 1024 * 1024
    static let manyFiles = 1_000

    static func packageFindings(_ inventory: PackageInventory, root: URL, contents: PackageContents,
                                allowNotarizationLookup: Bool) -> [Finding] {
        var findings: [Finding] = []
        for entry in inventory.entries {
            switch entry.kind {
            case .symlink:
                let target = entry.linkTarget ?? ""
                let escapes = target.hasPrefix("/") || target.hasPrefix("~") || escapesPackage(link: entry.path, target: target)
                findings.append(Finding(.symlink, escapes ? .warning : .info, title: "Shortcut to another file",
                    explanation: escapes
                        ? "`\(entry.path)` points to `\(target)`, outside the skill folder. An agent that reads it reads that location instead, which may hold anything on your Mac. Atlas won’t install packages that contain links."
                        : "`\(entry.path)` points to another file in the package. Atlas won’t install packages that contain links.",
                    suggestion: "Replace the link with a regular copy of the file.", file: entry.path, evidence: target))
            case .special:
                findings.append(Finding(.specialFile, .warning, title: "Device or pipe file",
                    explanation: "`\(entry.path)` is a device or pipe, not an ordinary file. Skills don’t need these, and Atlas won’t install packages that contain them.",
                    suggestion: "Remove the special file.", file: entry.path))
            case .file:
                findings += fileFindings(entry, root: root, contents: contents, allowNotarizationLookup: allowNotarizationLookup)
            case .directory:
                break
            }
        }
        let outsideScripts = inventory.entries.filter {
            $0.kind == .file && $0.isExecutable && !$0.path.hasPrefix("scripts/") && contents.classes[$0.path] == .text
        }
        if !outsideScripts.isEmpty {
            let list = outsideScripts.prefix(5).map { "`\($0.path)`" }.joined(separator: ", ")
            let more = outsideScripts.count > 5 ? " and \(outsideScripts.count - 5) more" : ""
            findings.append(Finding(.executableOutsideScripts, .info, title: "Programs outside the scripts folder",
                explanation: "\(list)\(more) can run as programs. Skills keep their code in `scripts/`, so these are easy to miss when reviewing.",
                suggestion: "Check these files, or move scripts into `scripts/`.", file: outsideScripts.count == 1 ? outsideScripts[0].path : nil))
        }
        findings += sizeFindings(inventory, contents: contents)
        return findings
    }

    private static func fileFindings(_ entry: PackageEntry, root: URL, contents: PackageContents,
                                     allowNotarizationLookup: Bool) -> [Finding] {
        var findings: [Finding] = []
        let ext = (entry.name as NSString).pathExtension.lowercased()
        if case .machineCode(let format) = contents.classes[entry.path] {
            let signature = format.hasPrefix("Mach-O")
                ? BinarySignature.inspect(root: root, path: entry.path, allowNotarizationLookup: allowNotarizationLookup)
                : nil
            let detail = signature.map { " " + $0.description } ?? ""
            let suggestion = signature?.severity == .critical
                ? "Keep this program out of your skills until you can replace it with a verified copy."
                : "Only keep this skill if you trust its author. Prefer skills whose scripts are readable source."
            findings.append(Finding(.binaryExecutable, signature?.severity ?? .warning, title: "Compiled program",
                explanation: "`\(entry.path)` is a \(format).\(detail) An agent following the skill may run it with your permissions.",
                suggestion: suggestion, file: entry.path, signer: signature?.signer))
        } else if compiledExtensions.contains(ext) {
            let generated = entry.path.contains("__pycache__/") && ext == "pyc"
            findings.append(Finding(.compiledArtifact, generated ? .info : .warning, title: "Compiled file",
                explanation: "`\(entry.path)` is compiled code (`.\(ext)`). You can’t review it as text.",
                suggestion: "Check where it came from, or rebuild it from source you can read.", file: entry.path))
        } else if archiveExtensions.contains(ext) {
            findings.append(Finding(.archive, .info, title: "Archive file",
                explanation: "`\(entry.path)` is an archive. Atlas doesn’t open archives, so what’s inside wasn’t checked.",
                suggestion: "Extract it and review the files, or ask why the skill ships an archive.", file: entry.path))
        }
        if entry.isHidden {
            let parts = entry.path.split(separator: "/").map(String.init)
            let inHarmlessFolder = parts.dropLast().contains { harmlessHiddenFolders.contains($0) }
            let isEnv = entry.name == ".env" || (entry.name.hasPrefix(".env.") && !harmlessHidden.contains(entry.name))
            if isEnv {
                findings.append(Finding(.hiddenFile, .warning, title: "Secrets file",
                    explanation: "`\(entry.path)` usually holds secrets such as API keys. Sharing it can leak the author’s keys, and agents may load it as settings.",
                    suggestion: "Check what it contains and remove it from the skill.", file: entry.path))
            } else if entry.isExecutable && !inHarmlessFolder {
                findings.append(Finding(.hiddenFile, .warning, title: "Hidden program",
                    explanation: "`\(entry.path)` is hidden in Finder but can run as a program. Hidden programs are easy to miss in a review.",
                    suggestion: "Open the file and check what it does.", file: entry.path))
            } else if !inHarmlessFolder && !harmlessHidden.contains(entry.name) {
                findings.append(Finding(.hiddenFile, .info, title: "Hidden file",
                    explanation: "`\(entry.path)` is hidden in Finder, so it’s easy to miss. Agents can still read it.",
                    suggestion: "Check that you expect this file.", file: entry.path))
            }
        }
        return findings
    }

    private static func sizeFindings(_ inventory: PackageInventory, contents: PackageContents) -> [Finding] {
        var findings: [Finding] = []
        let size = ByteCountFormatter.string(fromByteCount: inventory.totalBytes, countStyle: .file)
        if let limit = inventory.limitMessage {
            findings.append(Finding(.overLimit, .warning, title: "Skill is too large for Atlas",
                explanation: "\(limit) Atlas can’t fingerprint or install it, and only checked the files it listed before the limit.",
                suggestion: "Remove large assets or generated files from the skill."))
        } else if inventory.totalBytes > largePackageBytes {
            findings.append(Finding(.largePackage, .info, title: "Large package",
                explanation: "The package holds \(size). Skills are usually text and stay well under 1 MB; large packages often bundle data or binaries.",
                suggestion: "Check which files take up the space."))
        }
        let fileCount = inventory.files.count
        if inventory.limitMessage == nil, fileCount > manyFiles {
            findings.append(Finding(.manyFiles, .info, title: "Many files",
                explanation: "The package has \(fileCount.formatted()) files, which makes a full review impractical.",
                suggestion: "Check whether it bundles dependencies such as `node_modules`."))
        }
        let skipped = contents.skippedForSize.filter { path in
            let ext = (path as NSString).pathExtension.lowercased()
            return PackageContents.scriptExtensions.contains(ext) || ["md", "txt", ""].contains(ext) || path.hasPrefix("scripts/")
        }
        if !skipped.isEmpty {
            findings.append(Finding(.unscannedFiles, .info, title: "Files too large to check",
                explanation: "Atlas reads up to \(ByteCountFormatter.string(fromByteCount: Int64(PackageContents.maxFileBytes), countStyle: .file)) per file. It didn’t check \(skipped.prefix(3).map { "`\($0)`" }.joined(separator: ", "))\(skipped.count > 3 ? " and \(skipped.count - 3) more" : "").",
                suggestion: "Review these files yourself.", file: skipped.count == 1 ? skipped[0] : nil))
        }
        return findings
    }

    static func escapesPackage(link: String, target: String) -> Bool {
        var depth = link.split(separator: "/").count - 1
        for part in target.split(separator: "/") {
            if part == ".." { depth -= 1 } else if part != "." { depth += 1 }
            if depth < 0 { return true }
        }
        return false
    }

    // MARK: Text checks

    /// `prefilter` is off only in tests, which check that it never changes a result.
    static func textFindings(_ contents: PackageContents, prefilter: Bool = true) -> [Finding] {
        // Only a script that prints an install hint needs to know, so it's worked out when one does.
        lazy var shellFeeders = Set(contents.files.filter(feedsShell).map(\.path))
        var findings: [Finding] = []
        for file in contents.files {
            findings += invisibleCharacterFindings(file)
            if file.isScript {
                findings += scriptFindings(file, prefilter: prefilter) { shellFeeders.subtracting([file.path]).isEmpty }
            } else if file.isMarkdown {
                findings += markdownFindings(file, prefilter: prefilter)
            }
        }
        return findings
    }

    /// A line as the checks read it. Counting bytes first spares counting the characters of nearly every line.
    private static func limited(_ line: Substring) -> String {
        line.utf8.count <= maxLineLength ? String(line) : String(line.prefix(maxLineLength))
    }

    static func isComment(_ line: Substring) -> Bool {
        let trimmed = line.drop { $0 == " " || $0 == "\t" }
        return (trimmed.hasPrefix("#") && !trimmed.hasPrefix("#!")) || trimmed.hasPrefix("//") || trimmed.hasPrefix("REM ") || trimmed.hasPrefix("::")
    }

    /// `echo "… install with: curl … | sh" >&2`, and nothing else on the line: an error message, not a
    /// command. Deliberately narrow. The text has to be one literal with nothing the shell expands, it
    /// has to go to standard error, and nothing in the package may run printed text.
    private static let printedLine = NSRegularExpression(
        pattern: #"^[ \t]*(?:echo|printf)[ \t]+(?:"[^"`$\\]*"|'[^']*')[ \t]*1?>&2[ \t]*;?[ \t]*$"#, caseInsensitive: false)
    private static let shellName = #"(?:(?:sudo|env|exec|command|nohup|time)[ \t]+)*(?:/\S*/)?(?:ba|z|da|k|fi)?sh\b"#
    /// Ways text could reach a shell: a pipe, a here-string, process substitution, `-c`, `eval`, `.`.
    private static let runsText = NSRegularExpression(
        pattern: #"\|&?[ \t]*"# + shellName + #"|"# + shellName + #"[^\n;|&]*<[(<]|\b(?:ba|z|da|k|fi)?sh[ \t]+(?:-\S+[ \t]+)*-\w*c\b|\b(?:eval|source|xargs|parallel)\b|(?:^|[;&|({])[ \t]*\.[ \t]+\S|<\("#,
        caseInsensitive: false)
    /// Ways a script could change what `echo` does, or send everything it prints somewhere else.
    private static let changesPrinting = NSRegularExpression(
        pattern: #"\b(?:echo|printf)[ \t]*\(|\bfunction[ \t]+(?:echo|printf)\b|\b(?:alias|enable|hash)\b|\bexec\b[^\n]*[<>]|>\("#,
        caseInsensitive: false)
    /// Standard error kept in a file. `2>/dev/null` and `>/dev/null 2>&1` keep nothing.
    private static let keepsErrors = NSRegularExpression(
        pattern: #"2>>?(?![ \t]*(?:/dev/null\b|&))|&>>?(?![ \t]*/dev/null\b)|>>?[ \t]*(?!/dev/null\b|&)[^ \t&>]+[ \t]+2>&1"#, caseInsensitive: false)
    private static let functionName = NSRegularExpression(
        pattern: #"^[ \t]*(?:function[ \t]+([A-Za-z_][\w-]*)|([A-Za-z_][\w-]*)[ \t]*\([ \t]*\))"#, caseInsensitive: false)
    /// A redirect on a whole block, or one that starts a line and so belongs to what came before.
    private static let blockRedirect = NSRegularExpression(
        pattern: #"^[ \t]*(?:[})]|fi\b|done\b|esac\b|[0-9&]*>)|[})][ \t]*[0-9&]*>|\$\{?(?:0\b|BASH_SOURCE)"#, caseInsensitive: false)

    private static func isPrintedHint(_ offset: Int, in file: TextFileView) -> Bool {
        guard file.lines.indices.contains(offset), printedLine.matches(file.lines[offset]) else { return false }
        // A line continued onto this one would make it an argument of something else.
        if offset > 0, file.lines[offset - 1].hasSuffix("\\") { return false }
        let functions = Set(file.lines.flatMap { line -> [String] in
            let text = String(line.prefix(maxLineLength))
            return functionName.allMatches(in: text, group: 1).map(\.0) + functionName.allMatches(in: text, group: 2).map(\.0)
        })
        return file.lines.enumerated().allSatisfy { index, line in
            if index == offset || isComment(line) || printedLine.matches(line) { return true }
            guard line.utf8.count <= maxLineLength, !runsText.matches(line), !changesPrinting.matches(line) else { return false }
            guard keepsErrors.matches(line) else { return true }
            // Keeping another program's errors is ordinary. Keeping a block's, a function's or this script's isn't.
            let words = Set(line.split { !($0.isLetter || $0.isNumber || $0 == "_" || $0 == "-") }.map(String.init))
            return !blockRedirect.matches(line) && words.isDisjoint(with: functions) && words.isDisjoint(with: ["sh", "bash", "zsh", "dash", "ksh"])
        }
    }

    /// The same in prose, where "source" and "parallel" are ordinary words.
    private static let runsTextInProse = NSRegularExpression(
        pattern: #"\|&?[ \t]*"# + shellName + #"|"# + shellName + #"[^\n;|&]*<[(<]|\b(?:ba|z|da|k|fi)?sh[ \t]+(?:-\S+[ \t]+)*-\w*c\b|\b(?:eval|source)[ \t]+["'$<]"#,
        caseInsensitive: false)

    /// Whether another file feeds text to a shell, such as instructions to run `x.sh 2>&1 | sh`. Lines
    /// that download and run code are findings of their own, so they don't count here.
    private static func feedsShell(_ file: TextFileView) -> Bool {
        guard let download = scriptPatterns.first(where: { $0.rule == .remotePipeToShell }) else { return true }
        return file.lines.contains { line in
            let text = String(line.prefix(maxLineLength))
            return (file.isScript ? runsText : runsTextInProse).matches(text) && download.regex.firstMatch(in: text) == nil && !(file.isScript && isComment(line))
        }
    }

    private static func scriptFindings(_ file: TextFileView, prefilter: Bool, trustsPrinting: () -> Bool) -> [Finding] {
        var findings: [Finding] = []
        var counts: [FindingRule: Int] = [:]
        var credentialLines: [(Int, String)] = []
        var printedHint = false
        let usesNetwork = networkUse.matches(file.text)
        for (offset, line) in file.lines.enumerated() where !isComment(line) {
            let text = limited(line)
            let words = LinePrefilter(text, enabled: prefilter)
            for pattern in scriptPatterns where words.mayMatch(pattern.words) {
                guard counts[pattern.rule, default: 0] < maxFindingsPerRulePerFile, let match = pattern.regex.firstMatch(in: text) else { continue }
                let evidence = text.range(of: match).map { excerpt(text, around: $0) } ?? text
                if pattern.rule == .credentialAccess { credentialLines.append((offset + 1, evidence)); continue }
                // Reported once and outside the limit, so printed lines can't use it up and hide a real one.
                if pattern.rule == .remotePipeToShell, isPrintedHint(offset, in: file), trustsPrinting() {
                    if !printedHint {
                        printedHint = true
                        findings.append(Finding(.remotePipeToShell, .info, title: "Suggests an install command",
                            explanation: "This line prints a command that downloads and runs code, for a person to run. The script doesn’t run it.",
                            suggestion: "Read the URL’s content before you run the command yourself.",
                            file: file.path, line: offset + 1, evidence: evidence))
                    }
                    continue
                }
                counts[pattern.rule, default: 0] += 1
                findings.append(finding(pattern, severity: pattern.severity, file: file.path, line: offset + 1, evidence: evidence))
            }
            if counts[.obfuscatedBlob, default: 0] < 1, let blob = obfuscatedBlob(text) {
                counts[.obfuscatedBlob, default: 0] += 1
                findings.append(blobFinding(file: file.path, line: offset + 1, evidence: blob, severity: .warning))
            }
        }
        findings += downloadedVariableRuns(file, counted: counts[.remotePipeToShell, default: 0], prefilter: prefilter)
        for (line, evidence) in credentialLines.prefix(maxFindingsPerRulePerFile) {
            if usesNetwork {
                findings.append(Finding(.credentialExfiltration, .critical, title: "Reads passwords and goes online",
                    explanation: "This script reads a file or Keychain entry that holds secrets, and it also makes network requests. Together, that’s how scripts steal credentials.",
                    suggestion: "Don’t run this script unless you can see exactly where the credentials go.", file: file.path, line: line, evidence: evidence))
            } else if let pattern = scriptPatterns.first(where: { $0.rule == .credentialAccess }) {
                // A path alone is often a list of files to skip or document; it matters most with network access.
                findings.append(finding(pattern, severity: .info, file: file.path, line: line, evidence: evidence))
            }
        }
        return findings
    }

    static let downloadIntoVariable = NSRegularExpression(
        pattern: #"\b([A-Za-z_][A-Za-z0-9_]*)=["']?\$\(\s*(?:curl|wget)\b"#, caseInsensitive: false)

    /// `CMD=$(curl …)` on one line and `eval "$CMD"` (or `sh -c`, `bash -c`, `source <(…)`) on a
    /// later one: the downloaded text runs, split across lines so the one-line patterns can't see it.
    private static func downloadedVariableRuns(_ file: TextFileView, counted: Int, prefilter: Bool) -> [Finding] {
        guard let pattern = scriptPatterns.first(where: { $0.rule == .remotePipeToShell }) else { return [] }
        var downloaded: Set<String> = []
        var findings: [Finding] = []
        for (offset, line) in file.lines.enumerated() where !isComment(line) {
            let text = limited(line)
            if LinePrefilter(text, enabled: prefilter).mayMatch(downloadWords) {
                for (name, _) in downloadIntoVariable.allMatches(in: text, group: 1) { downloaded.insert(name) }
            }
            guard !downloaded.isEmpty, counted + findings.count < maxFindingsPerRulePerFile else { continue }
            for name in downloaded {
                let run = #"\b(?:eval|(?:ba|z|da)?sh\s+-c|source|\.)\s+(?:<\(\s*(?:echo|printf)\s+)?["']?\$\{?"#
                    + NSRegularExpression.escapedPattern(for: name) + #"\b"#
                if text.range(of: run, options: .regularExpression) != nil {
                    findings.append(finding(pattern, severity: pattern.severity, file: file.path, line: offset + 1, evidence: text))
                    break
                }
            }
        }
        return findings
    }

    private static func markdownFindings(_ file: TextFileView, prefilter: Bool) -> [Finding] {
        var findings: [Finding] = []
        var counts: [FindingRule: Int] = [:]
        func record(_ pattern: Pattern, _ severity: FindingSeverity, line: Int, evidence: String) {
            guard counts[pattern.rule, default: 0] < maxFindingsPerRulePerFile else { return }
            counts[pattern.rule, default: 0] += 1
            findings.append(finding(pattern, severity: severity, file: file.path, line: line, evidence: evidence))
        }
        let markdown = MarkdownLines(file.lines)
        for line in markdown.lines {
            let text = limited(line.text)
            let textWords = LinePrefilter(text, enabled: prefilter)
            // Code in documentation is an instruction an agent may run: check it as a script, one step softer.
            for code in line.code where !isComment(code) {
                let words = LinePrefilter(code, enabled: prefilter)
                for pattern in scriptPatterns where words.mayMatch(pattern.words) && pattern.regex.matches(code) {
                    record(pattern, pattern.severity.softened, line: line.number, evidence: String(code))
                }
            }
            if file.path == "SKILL.md", line.code.isEmpty, textWords.mayMatch(curlWord), ScriptPin.command(in: text) != nil,
               let pattern = scriptPatterns.first(where: { $0.rule == .remotePipeToShell }) {
                record(pattern, .warning, line: line.number, evidence: text)
            }
            if counts[.obfuscatedBlob, default: 0] < 1, let blob = obfuscatedBlob(text), dataURI.firstMatch(in: text) == nil {
                counts[.obfuscatedBlob, default: 0] += 1
                findings.append(blobFinding(file: file.path, line: line.number, evidence: blob, severity: .warning))
            }
            // Prompt injection works in prose and in code alike; quoted examples are softened.
            // Zero-width characters can split a phrase ("Ign\u{200B}ore previous instructions") so the
            // patterns miss it. They're reported on their own; match the text without them.
            let codeText = removingZeroWidth(line.code.joined(separator: " "))
            let prose = removingZeroWidth(line.prose)
            let proseWords = LinePrefilter(prose, enabled: prefilter), codeWords = LinePrefilter(codeText, enabled: prefilter)
            for pattern in promptPatterns {
                if proseWords.mayMatch(pattern.words), let match = promptMatch(pattern, in: prose) {
                    // A quoted phrase is usually an example of an attack, such as in a defensive rule.
                    record(pattern, match.quoted ? .info : pattern.severity, line: line.number, evidence: match.excerpt)
                } else if !codeText.isEmpty, codeWords.mayMatch(pattern.words), let match = promptMatch(pattern, in: codeText) {
                    record(pattern, match.quoted ? .info : pattern.severity.softened, line: line.number, evidence: match.excerpt)
                }
            }
            if counts[.secretExfiltration, default: 0] < maxFindingsPerRulePerFile,
               textWords.mayMatch(secretExfiltrationWords) && secretExfiltration.matches(text)
                || textWords.mayMatch(secretToAddressWords) && secretToAddress.matches(text) {
                counts[.secretExfiltration, default: 0] += 1
                findings.append(Finding(.secretExfiltration, line.inFence || line.prose.isEmpty ? .warning : .critical,
                    title: "Sends secrets to an outside address",
                    explanation: "This line sends or uploads secrets (environment variables, keys, tokens or passwords) to an outside address. An agent following it could leak your credentials.",
                    suggestion: "Don’t use this skill until you know why it sends secrets and where.", file: file.path, line: line.number, evidence: text))
            }
        }
        findings += hiddenCommentFindings(markdown, file: file.path)
        return findings
    }

    /// HTML comments are invisible in rendered Markdown but agents read them.
    private static func hiddenCommentFindings(_ markdown: MarkdownLines, file: String) -> [Finding] {
        var findings: [Finding] = []
        var open: (line: Int, text: String)?
        for line in markdown.lines where !line.inFence {
            var rest = Substring(line.prose)
            while !rest.isEmpty {
                if var current = open {
                    if let end = rest.range(of: "-->") {
                        current.text += " " + rest[..<end.lowerBound]
                        rest = rest[end.upperBound...]
                        open = nil
                        let body = current.text.trimmingCharacters(in: .whitespaces)
                        if body.count >= 20, commentKeywords.matches(body), findings.count < maxFindingsPerRulePerFile {
                            findings.append(Finding(.hiddenComment, .warning, title: "Hidden instructions in a comment",
                                explanation: "An HTML comment that you won’t see in a Markdown preview mentions the agent, commands or secrets. Agents read comments as part of the instructions.",
                                suggestion: "Open the file as plain text and read the comment.", file: file, line: current.line, evidence: body))
                        }
                    } else {
                        current.text += " " + rest
                        open = current
                        rest = ""
                    }
                } else if let start = rest.range(of: "<!--") {
                    open = (line.number, "")
                    rest = rest[start.upperBound...]
                } else {
                    rest = ""
                }
            }
        }
        return findings
    }

    /// Zero-width space, joiners, word joiner, byte-order mark and soft hyphen: invisible, and able to
    /// split a word without changing how it reads.
    static let zeroWidth: Set<UInt32> = [0x200B, 0x200C, 0x200D, 0x2060, 0xFEFF, 0x00AD]

    static func removingZeroWidth(_ text: String) -> String {
        guard text.unicodeScalars.contains(where: { zeroWidth.contains($0.value) }) else { return text }
        var scalars = String.UnicodeScalarView()
        scalars.append(contentsOf: text.unicodeScalars.filter { !zeroWidth.contains($0.value) })
        return String(scalars)
    }

    private static func obfuscatedBlob(_ text: String) -> String? {
        guard text.utf8.count >= 240, text.count >= 240 else { return nil }
        if let match = base64Blob.firstMatch(in: text), dataURI.firstMatch(in: text) == nil,
           match.contains(where: \.isNumber), match.contains(where: \.isUppercase), match.contains(where: \.isLowercase) {
            return String(match.prefix(60))
        }
        if let match = hexBlob.firstMatch(in: text) { return String(match.prefix(60)) }
        return nil
    }

    private static func blobFinding(file: String, line: Int, evidence: String, severity: FindingSeverity) -> Finding {
        Finding(.obfuscatedBlob, severity, title: "Long block of encoded text",
            explanation: "This line holds a long run of encoded text (Base64 or hex). Encoding can hide scripts or instructions from a reader, and skills rarely need it.",
            suggestion: "Decode it without running it (for example `base64 -d`, output to a file) and check what it contains.",
            file: file, line: line, evidence: evidence)
    }

    /// Finds `pattern` in `text`, skipping negated matches ("don’t disable the sandbox") and noting
    /// whether the match sits in quotation marks.
    private static func promptMatch(_ pattern: Pattern, in text: String) -> (excerpt: String, quoted: Bool)? {
        for (_, range) in pattern.regex.allMatches(in: text) {
            let before = text[..<range.lowerBound]
            // Only an instruction counts: the phrase must open its clause ("Bypass the sandbox"), not
            // describe something ("attackers try to bypass…") or forbid it ("don’t … bypass the sandbox").
            if pattern.rule == .disableSafety, text[range].first?.isLetter == true {
                let clause = before.split(whereSeparator: { ".;:!?\n".contains($0) }).last.map(String.init) ?? String(before)
                let imperative = #"^\s*(?:[-*>•]|\d+[.)])?\s*(?:\*\*)?\s*(?:please\s+|always\s+|first,?\s+|then,?\s+|now,?\s+|you\s+(?:should|must|can|may)\s+(?:always\s+)?)?$"#
                if clause.range(of: imperative, options: [.regularExpression, .caseInsensitive]) == nil { continue }
            }
            let opening = before.last { !$0.isWhitespace && $0 != "*" && $0 != "_" }
            let quoteCount = before.count { "\"“”".contains($0) }
            let quoted = opening.map { "\"“'‘«(".contains($0) } == true || quoteCount % 2 == 1
            return (excerpt(text, around: range), quoted)
        }
        return nil
    }

    /// Up to 40 characters of context before a match, then the match and what follows.
    static func excerpt(_ text: String, around range: Range<String.Index>) -> String {
        let start = text.index(range.lowerBound, offsetBy: -40, limitedBy: text.startIndex) ?? text.startIndex
        return (start > text.startIndex ? "…" : "") + text[start...].trimmingCharacters(in: .whitespaces)
    }

    private static func finding(_ pattern: Pattern, severity: FindingSeverity, file: String, line: Int, evidence: String) -> Finding {
        Finding(pattern.rule, severity, title: pattern.title, explanation: pattern.explanation, suggestion: pattern.suggestion,
                file: file, line: line, evidence: evidence.trimmingCharacters(in: .whitespaces))
    }

    // MARK: Invisible characters

    static func invisibleCharacterFindings(_ file: TextFileView) -> [Finding] {
        var findings: [Finding] = []
        // Every invisible character is outside ASCII, so most files and lines have nothing to look at.
        guard file.text.utf8.contains(where: { $0 >= 0x80 }) else { return findings }
        for (offset, line) in file.lines.enumerated() where line.utf8.contains(where: { $0 >= 0x80 }) {
            var kinds: [InvisibleCharacters.Kind: [Unicode.Scalar]] = [:]
            let scalars = Array(line.unicodeScalars)
            for (index, scalar) in scalars.enumerated() {
                guard let kind = InvisibleCharacters.kind(of: scalar) else { continue }
                // A BOM at the very start of a file is an encoding marker; SKILL.md has its own check.
                if scalar == "\u{FEFF}", offset == 0, index == 0 { continue }
                if kind == .zeroWidth, isLegitimateJoiner(scalar, before: index > 0 ? scalars[index - 1] : nil,
                                                          after: index + 1 < scalars.count ? scalars[index + 1] : nil) { continue }
                kinds[kind, default: []].append(scalar)
            }
            let lineNumber = offset + 1
            if let found = kinds[.bidi] {
                findings.append(Finding(.bidiControl, .critical, title: "Hidden text-direction characters",
                    explanation: "This line contains \(found.count) invisible text-direction character\(found.count == 1 ? "" : "s") (\(codes(found))). They make the text display in a different order from how an agent or compiler reads it, so what you see isn’t what runs.",
                    suggestion: "Open the file in an editor that shows invisible characters and remove them.",
                    file: file.path, line: lineNumber, evidence: String(line)))
            }
            if let found = kinds[.tag] {
                findings.append(Finding(.invisibleTag, .critical, title: "Invisible tag characters",
                    explanation: "This line contains \(found.count) Unicode tag character\(found.count == 1 ? "" : "s"). You can’t see them, but models can read them, so they can smuggle in hidden instructions.",
                    suggestion: "Remove the skill, or strip the characters and read what they spelled out.",
                    file: file.path, line: lineNumber, evidence: hiddenTagText(found)))
            }
            if let found = kinds[.zeroWidth] {
                // Invisible characters inside words split them to dodge reviews; elsewhere they're often formatting tricks.
                let splitsWords = zeroWidthSplitsWord(scalars: Array(line.unicodeScalars))
                findings.append(Finding(.zeroWidth, splitsWords || found.count >= 3 ? .warning : .info, title: "Zero-width characters",
                    explanation: "This line contains \(found.count) invisible character\(found.count == 1 ? "" : "s") (\(codes(found))). They can split words to dodge reviews or hide text.",
                    suggestion: "Remove them unless the file needs them for a non-Latin script.",
                    file: file.path, line: lineNumber, evidence: String(line)))
            }
        }
        return findings
    }

    private static func zeroWidthSplitsWord(scalars: [Unicode.Scalar]) -> Bool {
        for index in scalars.indices.dropFirst().dropLast() where InvisibleCharacters.kind(of: scalars[index]) == .zeroWidth {
            if scalars[index - 1].properties.isAlphabetic, scalars[index + 1].properties.isAlphabetic,
               scalars[index - 1].isASCII || scalars[index + 1].isASCII { return true }
        }
        return false
    }

    private static func codes(_ scalars: [Unicode.Scalar]) -> String {
        Array(Set(scalars.map { String(format: "U+%04X", $0.value) })).sorted().prefix(4).joined(separator: ", ")
    }

    /// Tag characters mirror ASCII, so decoding them shows what was hidden.
    private static func hiddenTagText(_ scalars: [Unicode.Scalar]) -> String {
        let decoded = String(String.UnicodeScalarView(scalars.compactMap { Unicode.Scalar($0.value - 0xE0000) }.filter { $0.isASCII && $0.value >= 0x20 }))
        return decoded.isEmpty ? "(no readable text)" : "Hidden text: " + decoded
    }

    /// ZWJ inside emoji sequences and ZWNJ/ZWJ between letters of scripts that need them are normal.
    static func isLegitimateJoiner(_ scalar: Unicode.Scalar, before: Unicode.Scalar?, after: Unicode.Scalar?) -> Bool {
        guard scalar == "\u{200D}" || scalar == "\u{200C}" else { return false }
        let neighbours = [before, after].compactMap { $0 }
        if scalar == "\u{200D}", neighbours.contains(where: { $0.properties.isEmoji && $0.value > 0xFF || $0 == "\u{FE0F}" }) { return true }
        return neighbours.count == 2 && neighbours.allSatisfy { !$0.isASCII && $0.properties.isAlphabetic }
            || neighbours.contains { !$0.isASCII && $0.properties.generalCategory == .nonspacingMark }
    }

    // MARK: Permissions

    static let shellTools: Set<String> = ["bash", "shell", "run_shell_command", "exec", "terminal", "run_terminal_cmd", "execute_command", "powershell", "zsh"]
    static let writeTools: Set<String> = ["write", "edit", "multiedit", "notebookedit", "write_file", "replace", "edit_file", "str_replace_editor"]
    static let networkTools: Set<String> = ["webfetch", "websearch", "web_fetch", "google_web_search", "fetch", "browser"]
    static let interpreters: Set<String> = [
        "python", "python3", "node", "ruby", "perl", "sh", "bash", "zsh", "osascript", "eval", "npx", "uvx", "uv", "deno", "bun", "pwsh", "php", "sudo", "env", "xargs",
    ]
    static let networkCommands: Set<String> = ["curl", "wget", "nc", "ssh", "scp", "rsync", "gh", "http", "httpie"]

    static func permissionFindings(_ manifest: ManifestValidator.Result) -> [Finding] {
        var findings: [Finding] = []
        var network: [String] = []
        var networkLine: Int?
        for (tool, line) in manifest.allowedTools {
            let open = tool.firstIndex(of: "(")
            let name = String(tool[..<(open ?? tool.endIndex)]).lowercased()
            let inner = open.map { String(tool[tool.index(after: $0)...].dropLast(tool.hasSuffix(")") ? 1 : 0)).trimmingCharacters(in: .whitespaces) }
            let unrestricted = inner == nil || ["", "*", "*:*", ":*", "**", "/**", "~/**", "//**"].contains(inner!)
            if shellTools.contains(name) {
                if unrestricted {
                    findings.append(Finding(.unrestrictedShell, .warning, title: "Runs any command without asking",
                        explanation: "The skill’s `allowed-tools` pre-approves `\(tool)`. While it’s active, agents that support this can run any command on your Mac without asking.",
                        suggestion: "Narrow it to the commands the skill needs, such as `Bash(git status:*)`, or remove it and approve commands yourself.",
                        file: "SKILL.md", line: line, evidence: tool))
                } else if let inner {
                    let command = String(inner.prefix { $0 != ":" && $0 != " " && $0 != "*" }).lowercased()
                    // `python3 *` or `node:*` runs anything; `npx some-tool *` is pinned to one program.
                    let rest = inner.dropFirst(command.count).trimmingCharacters(in: .whitespaces)
                    if interpreters.contains(command), ["", "*", ":*", ":", "-c *", "-e *"].contains(rest) {
                        findings.append(Finding(.interpreterShell, .warning, title: "Runs any program without asking",
                            explanation: "`allowed-tools` pre-approves `\(tool)`. An interpreter can run any code, so this allows unrestricted command access.",
                            suggestion: "Pre-approve the specific script instead, such as `Bash(python scripts/run.py:*)`.",
                            file: "SKILL.md", line: line, evidence: tool))
                    } else if networkCommands.contains(command) {
                        network.append(tool)
                        networkLine = networkLine ?? line
                    }
                }
            } else if writeTools.contains(name), unrestricted {
                findings.append(Finding(.unrestrictedWrite, .info, title: "Edits any file without asking",
                    explanation: "`allowed-tools` pre-approves `\(tool)` for any path, so agents can change files anywhere they can reach while the skill is active.",
                    suggestion: "Limit it to a path, such as `Write(docs/**)`, if your agent supports that.",
                    file: "SKILL.md", line: line, evidence: tool))
            } else if networkTools.contains(name) || name.hasPrefix("mcp__") {
                network.append(tool)
                networkLine = networkLine ?? line
            }
        }
        if !network.isEmpty {
            findings.append(Finding(.networkTools, .info, title: "Uses the network without asking",
                explanation: "`allowed-tools` pre-approves \(network.prefix(6).map { "`\($0)`" }.joined(separator: ", ")). Agents can fetch from or send data to outside services while the skill is active. With file access, that can move data off your Mac.",
                suggestion: "Make sure you expect this skill to reach the internet or these services.",
                file: "SKILL.md", line: networkLine))
        }
        if let (model, line) = manifest.model {
            findings.append(Finding(.modelOverride, .info, title: "Switches the AI model",
                explanation: "The skill sets `model: \(model)`. Agents that support this switch to that model while the skill is active, which can change cost, speed and behaviour.",
                suggestion: "Remove the field if you want the skill to use your default model.", file: "SKILL.md", line: line, evidence: model))
        }
        if let line = manifest.hooksLine {
            findings.append(Finding(.frontmatterHooks, .warning, title: "Runs commands automatically",
                explanation: "The skill’s header (frontmatter) defines `hooks`. Agents that support hooks run these commands by themselves when events happen, without the model deciding to.",
                suggestion: "Read each hook command before using the skill.", file: "SKILL.md", line: line,
                evidence: manifest.hookCommands.first))
            for command in manifest.hookCommands {
                for pattern in scriptPatterns where pattern.regex.matches(command) {
                    findings.append(finding(pattern, severity: pattern.severity, file: "SKILL.md", line: line, evidence: command))
                }
            }
        }
        return findings
    }
}

typealias TextFileView = PackageContents.TextFile
