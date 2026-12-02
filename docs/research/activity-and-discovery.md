> Redacted copy: project names, prompt text, session IDs and timestamps from this Mac's transcripts were replaced with placeholders. Formats are unchanged.

# Skills Atlas research: local activity evidence and remote discovery

Research date: 2026-11-24. Every fact has one of these labels:

- **verified (docs)**: from official documentation; URL given.
- **verified (source)**: from official source code at a pinned commit; file and line given.
- **verified (local)**: seen in real files on this Mac. These are formats a shipped build actually wrote, but they are **not documented contracts** and can change between versions.
- **unverified**: could not be confirmed. Do not build on it without checking.

Source commits read (shallow clones, 2026-11-24):

| Repo | Commit | Notes |
|---|---|---|
| google-gemini/gemini-cli | `03862c4164844c6cf8063b4cc48546ec1609cf2e` | cli version `0.73.0-nightly.20261123` |
| openai/codex | `a0d5b0a661db3b34cd87bdf1c93736b90fd3694b` | local rollouts written by `cli_version` `0.167.0-alpha.4.1` |
| anomalyco/opencode (sst/opencode redirects here) | `678621a5dfb7a967e37a088f4a3b5708370f72f3` | latest release v2.4.1 (2026-11-23); legacy schema read from tag `v1.4.14` |
| QwenLM/qwen-code | `c56424fc7176a63078147e805761e2a29dbc5185` | |
| vercel-labs/skills (npm `skills`) | `57217cf86ba38148a57af9e90d14a4c049558330` | package version 1.9.0 |
| microsoft/copilot-sdk (github/copilot-sdk redirects here) | `2dfe56f7a205e0a4f13b6c02fc36afeb035650eb` | generated session-event types |
| microsoft/vscode (Copilot Chat now lives in `extensions/copilot`) | `skillTool.ts` last changed in `3bf9306bd0df5c518f4bd35e0c7e6097dfa44c3c` | read through the GitHub API |

Local Claude Code transcripts came from versions `2.1.329` and `2.1.330`.

---

## Summary table (Part A)

| Agent | Reliable local record of a skill activation? | Where | Signal |
|---|---|---|---|
| Claude Code | **Yes (strong)** | `~/.claude/projects/<encoded-cwd>/<sessionId>.jsonl`, plus a counter in `~/.claude.json` | `tool_use` with `name:"Skill"`, `input.skill`; slash path uses `<command-name>/x</command-name>`; `skillUsage` counters |
| Gemini CLI | **Yes (strong)** | `~/.gemini/tmp/<project-slug>/chats/session-<ts>-<id8>.jsonl` (now JSONL; older builds wrote `.json`) | `toolCalls[]` entry with `name:"activate_skill"`, `args.name` |
| Codex CLI / Desktop | **Partly** | `~/.codex/sessions/YYYY/MM/DD/rollout-*.jsonl` | Explicit `$skill` mention → user `message` containing `<skill><name>…</name><path>…</path>`, tagged `content_item_kinds:["skills.selected_skill_instructions"]`. Implicit use is only a shell read of `SKILL.md`, which you have to detect yourself. No dedicated event is persisted. |
| OpenCode | **Yes** | SQLite `~/.local/share/opencode/opencode.db` (v2: tables `session_v2`, `session_message`, `session_part`) | Tool part with `name:"skill"`, `state.input.id` (v2); `tool:"skill"`, `state.input.name` (v1) |
| Cursor | **Heuristic only** | `~/.cursor/projects/<encoded-path>/agent-transcripts/<id>/<id>.jsonl` | `Read` tool_use of a `…/SKILL.md` path; user turn with `<manually_attached_skills>`. No timestamps, model or cwd per line. |
| GitHub Copilot CLI | **Yes (strong)** per SDK schema | `~/.copilot/session-state/<sessionId>/events.jsonl` | Event `type:"skill.invoked"` with `name`, `path`, `trigger`, `model`, `source` |
| VS Code Copilot Chat | Probably (tool name verified; the persisted line shape is not) | `workspaceStorage/<id>/chatSessions/<sessionId>.jsonl` | Tool `skill` with input `{skill}` |
| Qwen Code | **Yes** | `~/.qwen/projects/<sanitized-cwd>/chats/<sessionId>.jsonl` | Tool `skill` with input `{skill}` inside Gemini-style `functionCall` parts |
| Pi | Heuristic | `~/.pi/agent/sessions/--<path>--/<ts>_<id>.jsonl` | `read` of `SKILL.md` (Pi has no skill tool); `/skill:name` recording is unverified |
| Goose | Unverified | `~/.local/share/goose/sessions/sessions.db` (≥1.10.0) | unknown |
| Amp | Unverified, threads are server-synced | n/a | `reload_skills` tool exists; the load signal is unknown |
| Factory Droid | Unverified | unknown | `/skill-name` slash commands exist |

---

# Part A: local evidence of skill activations

## A1. Claude Code

### Transcript location and line envelope

- **verified (docs)**: transcripts are JSONL under `~/.claude/projects/.../<session>.jsonl`. Hook inputs carry this path as `transcript_path`, e.g. `"/home/user/.claude/projects/.../transcript.jsonl"`. The docs warn: "The transcript file is written asynchronously and may lag the in-memory conversation." https://code.claude.com/docs/en/hooks
- **verified (local)**: the directory name is the cwd with `/` replaced by `-` (e.g. `-Users-me-Projects-example-app`). Subagent transcripts live at `<sessionId>/subagents/agent-<id>.jsonl`. `~/.claude/projects/<dir>/sessions-index.json` also exists, with `entries[]: {sessionId, fullPath, fileMtime, firstPrompt, messageCount, created, modified, gitBranch, projectPath, isSidechain}`.
- **verified (local)**: every `user`, `assistant`, `attachment` and `system` line carries `sessionId`, `cwd`, `timestamp` (ISO-8601 UTC), `version` (CLI version), `gitBranch`, `uuid`, `parentUuid`, `isSidechain`, `userType`, and `entrypoint` (e.g. `"cli"`, `"sdk"`, or a host name). The model is in **`message.model`** on `assistant` lines. Newer builds also add top-level `requestedModel`, `advisorModel`, `effort`, and `agentId` (subagents). Other line `type`s seen: `api-request`, `api-request-blob`, `custom-title`, `session-owner`, `last-prompt`, `agent-name`, `queue-operation`, `mode`, `tools-used`, `cost-state`. **Ignore any type you do not know.**
- **unverified**: there is no official schema for the transcript lines. Anthropic does not document them as a stable contract.

