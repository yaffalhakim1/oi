---
title: Permission rules
summary: Allow, ask, and deny rules for tools and paths.
order: 7
---

Permission rules refine the permission mode. They allow a call ahead of time, ask
you every time, or deny it outright. A rule works before the reviewer model sees
anything, and it is active on the next tool call.

## The three effects

| Effect | Result |
| --- | --- |
| `allow` | Run the call without asking. |
| `ask` | Ask you, as the mode would. |
| `deny` | Refuse the call. |

## Rule syntax

A rule is `tool` or `tool(spec)`. The tool name may use `*`.

| Rule | Matches |
| --- | --- |
| `bash(git status *)` | A shell command. The pattern also matches the bare `git status`. |
| `bash(rm -rf *)` | Any command starting with `rm -rf `. |
| `read(.env)` | A read of `.env`, relative to the working directory. |
| `edit(src/**)` | A write or edit under `src/`. `edit` covers `write`. |
| `read(src/**)` | Reads, and also `grep` and `glob`, under `src/`. |
| `web_fetch(domain:docs.rs)` | The host and its subdomains. |
| `web_search` | The bare tool name. |
| `mcp__github__*` | Any tool from that MCP server. |

Shell rules have extra behaviour.

- Compound commands split on `&&`, `||`, `;`, `|`, and newlines. An allow rule
  applies only when every part matches. A denied part denies the whole command.
- A command with `$(...)`, backticks, or `<(...)` is never auto-allowed. It can
  still be denied.

Path rules outside the workspace, such as `edit(~/Downloads/**)`, also cover
`bash` calls that list that directory in `write_paths`.

## Precedence

Strongest first:

1. `deny`
2. `ask`
3. `allow`
4. The permission mode

A deny rule blocks even in `yolo` mode. A rule never loosens `read-only` mode, a
sub-agent's ceiling, the OS sandbox, or the write roots.

In auto mode, an allow rule skips the reviewer. Rules that would let any program
run do not skip it: `bash`, `bash(*)`, an interpreter or wrapper with a wildcard
(`bash(python *)`, `bash(timeout *)`), or a script runner (`bash(npm run *)`).

## Where rules live

| Location | Written by | Trusted |
| --- | --- | --- |
| `permissions` in `~/.config/oi/config.json` | You | Yes |
| `permissions` in `<project>/.oi/config.json` | The repository | No, shown with a note |
| That project's entry in `projects.json` | `oi rules --project`, `POST /v1/permissions/rules` with `cwd`, "always allow" | Yes |

The three lists are `allow`, `ask`, and `deny`:

```json
{ "permissions": {
    "allow": ["bash(git status *)", "bash(zig build *)", "edit(src/**)", "web_fetch(domain:docs.rs)"],
    "ask":   ["bash(git push *)"],
    "deny":  ["read(.env)", "bash(rm -rf *)"] } }
```

Rules from a project's shared `.oi/config.json` are marked untrusted. They cannot
approve the repository's own hooks.

A project rule stores its path patterns relative to the project directory, so the
rule survives a moved checkout.

## From the TUI

```
/rules
/rules add allow "edit(src/**)"
/rules add deny "bash(rm -rf *)"
/rules remove ask "bash(git push *)"
```

`/rules` with no argument lists the saved rules. An add writes the file that owns
the rule and edits the live set at once.

## From the CLI

```sh
oi rules
oi rules add deny "bash(rm -rf *)"
oi rules add allow "edit(src/**)" --project "$PWD"
oi rules remove deny "bash(rm -rf *)"
```

`--project <dir>` writes that directory's entry in `projects.json`. Without it,
the rule goes to your user config. The rule text may contain spaces. `--project`
must be absolute or start with `~`.

## Over HTTP

| Method | Path | Body | Response |
| --- | --- | --- | --- |
| `GET` | `/v1/permissions/rules` | none | `{rules:[{effect,rule,tool,spec,trusted}]}` |
| `POST` | `/v1/permissions/rules` | `{effect,rule,scope?,cwd?}` | `201 {effect,rule,scope,saved_to}` |
| `DELETE` | `/v1/permissions/rules` | `{effect,rule,scope?,cwd?}` | `{removed,live,saved_to}` |

`effect` is `allow`, `ask`, or `deny`. `scope` is `user` or `project`. With no
scope, a `cwd` makes it a project rule and no `cwd` makes it a user rule. A
project rule needs an absolute `cwd` that is a directory.

```sh
curl -s -u "oi:$(cat ~/.local/share/oi/secret)" \
  -H 'content-type: application/json' \
  -d '{"effect":"deny","rule":"bash(echo *)","cwd":"/home/me/app"}' \
  http://127.0.0.1:4173/v1/permissions/rules
```

A bad rule answers `400`. A duplicate add changes nothing and answers `201`.
`DELETE` answers `404` when neither the live set nor the file held the rule. A
rule added over HTTP is loaded from the file at the next daemon start, so it
survives a restart.

## What a denial looks like

A blocked call returns a tool result, and the model sees the reason:

```text
permission denied: denied by permission rule bash(echo *)
```

The message names the exact rule, so the fix is visible. Remove or relax that
rule to let the call run. The agent gets the reason and can look for another way.

## "Always allow"

Answering `a` at an approval prompt saves a project rule. It covers the program
and subcommand for a shell command (plus an `edit(<dir>/**)` rule for each
`write_paths` entry), the directory for a file tool, or the host for
`web_fetch`. oi does not offer it for commands a prefix rule cannot cover safely,
such as redirects to files, `python -c`, `sudo`, or `xargs`.
