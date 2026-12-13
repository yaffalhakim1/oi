---
title: Permission rules
summary: Allow, ask, and deny rules for tools and paths.
order: 8
---

Allow, ask, and deny rules refine the permission mode, before the reviewer model
sees anything.

## Effects

| Effect | Result |
| --- | --- |
| `allow` | Run the call without asking. |
| `ask` | Ask you, as the mode would. |
| `deny` | Refuse the call. |

## Syntax

A rule is `tool` or `tool(spec)`. The tool name may use `*`.

| Rule | Matches |
| --- | --- |
| `bash(git status *)` | A shell command. The pattern also matches the bare `git status`. |
| `bash(rm -rf *)` | Any command starting with `rm -rf `. |
| `read(.env)` | A read of `.env`, relative to the working folder. |
| `edit(src/**)` | A write or edit under `src\`. `edit` covers `write`. |
| `read(src/**)` | Reads, plus `grep` and `glob`, under `src\`. |
| `web_fetch(domain:docs.rs)` | The host and its subdomains. |
| `web_search` | The bare tool name. |
| `mcp__github__*` | Any tool from that MCP server. |

Shell rules have three more rules.

- A compound command splits on `&&`, `||`, `;`, `|`, and newlines. Allow applies
  only when every part matches. A denied part denies the whole command.
- A command with `$(...)`, backticks, or `<(...)` is never auto-allowed. It can
  still be denied.
- A path rule outside the workspace, such as `edit(C:\Users\you\Downloads\**)`,
  also covers `bash` calls that list that folder in `write_paths`.

## Precedence

1. `deny`
2. `ask`
3. `allow`
4. The permission mode

A deny rule blocks even in `yolo` mode. A rule never loosens `read-only` mode, a
sub-agent's ceiling, the OS sandbox, or the write roots.

In auto mode, an allow rule skips the reviewer. Rules that would let any program
run do not skip it: `bash`, `bash(*)`, `bash(python *)`, `bash(timeout *)`, or
`bash(npm run *)`.

## Where rules live

| Location | Written by | Trusted |
| --- | --- | --- |
| `permissions` in `config.json` | You | Yes |
| `permissions` in `.oi\config.json` | The repository | No, shown with a note |
| An entry in `projects.json` | `oi rules --project`, the API with `cwd`, "always allow" | Yes |

```json
{ "permissions": {
    "allow": ["bash(git status *)", "bash(zig build *)", "edit(src/**)", "web_fetch(domain:docs.rs)"],
    "ask":   ["bash(git push *)"],
    "deny":  ["read(.env)", "bash(rm -rf *)"] } }
```

Rules from a repository's `.oi\config.json` cannot approve that repository's own
hooks. A project rule stores its path patterns relative to the project folder, so
a moved checkout still matches.

## Add a rule

In the TUI:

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

`--project <dir>` writes that folder's entry in `projects.json`. Without it, the
rule goes to your user config. The rule text may contain spaces, and `--project`
must be absolute or start with `~`.

Over HTTP:

| Method | Path | Body | Response |
| --- | --- | --- | --- |
| `GET` | `/v1/permissions/rules` | none | `{rules:[{effect,rule,tool,spec,trusted}]}` |
| `POST` | `/v1/permissions/rules` | `{effect,rule,scope?,cwd?}` | `201 {effect,rule,scope,saved_to}` |
| `DELETE` | `/v1/permissions/rules` | `{effect,rule,scope?,cwd?}` | `{removed,live,saved_to}` |

`effect` is `allow`, `ask`, or `deny`. `scope` is `user` or `project`. With no
scope, a `cwd` makes it a project rule and no `cwd` makes it a user rule. A
project rule needs an absolute `cwd` that is a folder.

```powershell
$secret = Get-Content "$env:USERPROFILE\.local\share\oi\secret"
'{"effect":"deny","rule":"bash(echo *)","cwd":"C:\\src\\app"}' | curl.exe -s -u "oi:$secret" -H "content-type: application/json" -d "@-" http://127.0.0.1:4173/v1/permissions/rules
```

A bad rule answers `400`. A duplicate add changes nothing and answers `201`.
`DELETE` answers `404` when neither the live set nor the file held the rule. A
rule added over HTTP is loaded from the file at the next daemon start.

## What a denial shows

```text
permission denied: denied by permission rule bash(echo *)
```

The message names the exact rule, so the fix is visible. Remove or relax that rule
to let the call run.

## Always allow

Answering `a` at an approval prompt saves a project rule: the program and
subcommand for a shell command (plus an `edit(<dir>/**)` rule for each
`write_paths` entry), the folder for a file tool, or the host for `web_fetch`. oi
does not offer it for commands a prefix rule cannot cover safely, such as
redirects to files, `python -c`, `sudo`, or `xargs`.