### Model-invoked skill: `Skill` tool_use, then tool_result, then a meta message carrying the skill body

**verified (local)**. Exact shape, with long strings truncated:

```json
{"type":"assistant","uuid":"6820b5bd-…","parentUuid":"91260c66-…","timestamp":"2026-11-20T16:08:27.590Z",
 "sessionId":"00000000-…","cwd":"/Users/me/Projects/example-app","version":"2.1.329","gitBranch":"dev",
 "requestedModel":"claude-opus-5-5",
 "message":{"model":"claude-opus-5-5","id":"msg_011Ch…","role":"assistant",
   "content":[{"type":"tool_use","id":"toolu_01RhiCh6RKW3eQw45wqoCsCK","name":"Skill",
               "input":{"skill":"verify","args":"CSS motion fixes: …"}}]}}
```

```json
{"type":"user","uuid":"2af7b79c-…","parentUuid":"6820b5bd-…","timestamp":"2026-11-20T16:08:27.674Z",
 "sessionId":"00000000-…","cwd":"/Users/me/Projects/example-app",
 "message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"toolu_01RhiCh6RKW3eQw45wqoCsCK",
                                       "content":"Launching skill: verify"}]},
 "toolUseResult":{"success":true,"commandName":"verify"},
 "sourceToolAssistantUUID":"6820b5bd-…"}
```

```json
{"type":"user","isMeta":true,"sourceToolUseID":"toolu_01RhiCh6RKW3eQw45wqoCsCK",
 "timestamp":"2026-11-20T16:08:27.673Z",
 "message":{"role":"user","content":[{"type":"text",
   "text":"Base directory for this skill: /Users/me/.claude/skills/verify\n\n# Verify\n…"}]}}
```

Pairing rule: link `tool_use.id` to `tool_result.tool_use_id`. Count it as a success when `toolUseResult.success == true`. `toolUseResult.commandName` is the resolved skill name, and plugin skills appear as `plugin:skill`. The resolved **skill directory** is the text after `Base directory for this skill: ` in the `isMeta` message whose `sourceToolUseID` matches. That lets you tell which copy of a same-named skill was used. `input.args` is optional.

### User-typed `/skill-name`: recorded differently

**verified (local)**. The user line holds XML-ish tags as a **string** `content`:

```json
{"type":"user","promptId":"00000000-…","timestamp":"2026-11-24T12:22:08.352Z","cwd":"/Users/me/Projects/example-app",
 "sessionId":"00000000-…","version":"2.1.330",
 "message":{"role":"user","content":"<command-message>interface-details</command-message>\n<command-name>/interface-details</command-name>\n<command-args>use agents and skills</command-args>"}}
```

It is followed by an `isMeta:true` user line, with the same `promptId`, whose text blocks include `Base directory for this skill: /Users/me/.claude/skills/interface-details …`. No `Skill` tool_use is emitted on this path.

- **verified (docs)**: "a `PreToolUse` hook matching the `Skill` tool fires only when Claude calls the tool, but typing `/skillname` directly bypasses `PreToolUse`. `UserPromptExpansion` fires on that direct path." https://code.claude.com/docs/en/hooks
- Caveat: built-in commands (`/clear`, `/model` …) use the same `<command-name>` tags. Match the name against your known skills, or require the following `isMeta` "Base directory for this skill:" message.

### Other Claude Code signals

- **verified (local)**: `~/.claude.json` has a top-level **`skillUsage`** map: `{"<skill-name>": {"usageCount": 2, "lastUsedAt": 1767225600000}}`, where `lastUsedAt` is in epoch ms. It covers both model and slash invocations. It is cheap to read but undocumented, and it holds no per-project or per-session detail. (`pluginUsage` has the same shape for plugins.)
- **verified (local)**: `assistant` lines carry `attributionSkill: "<name>"` while a skill is active. This tells you how many turns were spent "inside" a skill. It is undocumented.
- **verified (local)**: `attachment` lines with `attachment.type == "skill_listing"` hold `{content, skillCount, isInitial, names[], digests[]}`, the skills offered to the model at session start. This is useful for "available but never used".
- **verified (docs)**: `/skill-doctor` "flags skills in the listing that have never been invoked", so Claude Code tracks invocation internally. https://code.claude.com/docs/en/skills
- **verified (docs)**: OpenTelemetry. With `CLAUDE_CODE_ENABLE_TELEMETRY=1` and `OTEL_LOG_TOOL_DETAILS=1`, `tool_result` events include `skill_name` for the Skill tool, and metrics carry a `skill.name` attribute. Third-party plugin skill names are replaced with `"third-party"`. https://code.claude.com/docs/en/monitoring-usage

### Opt-in collection via hooks

**verified (docs)** https://code.claude.com/docs/en/hooks:

- Every hook receives these common fields: `session_id`, `prompt_id`, `transcript_path`, `cwd`, `permission_mode`, `effort.level`, `hook_event_name`, plus `agent_id` and `agent_type` inside subagents.
- PreToolUse/PostToolUse input has `tool_name`, `tool_input`, `tool_use_id`. PostToolUse adds `tool_response` and `duration_ms`.
- Matchers made only of letters, digits, `_`, `-`, `,`, `|` are exact strings, so `"matcher": "Skill"` works. Note that the docs' tool list does **not** name `Skill`. The `tool_input` shape `{skill, args}` is **verified (local)** from transcripts, not from docs.
- `UserPromptExpansion` covers the slash path:

```json
{"session_id":"abc123","transcript_path":"/Users/.../00893aaf.jsonl","cwd":"/Users/...","permission_mode":"default",
 "hook_event_name":"UserPromptExpansion","expansion_type":"slash_command",
 "command_name":"my-plugin:example-skill","command_args":"arg1 arg2","command_source":"plugin",
 "prompt":"/my-plugin:example-skill arg1 arg2"}
```

