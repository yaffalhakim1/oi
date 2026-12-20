---
title: Permission rules
summary: Allow, ask, and deny rules for tools and paths.
order: 12
---

A permission mode sets the default answer for every tool call. Permission
rules refine that default for one tool or one path. The rules apply before the
reviewer model sees a call.

## Modes

| Mode | Reads | Edits in the workspace | Shell, MCP, web |
| --- | --- | --- | --- |
| `auto` (default) | Run | Run | A reviewer model approves or blocks each call. |
| `ask` | Run | Ask | Ask |
| `yolo` | Run | Run | Run |
| `read-only` | Run | Denied | Denied. Shell runs in a read-only sandbox. |

Set the mode with `permission_mode`, `-y` (auto), `--yolo`, `--read-only`,
`/mode`, or `shift+tab`, which cycles ask, auto, yolo, read-only. Every mode
keeps your deny rules and the OS sandbox when it is on. A repository's
`.oi\config.json` cannot set `yolo`: the server uses `auto` instead.

## Effects

| Effect | Result |
| --- | --- |
| `allow` | Run the call without asking. |
| `ask` | Ask you, the same way that the mode asks. |
| `deny` | Refuse the call. |

A deny rule blocks even in `yolo` mode. A rule never loosens `read-only` mode, a sub-agent ceiling, the OS sandbox, or
the write roots.

## Syntax

A rule is `tool` or `tool(spec)`. The tool name may use `*`.

