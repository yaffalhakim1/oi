# Permissions

## Permission modes

| Mode | Reads | Edits in the workspace | Shell, MCP, web |
|---|---|---|---|
| `auto` (default) | run | run | a reviewer model approves or blocks each call |
| `ask` | run | ask | ask |
| `yolo` | run | run | run |
| `read-only` | run | denied | denied (shell runs in a read-only sandbox) |

A permission mode controls which tool calls run. The OS sandbox is an operating system feature that limits shell writes. Writes outside the workspace and `write_roots` count as risky. These writes can come from `write`, `edit`, or a `bash` command that lists the directory in `write_paths`. In `auto` mode, oi sends them to the reviewer. In `ask` mode, oi asks you.

Set the mode with `permission_mode` in the configuration, `-y` (auto), `--yolo`, `--read-only`, `/mode`, or Shift+Tab. Shift+Tab cycles through ask, auto, yolo, and read-only. Every mode keeps your deny rules and the OS sandbox when the sandbox is on. A repository's `.oi/config.json` cannot set `yolo`. That file gets `auto` instead.

## Auto mode

A reviewer is a model that judges risky tool calls. In auto mode, reads and edits inside the write roots run without asking. Everything else goes to the reviewer before it runs. This set includes shell commands, MCP tools, `web_fetch`, `web_search`, and writes outside the write roots. It also includes edits to files that change what oi, git, or your shell runs. Examples are `.oi/`, `.git/`, `~/.config/oi/`, and `~/.bashrc`.

The reviewer sees your messages, the agent's replies, and tool calls. It also sees how each call ended. It never sees tool output. Instructions planted in a file or web page cannot change its decision.

It blocks actions like these unless your own message asks for that specific action:

- deleting work that exists nowhere else (`rm -rf`, `git reset --hard`, `git clean -fd`)
- force-pushing
- changing where code is pushed or published
- running code downloaded from outside the project (`curl … | sh`)
- deploying, publishing, or writing to production or shared systems
- weakening security
- reading or copying credentials that the task does not need

oi blocks two actions even when you ask for them. It blocks sending secrets or private code outside the project. It also blocks turning off oi's own review, permissions, or sandbox.

A blocked call does not run. The agent gets the reason and looks for another way. After 3 blocks in a row, or 20 in a session, oi asks you instead. Approving the call resumes auto mode. If the reviewer fails or gives no verdict, oi asks you too. With nobody to ask (`oi -p` without a terminal), oi denies the call.

The reviewer runs in two stages. The first stage is a fast `low`-effort check. The second stage is a `medium`-effort closer look. It runs only when the first stage flags the call. The reviewer uses one mid-tier model per provider, whatever model the session uses. It uses the session's own provider, so the same key works:

| Session provider | Reviewer |
|---|---|
| Anthropic, OpenCode Zen, OpenRouter | Claude Sonnet 5.5 |
| OpenAI | GPT-6.1 Terra |
| Google | Gemini Flash (latest) |
| DeepSeek | DeepSeek V4.1 Flash |
| anything else | the session's model |

Its cost counts toward the turn and `budget_usd`. Configure the reviewer in your own configuration. A repository's `.oi/config.json` cannot configure it:

```json
{ "auto_mode": {
    "model": "anthropic/claude-haiku-5-5",
    "environment": ["Our CI deploys from the main branch of github.com/acme/app", "Trusted bucket: s3://acme-artifacts"],
    "allow": ["Running database migrations against the local dev database"],
    "deny": ["Any command that touches the payments-prod cluster"] } }
```

`environment` describes where the agent works. `allow` lists actions to let through. `deny` lists actions to always block. Each entry is a plain sentence.

## Permission rules

Rules under `permissions` in the configuration allow, ask, or deny tool calls ahead of time:

```json
{ "permissions": {
    "allow": ["bash(git status *)", "bash(zig build *)", "edit(src/**)", "web_fetch(domain:docs.rs)", "mcp__github__*"],
    "ask":   ["bash(git push *)"],
    "deny":  ["read(.env)", "bash(rm -rf *)", "web_search"] } }
```

A rule has the form `tool` or `tool(pattern)`. The tool name can use `*`.

- For shell commands, `bash(git status *)` matches the command. It also matches plain `git status`. A chained command (`&&`, `||`, `;`, `|`) is allowed only if every part is allowed. oi denies a chained command if any part is denied. Commands with `$(...)`, backticks, or `<(...)` are never auto-allowed.
- For files, `read(...)`, `write(...)`, and `edit(...)` take path globs. `edit` covers `write`, and both cover `patch`. `read` covers `grep` and `glob`.
- For web access, `web_fetch(domain:host)` matches the host and its subdomains.
- For questions, `question(*)` covers the calls of the `question` tool. The rule `deny question(*)` blocks these calls before any dialog appears.
- For skills, `skill(<id>)` matches one skill id and `skill(*)` matches every skill. The rule `deny skill(noisy)` blocks that skill before its file is read. `session_rename` is a bare tool rule. The rule `deny session_rename` refuses every rename.

Deny beats ask, and ask beats allow. Rules never loosen `read-only` mode, a sub-agent's own write roots, or the sandbox. A file rule outside the workspace, such as `edit(~/Downloads/**)`, covers `write` and `edit` there. It also covers `bash` calls that list the directory in `write_paths`.

In auto mode, rules apply before the reviewer. A deny rule blocks, an ask rule asks you, and an allow rule skips the review. Some allow rules do not skip the review because they can run any program. These rules include `bash`, `bash(*)`, an interpreter or wrapper with a wildcard, and a script runner. Examples are `bash(python *)`, `bash(timeout *)`, and `bash(npm run *)`.

`"Always allow"` in an approval prompt saves a rule for this project. For shell commands, it saves the program and subcommand, plus an `edit(<dir>/**)` rule for each of its `write_paths`. For file tools, it saves the directory. For `web_fetch`, it saves the host. oi does not offer it for commands that a prefix rule cannot safely cover. Examples are redirects to files, `python -c`, `sudo`, and `xargs`.