The docs say `expansion_type` is `slash_command` for skills and custom commands and `mcp_prompt` for MCP prompts. `command_source` is documented only by its example value.

Suggested `~/.claude/settings.json` snippet:

```json
{"hooks":{
  "PostToolUse":[{"matcher":"Skill","hooks":[{"type":"command","command":"/path/to/atlas-hook"}]}],
  "UserPromptExpansion":[{"hooks":[{"type":"command","command":"/path/to/atlas-hook"}]}]
}}
```

The hook reads JSON on stdin and can append it to a file such as `~/Library/Application Support/Skills Atlas/events.jsonl`.

## A2. Gemini CLI

- **verified (source)**: tool name `activate_skill`, parameter `name`. See `packages/core/src/tools/definitions/base-declarations.ts:97-98`: `ACTIVATE_SKILL_TOOL_NAME = 'activate_skill'; SKILL_PARAM_NAME = 'name'`. https://github.com/google-gemini/gemini-cli/blob/03862c4164844c6cf8063b4cc48546ec1609cf2e/packages/core/src/tools/definitions/base-declarations.ts#L97
- **verified (source)**: the result sent to the model is `<activated_skill name="X"><instructions>…</instructions><available_resources>…</available_resources></activated_skill>`. The display text is ``Skill **X** activated. Resources loaded from `<dir>`:``. See `packages/core/src/tools/activate-skill.ts:143-152`.
- **verified (source)**: file path. `<globalTempDir>/<projectIdentifier>/chats/`, where `globalTempDir` is `~/.gemini/tmp` (or `$GEMINI_CLI_HOME/.gemini`). See `chatRecordingService.ts:797-840` and `config/storage.ts:230`.
  - The project identifier is now a **slug** from a project registry, **not** a hash. The registry is `~/.gemini/projects.json` (`{"projects": {"<abs path>": "<slug>"}}`), the slug is lowercase `[a-z0-9-]` with a `-N` suffix on collision, and a `.project_root` marker file sits in each slug dir. See `config/storage.ts:267-300` and `config/projectRegistry.ts:16-24,309-418`. The older `tmp/<sha256>` layout is migrated by `performMigration()`.
  - Filename: `session-<YYYY-MM-DDTHH-MM>-<first 8 chars of sessionId>.jsonl`. Subagents use `chats/<parentSessionId>/<sessionId>.jsonl`.
  - **Format change**: files are **JSONL** now. Legacy `.json` paths are normalized to `.jsonl` (`chatRecordingService.ts:748-749, 1001-1004`). Older builds wrote a single JSON `ConversationRecord`. **Support both.**
- **verified (source)**: JSONL structure (`chatRecordingService.ts:868-878, 1006-1012`; types in `chatRecordingTypes.ts:44-142`):
  - Line 1 is metadata: `{"sessionId","projectHash","startTime","lastUpdated","kind":"main"|"subagent","directories":[…]}`. `projectHash` = `sha256(projectRoot)` hex (`utils/paths.ts:379-381`). **There is no cwd field**; get the cwd from `projects.json` (reverse map of slug → path) or from `directories`.
  - Message lines are `MessageRecord`: `{id, timestamp, content, displayContent?, type:"user"|"info"|"error"|"warning"}` or `{…, type:"gemini", toolCalls?, thoughts?, tokens?, model?}`.
  - Patch lines: `{"$patch":{id, content?, toolCalls?:[{id, result}]}}`, `{"$rewindTo": "<msgId>"}`, `{"$set":{memoryScratchpad}}`. Apply patches by `id`.
  - `ToolCallRecord` (`chatRecordingTypes.ts:54-67`): `{id, name, args, result?, status, timestamp, agentId?, displayName?, description?, resultDisplay?, renderOutputAsMarkdown?}`. `status` ∈ `validating|scheduled|error|success|executing|cancelled|awaiting_approval` (`scheduler/types.ts:26-34`).

The expected activation record below is assembled from the types. It was not observed locally, because there were no Gemini sessions on this Mac.

```json
{"id":"…","timestamp":"2026-11-24T10:00:00.000Z","type":"gemini","model":"gemini-3-pro","content":[…],
 "toolCalls":[{"id":"…","name":"activate_skill","args":{"name":"pdf-tools"},"status":"success",
               "timestamp":"2026-11-24T10:00:01.000Z","result":[…],
               "resultDisplay":"Skill **pdf-tools** activated. Resources loaded from `/Users/me/.gemini/skills/pdf-tools`: …"}]}
```

- **verified (source)**: Gemini also has `BeforeTool`/`AfterTool` hooks (`packages/core/src/hooks/types.ts:44-45`). This could be an opt-in channel, but its config format was not checked.
- **unverified**: whether a user-typed skill command exists and how it is recorded.

## A3. Codex (openai/codex)

### How skills load

**verified (source)**. Skills are **injected into the prompt as a catalog**, as a `developer`-role fragment wrapped in `<skills_instructions>` (`protocol/src/protocol.rs:138`; `ext/skills/src/fragments.rs:42-70`). The model is told to **open the `SKILL.md` itself**. From `ext/skills/src/catalog_prompt.rs:8,25`:

> "Trigger rules: If the user names a skill (with `$SkillName` or plain text) OR the task clearly matches a skill's description shown above, you must use that skill for that turn… After deciding to use a skill, the main agent must … open and read its `SKILL.md` completely before taking task actions."

For executor or cloud skills there is a namespaced tool, `skills.read` / `skills.list` / `skills.installations` (`ext/skills/src/tools/mod.rs:53`, `read.rs:40`, `list.rs:31`). Local filesystem skills are read with the ordinary shell or exec tool.

### Explicit mention (`$skill`): the body is injected as a user message and persisted

