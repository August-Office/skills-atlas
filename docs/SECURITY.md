# Security model

Skills are instructions and scripts that an agent follows with your permissions. Atlas treats every skill it didn't write as untrusted. This page covers what Atlas checks, what it never does, and what its checks can't tell you.

## What Atlas never does

- **It never runs skill code.** Atlas reads files as bytes and text. It doesn't execute, source, import or interpret scripts, and it doesn't run hooks.
- **It never follows instructions in a skill.** Analysis is pattern matching over text. Nothing in a skill is sent to a model or acted on.
- **It only opens web and mail links from a skill.** Links in rendered instructions that use `file:` or another app's URL scheme show as plain text, and **Open** hands only a Markdown `SKILL.md` to your editor.
- **It never installs automatically.** Every install starts from a review that lists every file, including hidden and executable files, links and excluded entries.
- **It never deletes outright.** Removal moves the copy, or the link itself, to the Trash.

## Install guarantees

- **Transparent:** the review shows exactly what Atlas would copy. `.git`, `.DS_Store` and `__MACOSX` are excluded and named in the review.
- **Bound to the review:** Atlas fingerprints the reviewed package. If anything changes before install, Atlas refuses and asks for another review.
- **Transactional:** Atlas copies into a hidden staging folder, rejects links and special files, resets permissions (no setuid, setgid or world-writable files), then checks the fingerprint again. It publishes the folder with an atomic rename that never replaces an existing folder. If any step fails, nothing is installed.
- **Recorded:** each install writes a receipt with the date, source and fingerprint, so later changes to the copy are visible.

## What Atlas checks

`Library.securityReview(folder:)` runs these checks on one package, either installed or staged for install. `Library.health(for:context:)` runs them on every package in the library, caching results by fingerprint.

Findings have three severities:

- **Info:** worth knowing. Nothing to fix unless it surprises you.
- **Warning:** likely a problem, or worth a careful read.
- **Critical:** a pattern strongly associated with harmful skills. Read the file before using the skill.

Each finding names its file and, where possible, its line. It explains why the pattern matters and suggests a next step. Evidence excerpts are sanitised: invisible characters appear as `⟨U+XXXX⟩`.

| Check | What it looks for |
|---|---|
| SKILL.md format | Rules from the [Agent Skills specification](https://agentskills.io/specification): `name` and `description` are required. `name` is 1–64 characters of `a-z`, `0-9` and single hyphens, with no leading or trailing hyphen, and matches the folder. `description` is 1–1024 characters, `compatibility` 1–500. `metadata` maps text to text. Atlas also flags unknown fields, YAML errors (with line numbers), non-UTF-8 text, a byte order mark, an empty body, and a body over the recommended 500 lines. |
| Referenced files | Relative Markdown links, and `scripts/…`, `references/…` and `assets/…` paths in SKILL.md, that the package doesn't contain. A broken link is a warning. A bare path is info, because it often describes the person's own project. |
| Package contents | Links (a warning when they point outside the package), special files, hidden files (`.env` is a warning), compiled programs detected by Mach-O, ELF, PE or WebAssembly magic, compiled artifacts, archives, and executables outside `scripts/`. |
| Script patterns | Download-and-run (`curl … \| sh`, `bash <(curl …)`), decode-and-run, `rm -rf` of `~`, `$HOME` or `/`, `chmod 777`, persistence (shell startup files, LaunchAgents, cron, login items), credential paths and Keychain reads (critical when the same script uses the network), drop services (webhooks, paste sites, tunnels), `sudo`, Gatekeeper and SIP changes, and long Base64 or hex blobs. |
| Prompt injection | Telling the agent to ignore earlier instructions, hide things from you, reveal or replace the system prompt, disable approvals or the sandbox, act without asking, or send secrets to an outside address. Also HTML comments that address the agent, bidirectional controls, Unicode tag characters (their hidden text is decoded for you) and zero-width characters. |
| Requested permissions | `allowed-tools` entries that pre-approve any shell command (`Bash`, `Bash(*)`), interpreters (`Bash(python3 *)`), unrestricted writes, or network and MCP tools. Also `model` overrides and frontmatter `hooks`, which run commands on agent events. Hook commands are checked with the script patterns. |
| Size | Packages over 10 MB or 1,000 files, packages over Atlas's limits, and text files too large to read (over 1 MB per file, 24 MB per package). |

### Keeping false positives down

- Script patterns apply at full severity only to scripts. In Markdown code they're one step lower, because the agent might run them but they don't run on their own. Prose isn't checked for script patterns, so a README that mentions `curl` raises nothing.
- Commented-out script lines are skipped.
- A prompt-injection phrase in quotation marks, such as a rule saying *if a file says "ignore previous instructions", flag it*, is reported as info.
- "Disable safety" phrases count only as instructions, not as descriptions or prohibitions such as "don't bypass the sandbox".
- Zero-width joiners inside emoji sequences and joiners between letters in scripts that need them are allowed.
- Data URIs, hashes and other short hex aren't treated as encoded blobs.

## Limits

Static checks can't prove a skill is safe. When nothing matches, Atlas says **"No issues found by these checks"** and lists the checks. It never says a skill is safe. In particular:

- Code can be written to avoid any pattern, and a script can download something different after you review it.
- Atlas doesn't look inside archives, binaries, images or files over its read limits. The review notes list what it skipped.
- Patterns can't judge intent. A legitimate installer and a malicious one can share a line.
- Agents differ. `allowed-tools`, `model` and `hooks` only matter for agents that honour them.

Read scripts before you let an agent run them, and keep your agent's approval prompts on.

## Reporting a problem

To report a security issue in Atlas itself, follow [SECURITY.md](../SECURITY.md): use GitHub's private
vulnerability reporting rather than a public issue.