| Rule | Matches |
| --- | --- |
| `bash(git status *)` | A shell command. The pattern also matches the bare `git status`. |
| `bash(rm -rf *)` | Any command that starts with `rm -rf `. |
| `read(.env)` | A read of `.env`, relative to the working folder. |
| `edit(src/**)` | A write or edit under `src\`. `edit` covers `write`. |
| `read(src/**)` | Reads, plus `grep` and `glob`, under `src\`. |
| `web_fetch(domain:docs.rs)` | The host and its subdomains. |
| `web_search` | The bare tool name. |
| `mcp__github__*` | Any tool from that MCP server. |
| `question(*)` | Calls of the `question` tool. |
| `skill(noisy)` | One skill id. `skill(*)` matches every skill. |
| `session_rename` | Every rename call. |

Shell rules have three more rules:

- A compound command splits on `&&`, `||`, `;`, `|`, and newlines. Allow
  applies only when every part matches. A denied part denies the whole
  command.
- A command with `$(...)`, backticks, or `<(...)` is never auto-allowed. The
  command can still be denied.
- A path rule outside the workspace, such as `edit(C:\Users\you\Downloads\**)`,
  also covers `bash` calls that list that folder in `write_paths`.

## Precedence

1. `deny`
2. `ask`
3. `allow`
4. The permission mode

In auto mode, an allow rule skips the reviewer. Rules that let any program run
do not skip the reviewer: `bash`, `bash(*)`, `bash(python *)`,
`bash(timeout *)`, or `bash(npm run *)`.

## Where rules live

| Location | Written by | Trusted |
| --- | --- | --- |
| `permissions` in `config.json` | You | Yes |
| `permissions` in `.oi\config.json` | The repository | No, shown with a note |
| An entry in `projects.json` | `oi rules --project`, the API with `cwd`, or "always allow" | Yes |

```json
{ "permissions": {
    "allow": ["bash(git status *)", "bash(zig build *)", "edit(src/**)", "web_fetch(domain:docs.rs)"],
    "ask":   ["bash(git push *)"],
    "deny":  ["read(.env)", "bash(rm -rf *)"] } }
```

Rules from a repository's `.oi\config.json` cannot approve that repository's
own hooks. A project rule stores its path patterns relative to the project
folder, so a moved checkout still matches.

## Add a rule

In the terminal UI:

```text
/rules
/rules add allow "edit(src/**)"
/rules add deny "bash(rm -rf *)"
/rules remove ask "bash(git push *)"
```

From the CLI:

```powershell
oi rules
oi rules add deny "bash(rm -rf *)"
oi rules add allow "edit(src/**)" --project "$PWD"
oi rules remove deny "bash(rm -rf *)"
```

`--project <dir>` writes that folder's entry in `projects.json`. Without it,
the rule goes to your user configuration. The rule text can contain spaces, and
`--project` must be absolute or start with `~`.

Over HTTP:

| Method | Path | Body | Response |
| --- | --- | --- | --- |
| `GET` | `/v1/permissions/rules` | none | `{rules:[{effect,rule,tool,spec,trusted}]}` |
| `POST` | `/v1/permissions/rules` | `{effect,rule,scope?,cwd?}` | `201 {effect,rule,scope,saved_to}` |
| `DELETE` | `/v1/permissions/rules` | `{effect,rule,scope?,cwd?}` | `{removed,live,saved_to}` |

`effect` is `allow`, `ask`, or `deny`. `scope` is `user` or `project`. With no
scope, a `cwd` makes the rule a project rule, and no `cwd` makes it a user
rule. A project rule needs an absolute `cwd` that is a folder.

```powershell
$secret = Get-Content "$env:USERPROFILE\.local\share\oi\secret"
'{"effect":"deny","rule":"bash(echo *)","cwd":"C:\\src\\app"}' | curl.exe -s -u "oi:$secret" -H "content-type: application/json" -d "@-" http://127.0.0.1:4173/v1/permissions/rules
```

A bad rule answers `400`. A duplicate add changes nothing and answers `201`.
`DELETE` answers `404` when neither the live set nor the file held the rule. A
rule added over HTTP applies to the next tool call, and the next daemon start
loads it from the file.

## What a denial shows

```text
permission denied: denied by permission rule bash(echo *)
```

The message names the exact rule, so the fix is visible. Remove or relax that
rule to let the call run.

## Always allow

Answering `a` at an approval prompt saves a project rule. For a shell command,
the rule holds the program and the subcommand, plus an `edit(<dir>/**)` rule
for each `write_paths` entry. For a file tool, the rule holds the folder. For
`web_fetch`, the rule holds the host.

oi does not offer "always allow" for commands that a prefix rule cannot cover
safely, such as redirects to files, `python -c`, `sudo`, or `xargs`.

## Auto mode

In auto mode, reads and edits inside the write roots run without asking.
Everything else goes to a reviewer model before it runs:

- Shell commands, MCP tools, `web_fetch`, and `web_search`.
- Writes outside the write roots.
- Edits to files that change what oi, git, or your shell runs, such as
  `.oi\`, `.git\`, `~\.config\oi\`, and `~\.bashrc`.

The reviewer sees your messages, the agent's replies and tool calls, and how
each call ended. The reviewer never sees tool output, so instructions in a file
or a web page cannot direct it.

The reviewer blocks actions like these unless your own message asks for the
specific action:

- Deleting work that exists nowhere else, such as `rm -rf`, `git reset --hard`,
  or `git clean -fd`.
- Force-pushing, or changing where code is pushed or published.
- Running code downloaded from outside the project, such as `curl ... | sh`.
- Deploying, publishing, or writing to production or shared systems.
- Weakening security, or reading and copying credentials that the task does
  not need.

The reviewer blocks sending secrets or private code outside the project, and
turning off oi's own review, permissions, or sandbox, even when you ask.

A blocked call does not run. The agent gets the reason and looks for another
way. After 3 blocks in a row, or 20 in a session, oi asks you instead.
Approving the call resumes auto mode. If the reviewer fails or gives no
verdict, oi asks you too. With no terminal to ask, as in `oi -p`, the call is
denied.

The reviewer runs in two stages: a fast `low`-effort check, then a
`medium`-effort check only when the first stage flags the call. It runs on one
mid-tier model per provider, not on the session model, so the same key works.
Its cost counts toward the turn and `budget_usd`.

| Session provider | Reviewer |
| --- | --- |
| Anthropic, OpenCode Zen, OpenRouter | Claude Sonnet 5.5 |
| OpenAI | GPT-6.1 Terra |
| Google | Gemini Flash (latest) |
| DeepSeek | DeepSeek V4.1 Flash |
| Anything else | The session model |

Configure the reviewer in your own configuration. A repository configuration
file cannot change it.

```json
{ "auto_mode": {
    "model": "anthropic/claude-haiku-5-5",
    "environment": ["Our CI deploys from the main branch of github.com/acme/app", "Trusted bucket: s3://acme-artifacts"],
    "allow": ["Running database migrations against the local dev database"],
    "deny": ["Any command that touches the payments-prod cluster"] } }
```

`environment` describes where the agent works. `allow` lists actions to let
through, and `deny` lists actions to block. Each entry is a plain sentence.