- **verified (source)**: `UserInput::Skill { name, path }` (`protocol/src/user_input.rs:51-55`). The injected fragment is `<skill>\n<name>{name}</name>\n<path>{path}</path>[<resource_access>…]\n{contents}\n</skill>`, role `user`, content kind `skills.selected_skill_instructions` (`ext/skills/src/fragments.rs:87-127`).
- **verified (local)**: the rollout lines look like this, in order (line 1 is the user's text, line 2 the injected skill):

```json
{"timestamp":"2026-11-13T16:04:11.828Z","ordinal":1522,"type":"response_item",
 "payload":{"type":"message","role":"user","content":[{"type":"input_text",
   "text":"Please follow [$interface-details](/Users/me/.agents/skills/interface-details/SKILL.md) for that"}],
   "internal_chat_message_metadata_passthrough":{"turn_id":"00000000-…","content_item_kinds":["user.text"]}}}
{"timestamp":"2026-11-13T16:04:11.831Z","ordinal":1524,"type":"response_item",
 "payload":{"type":"message","id":"msg_01a1d5a6-…","role":"user","content":[{"type":"input_text",
   "text":"<skill>\n<name>interface-details</name>\n<path>/Users/me/.agents/skills/interface-details/SKILL.md</path>\n---\nname: interface-details\n…"}],
   "internal_chat_message_metadata_passthrough":{"turn_id":"00000000-…","create_time":1794585851.831015,
     "content_item_kinds":["skills.selected_skill_instructions"],
     "content_item_metadata":[{"provenance":{"type":"skills"}}]}}}
```

The user text renders the mention as the Markdown link `[$name](/abs/path/SKILL.md)`.

### Implicit use: no persisted event; detect it from tool calls

- **verified (source)**: Codex itself detects implicit invocations from commands, but only for **analytics** (`codex_analytics::SkillInvocation`, `InvocationType::Implicit`), in `ext/skills/src/invocation.rs:41-110` and `skills/src/invocation.rs:26-150`. A command counts when either:
  1. it parses as a *read* of a known `SKILL.md` path, or
  2. it runs a script under `<skill>/scripts/` with a runner in `python, python3, bash, zsh, sh, node, deno, ruby, perl, pwsh` and an extension in `.py .sh .js .ts .rb .pl .ps1`.

  No `RolloutItem` variant records this. The variants are `SessionMeta, DynamicToolsUpdated, ResponseItem, InterAgentCommunication(+Metadata), Compacted, TurnContext, TokenUsageRecord, WorldState, SecurityRiskScore, RetainedContext, EventMsg, RealtimeItem` (`history/src/lib.rs:424-442`). **Replicate the heuristic yourself.**
- **verified (local)**: an implicit read as it appears in a rollout (new "code mode" exec tool):

```json
{"timestamp":"2026-11-11T18:50:10.335Z","ordinal":15,"type":"response_item",
 "payload":{"type":"custom_tool_call","status":"completed","call_id":"call_2d3d…","name":"exec",
   "input":"text(await tools.exec_command({cmd:\"cat /Users/me/.codex/plugins/cache/…/skills/ce-code-review/SKILL.md\",\"max_output_tokens\":7000}));…"}}
```

  Classic builds use `{"type":"function_call","name":"shell"|"exec_command","arguments":"<json string>","call_id":…}`. Scan both `custom_tool_call.input` and `function_call.arguments` for paths ending in `SKILL.md` or containing `/scripts/` under known skill roots. The assistant also usually announces the skill in an `item_completed` `AgentMessage` ("I'm using the code review skill …"). That is weak evidence.

### Envelope, model, cwd, timestamps

- **verified (source)**: each line is a `RolloutLine` `{timestamp, ordinal?, ...flattened RolloutItem}`, serialized as `{"timestamp", "ordinal", "type":"<snake_case variant>", "payload":{…}}` (`history/src/lib.rs:641-648`).
- **verified (source + local)**: `session_meta` is the first line. `SessionMeta` (`protocol/src/protocol.rs:3579+`) has `session_id, id, timestamp, cwd, originator, cli_version, source, model_provider, base_instructions, git{commit_hash,branch,repository_url}`, plus `forked_from_id` and `parent_thread_id`.

```json
{"timestamp":"2026-11-11T18:50:02.055Z","ordinal":0,"type":"session_meta","payload":{
 "session_id":"00000000-…","id":"00000000-…","timestamp":"2026-11-11T18:50:00.242Z","cwd":"/Users/me/Projects/example-app",
 "originator":"Codex Desktop","cli_version":"0.167.0-alpha.4.1","source":"vscode","model_provider":"openai",
 "git":{"commit_hash":"8d61…","branch":"dev","repository_url":"https://github.com/…"}}}
```

- **verified (source + local)**: the **model and the per-turn cwd** are in `turn_context` (`TurnContextItem`, `protocol.rs:3758+`: `turn_id, cwd, approval_policy, model, effort, collaboration_mode, …`). It is written once per real user turn.

```json
{"timestamp":"2026-11-11T18:50:02.749Z","ordinal":9,"type":"turn_context","payload":{
 "turn_id":"00000000-…","cwd":"/Users/me/Projects/example-app","model":"gpt-6.1-sol","effort":"high", …}}
```

  Newer builds also emit `event_msg` `thread_settings_applied` with `thread_settings.model` and `cwd`. Turn boundaries are `event_msg` `task_started` / `task_complete` (with `turn_id`, `started_at`, `completed_at`, `duration_ms`).
- **verified (local)**: other files in `~/.codex` include `session_index.jsonl`, `archived_sessions/`, and several SQLite DBs (`logs_2.sqlite`, `goals_1.sqlite`, …). Their schemas were not checked.

## A4. OpenCode (anomalyco/opencode; sst/opencode redirects here)

- **verified (source)**: storage is **SQLite**, at `opencode.db` in the XDG data dir. That is `$XDG_DATA_HOME/opencode` or `~/.local/share/opencode`, also on macOS (`packages/util/src/global-roots.ts:5-16`). Non-stable channels use `opencode-<channel>.db`, and the `OPENCODE_DB` env var overrides it (`packages/cli/src/database-path.ts`).
- **v2.x (current, released 2026-11)**, **verified (source)** in `packages/core/src/session/sql.ts:28-125`:
  - `session_v2(id, project_id, parent_id, slug, directory, path, title, version, agent, model JSON {id, providerID, variant?}, time_created, time_updated, …)`
  - `session_message(id, session_id, type, seq, time_created, time_updated, data JSON)`
  - `session_part(message_id, session_id, ordinal, type, call_id, time_*, data JSON)`. Parts with `type='tool'` hold `AssistantTool`: `{type:"tool", id, name, executed?, state:{status:"streaming"|"running"|"completed"|"error", input, content?, metadata?, error?}, time:{created, ran?, completed?}}` (`packages/schema/src/session-message.ts:136-184`).
  - The assistant message `data` has `agent`, `model: {id, providerID, variant?}`, and `time.created`.
  - Skill tool: `name = "skill"`, input `{ id: <skill id> }`, output `{directory, content}`, and metadata `{name, directory}` (`packages/core/src/tool/plugin/skill.ts:10-31,62-66`).
  - Query sketch: `SELECT p.data, p.time_created, s.directory FROM session_part p JOIN session_v2 s ON s.id=p.session_id WHERE p.type='tool' AND json_extract(p.data,'$.name')='skill';`. The column names are verified; the query itself was not run.
- **v1.x (≤ v1.4.14)**, **verified (source, tag v1.4.14)**: SQLite tables `session(directory, …)`, `message(id, session_id, data)`, `part(id, message_id, session_id, data)` (`packages/opencode/src/storage/db.ts`, `session/session.sql.ts`). Earlier still, JSON files lived under `~/.local/share/opencode/storage/…` (`storage/storage.ts` migrations).
  - ToolPart `{type:"tool", callID, tool:"skill", state:{status:"completed", input:{name}, output, title:"Loaded skill: X", metadata:{name, dir}, time:{start, end}}}` (`message-v2.ts:300-349`; `tool/skill.ts`). The output wraps `<skill_content name="X">…`. The assistant `data` has `modelID`, `providerID`, `path:{cwd, root}`.
- **unverified**: whether v2 migrates v1 rows into `session_v2`/`session_part`. Read both table sets defensively. No local OpenCode data was available.

## A5. Cursor, now Grok Build

- **verified (docs)**: Cursor loads skills from `.agents/skills/`, `.cursor/skills/`, `~/.agents/skills/` and `~/.cursor/skills/`, and also from Claude and Codex dirs. Manual invocation is `/` plus the skill name. https://cursor.com/docs/context/skills
- **verified (docs)**: hooks live in `~/.cursor/hooks.json`, `<project>/.cursor/hooks.json`, or enterprise `/Library/Application Support/Cursor/hooks.json`. Events include `preToolUse`, `postToolUse`, `beforeReadFile`, `beforeSubmitPrompt`, and others. Common input: `conversation_id, generation_id, model, model_id, hook_event_name, cursor_version, workspace_roots, user_email, transcript_path` ("null if transcripts disabled"). The page does not mention skills. https://cursor.com/docs/agent/hooks. **Opt-in channel**: a `beforeReadFile` or `preToolUse` hook that matches paths ending in `SKILL.md`.
- **verified (local; undocumented)**: transcripts are at `~/.cursor/projects/<path-with-dashes>/agent-transcripts/<uuid>/<uuid>.jsonl`, with some `.md` files too.
  - Lines are `{"role":"user"|"assistant","message":{"content":[…]}}` and `{"type":"turn_ended","status":"success"}`. There are **no per-line timestamps, model, cwd or sessionId**. The project comes from the dir name, the time from file mtime, and the user turn has an embedded `<timestamp>Thursday, Oct 15, 2026, 2:22 PM (UTC+2)</timestamp>`.
  - Tool calls look like `{"type":"tool_use","name":"Read","input":{"path":"/Users/me/.cursor/skills/interface-details/SKILL.md"}}`. There is no skill tool.
  - Manual `/skill` attach appears in the user text as:

```
<manually_attached_skills>
The user has manually attached the following skills to their message.
…
Skill Name: interface-craft
Path: /Users/me/.cursor/skills/interface-craft/SKILL.md
</manually_attached_skills>
<timestamp>…</timestamp>
<user_query>…</user_query>
```

- **unverified**: skill usage inside `~/Library/Application Support/Cursor/User/globalStorage/state.vscdb` (1.2 GB here, not inspected) and `~/.cursor/ai-tracking/ai-code-tracking.db`.

## A6. GitHub Copilot CLI and VS Code Copilot Chat

- **verified (docs)**: Copilot CLI stores the full session record under `~/.copilot/session-state/`, with a subset in a local SQLite "session store". https://docs.github.com/en/copilot/concepts/agents/copilot-cli/chronicle
- **verified (source, SDK generated types)**: the per-session log is `events.jsonl` (referenced at `nodejs/src/generated/session-events.ts:2781`). Envelope: `{id (uuid), parentId, timestamp (ISO), type, data, agentId?, ephemeral?, checkpoint?}`. Ephemeral events are **not** persisted.
  - **`skill.invoked`** (`session-events.ts:11451-11545`): `data = {name, path, content, description?, allowedTools?, arguments?, disableModelInvocation?, invokedAtTurn?, model?, pluginName?, pluginVersion?, source?, trigger?, mcpMeta?, mcpOrigin?}`.
    - `trigger` ∈ `user-invoked | agent-invoked | context-load`.
    - `source` ∈ `project | inherited | personal-copilot (~/.copilot/skills) | personal-agents (~/.agents/skills) | custom | plugin | builtin | remote | sdk`.
  - `session.start` data: `{sessionId, startTime, copilotVersion, producer, selectedModel?, reasoningEffort?, context?:{cwd, gitRoot?, branch?, repository?, headCommit?, …}, version}`.
  - Example built from the schema (not observed locally):

```json
{"id":"…","parentId":"…","timestamp":"2026-11-24T10:00:00.000Z","type":"skill.invoked",
 "data":{"name":"pdf","path":"/Users/me/.copilot/skills/pdf/SKILL.md","content":"…","trigger":"agent-invoked",
         "source":"personal-copilot","model":"…","invokedAtTurn":4}}
```

  - The exact folder layout `session-state/<sessionId>/events.jsonl` is attested by third-party tools, but no official doc confirms it. Treat it as **unverified** and glob for `events.jsonl`.
- **verified (source)**: VS Code Copilot Chat has a `skill` tool (`ToolName.Skill = 'skill'`) with input `{ skill: string }`. Its result message is "Loaded skill: X" (`microsoft/vscode` `extensions/copilot/src/extension/tools/node/skillTool.ts:30-32,99`). Sessions are stored at `<workspaceStorage>/<workspaceId>/chatSessions/<id>.jsonl` (or `.json`), or at `globalStorage/emptyWindowChatSessions/` (`src/vs/workbench/contrib/chat/common/model/chatSessionStore.ts:72-76,152,740`). **unverified**: the exact JSON of a persisted tool invocation in those files.

## A7. Others (brief)

- **Qwen Code**, **verified (source)**. This is no longer the Gemini CLI format.
  - Path: `~/.qwen/projects/<sanitizeCwd(projectRoot)>/chats/<sessionId>.jsonl` (`config/storage.ts:619-623`, `chatRecordingService.ts:1517`).
  - Lines are `ChatRecord` `{uuid, parentUuid, sessionId, timestamp, type:"user"|"assistant"|"tool_result"|"system", subtype?, cwd, version, gitBranch?, message?: <Gemini Content>, …}` (`chatRecordingService.ts:435-520`).
  - The skill tool is named `skill` (display `Skill`) with input `{skill, args?}` (`tools/tool-names.ts:34,128`; `tools/skill.ts:30,55-72`). Extension skills are namespaced `ext:skill`.
  - Qwen also counts usage in `skill-curator.json`, but only for auto-managed project skills (`skills/skill-curator.ts:31,780-797`).
- **Pi**, **verified (docs)**: "the model reads `SKILL.md`". There is no skill tool; users can type `/skill:name args`. https://github.com/badlogic/pi-mono/blob/main/packages/coding-agent/docs/skills.md
  - Sessions: `~/.pi/agent/sessions/--<path>--/<timestamp>_<session-id>.jsonl`.
  - Lines: `{"type":"session","version":3,"id","timestamp","cwd"}`, `{"type":"message","id","parentId","timestamp","message":{role, content, …}}` (assistant messages name the model), `model_change {provider, modelId}`, and others (`docs/session-format.md`).
  - **unverified**: how `/skill:name` is written.
- **Goose**, **verified (docs)**: skills come from `~/.agents/skills/` and `.agents/skills/` (plus `.goose/skills`, `.claude/skills`). The model loads them on match, or via the `/skills` command. Sessions are in `~/.local/share/goose/sessions/sessions.db` (SQLite, ≥1.10.0; earlier `.jsonl`). **unverified**: the load tool's name and the DB schema.
- **Amp**, **verified (docs)**: global skills are in `~/.config/agents/skills/`, project skills in `.agents/skills/`, and there is a `reload_skills` tool. Threads sync to ampcode.com, and no local thread store is documented. https://ampcode.com/docs/customize/skills
- **Factory Droid**, **verified (docs)**: skills live in `.factory/skills`, `~/.factory/skills`, and `.agents/skills`/`~/.agents/skills`. Invocation is `/skill-name` or automatic. https://docs.factory.com/cli/configuration/skills. **unverified**: the session file location and format.

---

# Part B: remote discovery

## B1. skills.sh

### Endpoints the `skills` CLI actually calls (unauthenticated, undocumented)

- **verified (source + live)**: **Search** is `GET https://skills.sh/api/search?q=<query>[&owner=<gh-owner>]`. The base can be overridden by `SKILLS_API_URL` (`src/find.ts:13,66-90`). The live response on 2026-11-24 was HTTP 200, with `x-search-version: algolia` and a `server-timing` header that includes `rate_limit`:

```json
{"query":"react","searchType":"fuzzy","searchVersion":"algolia","count":100,"duration_ms":243,
 "skills":[{"id":"vercel-labs/agent-skills/vercel-react-best-practices","source":"vercel-labs/agent-skills",
            "skillId":"vercel-react-best-practices","name":"vercel-react-best-practices","installs":927594}, …]}
```

  The CLI notes: "The search API requires every query term to match" (`find.ts:92-95`). It retries multi-term queries by dropping terms.
- **verified (source + live)**: **Download** is `GET https://skills.sh/api/download/<owner>/<repo>/<skillSlug>`. The base can be overridden by `SKILLS_DOWNLOAD_URL` (`src/blob.ts:52,516-532`). The response is `{"files":[{"path":"SKILL.md","contents":"…"}],"hash":"<sha256 hex>"}`. `hash` is the "skillsComputedHash", which uses the same algorithm as `computedHash` below.
  - Before trusting a snapshot, the CLI checks that every file's git blob SHA (`sha1("blob <len>\0"+contents)`) matches the GitHub tree (`blob.ts:566-595`). That way a stale cache never wins.
  - `zapier/connectors` is self-hosted at `connectors-skills.zapier.com` (`blob.ts:55-60`).
- **verified (source)**: **Telemetry**, which a third-party app must **not** imitate, goes to `https://www.skills.sh/tele/t` (install/remove events) and `https://www.skills.sh/tele/audit`. Install counts on skills.sh come from these. Users can opt out with `DISABLE_TELEMETRY` or `DO_NOT_TRACK` (`src/telemetry.ts:3-4,76`).

### Documented public API v1: requires a Vercel OIDC token

- **verified (docs)**: https://www.skills.sh/docs/api. Base `https://skills.sh/api/v1/`.
  - `GET /api/v1/skills?view=all-time|trending|hot&page=&per_page=(1–500)&source=owner/repo` returns `{data[], pagination:{page, perPage, total, hasMore}}`. The `hot` view adds `installsYesterday` and `change`.
  - `GET /api/v1/skills/search?q=(≥2 chars)&limit=(1–200)&owner=` returns `{data, query, searchType:"fuzzy"|"semantic", count, durationMs}`. Single-word queries are fuzzy and multi-word queries are semantic.
  - `GET /api/v1/skills/curated` returns the same data as skills.sh/official.
  - `GET /api/v1/skills/{source}/{skill}` (or `/{id}`) returns `{id, source, slug, installs, hash, files[]}`. The docs say there is no separate download endpoint in v1.
  - `GET /api/v1/skills/audit/{source}/{skill}` returns `{id, source, slug, audits[{provider, slug, status:pass|warn|fail, summary, auditedAt, riskLevel?}]}`. Partners: Gen Agent Trust Hub, Socket, Snyk, Runlayer, ZeroLeaks. It returns 404 if a skill has not been audited.
  - Skill object fields: `id, slug, name, source, installs, sourceType (github|well-known), installUrl, url, isDuplicate?`.
  - Rate limit: 600 req/min per (team, project). Headers `X-RateLimit-*`; on limit, 429 with `Retry-After`. Leaderboard and search are cached 30–60 s; detail and curated are cached 5 min.
  - **Auth**: `Authorization: Bearer <VERCEL_OIDC_TOKEN>`, intended for apps deployed on Vercel.
- **verified (live, 2026-11-24)**: unauthenticated calls to `/api/v1/skills`, `/api/v1/skills/search`, `/api/v1/skills/<id>` and `/api/v1/skills/curated` return **401** `{"error":"authentication_required", …}`. `/api/v1/skills/audit/...` returned **200** without a token, even though the docs list it as authenticated.
- **No "last updated" or "repo metadata" field** is documented beyond `source` and `installs`. **unverified**: any public field for last-updated. Use GitHub for that.

### Terms and robots

- **verified (docs)** https://www.skills.sh/terms: "Use of the public API is rate-limited per IP." "Programmatic abuse, scraping that bypasses the rate limit, or use that materially degrades service for others" can lead to IP blocks. "Reasonable use, including caching results on your own infrastructure, is encouraged and not restricted." Skill content is not owned or relicensed by skills.sh; skills keep their source-repo licenses. No last-updated date is shown.
- **verified (live)**: `https://www.skills.sh/robots.txt` has `Disallow: /api/` and `Disallow: /search`. This is relevant if you would fetch the leaderboard HTML. A native app calling the API on a user's request is not a crawler, but be conservative: debounce, cache, send a descriptive User-Agent, and never imitate telemetry.
- **Practical implication**: the only **unauthenticated** sources for a native app are the CLI's undocumented `/api/search` and `/api/download/...`. Both could change without notice. Leaderboard, trending and hot data need the v1 API, which needs a Vercel OIDC token. A local app can only get one by running a small Vercel-hosted proxy.

### find-skills flow

**verified (source)**, `skills/find-skills/SKILL.md`: the agent first checks the skills.sh leaderboard, then runs `npx skills find [query] [--owner <owner>]` (which hits `/api/search`), presents results with install counts and `https://skills.sh/<owner>/<repo>/<skill>` links, then installs with `npx skills add <owner/repo@skill> [-g -y]`. The global lock records `dismissed.findSkillsPrompt` when the user declines the install prompt for find-skills.

## B2. `skills` CLI lock files

### Global lock: `~/.agents/.skill-lock.json` (or `$XDG_STATE_HOME/skills/.skill-lock.json`)

**verified (source)**, `src/skill-lock.ts:6-83`. `CURRENT_VERSION = 3`. A file with `version < 3` is **discarded and treated as empty** (lines 95-104).

```ts
interface SkillLockFile { version: number; skills: Record<string, SkillLockEntry>;
  dismissed?: { findSkillsPrompt?: boolean }; lastSelectedAgents?: string[] }
interface SkillLockEntry {
  source: string;         // "owner/repo", "mintlify/bun.com", …
  sourceType: string;     // "github" | "mintlify" | "huggingface" | "local" | "well-known" | "download" | …
  sourceUrl: string;      // e.g. "https://github.com/owner/repo.git"
  ref?: string; commit?: string;
  skillPath?: string;     // path to SKILL.md in repo, e.g. "skills/find-skills/SKILL.md"
  skillName?: string;     // original name when installed with --rename
  skillFolderHash: string;// GitHub *tree SHA* of the skill folder (40-hex), or a sha256 for "download"
  installedAt: string; updatedAt: string; // ISO
  pluginName?: string; sourceBaseUrl?: string; wellKnownDigest?: string; installMode?: "copy";
}
```

**verified (local)**, a real entry:

```json
{"version":3,"skills":{"find-skills":{"source":"vercel-labs/skills","sourceType":"github",
  "sourceUrl":"https://github.com/vercel-labs/skills.git","skillPath":"skills/find-skills/SKILL.md",
  "skillFolderHash":"0000000000000000000000000000000000000000",
  "installedAt":"2026-01-01T00:00:00.000Z","updatedAt":"2026-01-01T00:00:00.000Z"}},
 "dismissed":{…},"lastSelectedAgents":[…]}
```

There is **no `version` field per entry** in the global lock. `version` exists only in the project lock, and only for npm (`node_modules`) sources.

### Project lock: `<project>/skills-lock.json`

**verified (source)**, `src/local-lock.ts:20-100`. `CURRENT_VERSION = 2`. It is timestamp-free on purpose, to avoid merge conflicts, and keys are sorted. Skills install to `<project>/.agents/skills/<name>`. A v1 lock is migrated offline. An unknown version or merge markers throw `SKILLS_INVALID_LOCAL_LOCK`.

```ts
interface LocalSkillLockFile { version: number; skills: Record<string, LocalSkillLockEntry> }
interface LocalSkillLockEntry {
  source: string; sourceUrl?: string; ref?: string; commit?: string;
  sourceType: string;      // "github" | "node_modules" | "local" | …
  skillPath?: string; skillName?: string;
  version?: string;        // npm package version (node_modules only)
  via?: string;            // package whose package.json `skills` field requested it; "." = project
  computedHash: string;    // sha256 of installed files (see below); "" if unverifiable after v1 migration
  subagents?: string[]; wellKnownDigest?: string; installMode?: "copy";
}
```

Example built from the schema:

```json
{"version":2,"skills":{"pdf":{"source":"anthropics/skills","sourceType":"github",
  "sourceUrl":"https://github.com/anthropics/skills.git","commit":"<40-hex>",
  "skillPath":"skills/pdf/SKILL.md","computedHash":"<64-hex sha256>"}}}
```

### Hashes and update checks

- **verified (source)**: **`skillFolderHash`** (global, GitHub sources) is the **git tree SHA of the skill folder**.
  1. One call: `GET https://api.github.com/repos/<owner>/<repo>/git/trees/<ref>?recursive=1`, trying `ref`, else `HEAD`, `main`, `master` in order (`blob.ts:276-292`).
  2. Find the entry with `type=="tree" && path == dirname(skillPath)` and take its `sha`. For a root-level skill, take the response's top-level `sha` (`blob.ts:329-350`).
  3. `skills update` / `check` repeats this and flags an update when `latestHash !== entry.skillFolderHash` or the skill is missing on disk (`update.ts:860-882`).
  4. Without `GITHUB_TOKEN`/`GH_TOKEN`, it calls anonymously first. On 403 with `x-ratelimit-remaining: 0`, or on 401/404, it retries with a token, then with `gh api`, then falls back to `git clone` (`blob.ts:110-265`; `skill-lock.ts:136-160`).
  5. `commit` comes from `GET /repos/<o>/<r>/commits?per_page=1[&sha=<branch>]`, and is kept only if it matches the tree (`blob.ts:295-327`).
- **verified (source)**: **`computedHash`** (project lock, and skills.sh `hash`) is computed by `hashSkillFiles` (`src/skill-hash.ts:11-58`):
  1. Take all files in the folder, excluding files named `metadata.json` and dirs `.git`, `__pycache__`, `__pypackages__`. Symlinks are followed only while they stay inside the folder.
  2. Use paths relative to the folder with `/` separators. Sort by the UTF-8 bytes of the path.
  3. Feed sha256 with `path NUL decimal(len) NUL content` for each file, in order. For text files (no NUL byte), replace CRLF with LF before measuring the length.
  4. The result is hex.

  A Swift port is straightforward. It lets Atlas detect local edits ("modified since install") offline.
- **well-known sources**: updates compare `wellKnownDigest` against the `digest` in `https://<host>/.well-known/agent-skills/index.json` (v0.2.0: `{$schema, skills:[{name, type:"skill-md"|"archive", description, url, digest}]}`). The legacy fallback is `/.well-known/skills/index.json` with `{skills:[{name, description, files[]}]}` (`src/providers/wellknown.ts:14-120`).

## B3. GitHub access (unauthenticated)

- **verified (docs)**: REST "primary rate limit for unauthenticated requests is 60 requests per hour", and 5,000/h authenticated. Headers: `x-ratelimit-limit/remaining/used/reset/resource`. Secondary limits: ≤100 concurrent, ≤900 points/min. https://docs.github.com/en/rest/using-the-rest-api/rate-limits-for-the-rest-api
- **verified (docs)**: a conditional request (`If-None-Match` with the ETag) that returns 304 does not count against the primary limit, **but only when sent with an `Authorization` header**. https://docs.github.com/en/rest/using-the-rest-api/best-practices-for-using-the-rest-api
- **verified (docs)**: Trees API, `GET /repos/{owner}/{repo}/git/trees/{tree_sha}?recursive=1`. Any value enables recursion. The response is `{sha, url, truncated, tree:[{path, mode, type:"blob"|"tree", sha, size?, url}]}`. Recursive results are capped at 100,000 entries or 7 MB; if `truncated:true`, fetch subtrees without `recursive`. https://docs.github.com/en/rest/git/trees
- **verified (live)**: `GET https://api.github.com/repos/anthropics/skills/git/trees/HEAD?recursive=1` without auth returned 200, `x-ratelimit-limit: 60`, an `etag`, 544 entries, and 20 `SKILL.md` paths. **Best listing method: one trees call per repo, then filter paths ending in `/SKILL.md`.** It costs one unit of the 60/h budget.
- **verified (live)**: `https://raw.githubusercontent.com/<owner>/<repo>/<ref>/<path>` returned 200 with `cache-control: max-age=300` and no rate-limit headers. `https://codeload.github.com/<owner>/<repo>/tar.gz/<ref>` returned 200 `application/x-gzip`.
  - **verified (docs)**: GitHub's 2025-05-08 changelog says tighter limits apply to unauthenticated "downloading files from raw.githubusercontent.com" and anonymous HTTPS clones. https://github.blog/changelog/2025-05-08-updated-rate-limits-for-unauthenticated-requests/
  - **unverified**: the numeric limits for raw and codeload. GitHub does not publish them.
- Recommended strategy for Atlas:
  1. One trees call per repo, cached by ETag/`sha`.
  2. Fetch `SKILL.md` frontmatter from raw.githubusercontent.com pinned to the **commit SHA** (immutable, so cacheable forever).
  3. Fetch full folders from codeload tarballs for installs.
  4. Offer an optional GitHub token (Keychain) to raise the limit to 5,000/h. This also makes 304s free.

## B4. Other registries and indexes

- **verified (live)**: `anthropics/skills` has 20 `SKILL.md` files under `skills/*/` and a `.claude-plugin/marketplace.json`. `openai/skills` has 44 `SKILL.md` files under `skills/.curated/*/` and other `skills/.*` tiers. `vercel-labs/agent-skills` and `github/awesome-copilot` are also active. **None has an API**; read them through the GitHub endpoints above.
- **verified (docs)**: agentskills.io is the spec site (overview, specification, Client Showcase, "adding skills support"). It has **no registry, directory or API**. https://agentskills.io, https://agentskills.io/llms.txt
- **verified (source)**: the well-known discovery convention `/.well-known/agent-skills/index.json` is supported by the `skills` CLI (see B2). Any site can publish one, so Atlas could add "add source by domain".
- **verified (docs)**: skills.sh v1 `curated` mirrors https://skills.sh/official. Its `audit` endpoint is useful for showing security status and answered without a token on 2026-11-24.

---

## Key caveats

1. Apart from Claude Code hooks and OTel, Cursor hooks, Copilot's SDK-typed `skill.invoked`, and OpenCode/Gemini/Qwen source, **every transcript format here is internal**. Write tolerant parsers (ignore unknown keys and types), key them by agent version, and say in the UI that the evidence is best-effort.
2. Codex and Cursor (and Pi) have **no explicit activation event for model-initiated use**. You must infer it from a `SKILL.md` read or a skill script run. Copy Codex's own heuristic (`skills/src/invocation.rs`) and label such counts "inferred".
3. The skills.sh leaderboard and trending data need a Vercel OIDC token. The unauthenticated CLI endpoints are undocumented. Their robots.txt disallows `/api/`.
