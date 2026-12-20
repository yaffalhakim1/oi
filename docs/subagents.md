# Sub-agents

A sub-agent is a separate agent. The main agent starts it with the `agent` tool. The sub-agent works in its own context, often on a cheaper model. Only the final report returns to the main conversation. This behavior keeps the main conversation small. Independent work can run in parallel.

You can ask for a sub-agent in plain words. For example, write "use an explore agent to find where retries happen". You can also let the model decide. Set `"subagents": "explicit"` when you want delegation only after an explicit request. Set `"subagents": false` to turn sub-agents off.

## The `agent` tool

| Input | Meaning |
|---|---|
| `task` | full instructions; a fresh sub-agent sees nothing else |
| `description` | 3–6 words shown in the UI |
| `type` | an agent profile (default `general`) |
| `effort` | reasoning effort override (`none`..`max`; default: profile or inherit) |
| `context` | `fresh` (default) or `fork` (start from a copy of the parent's conversation) |
| `background` | return at once; the report arrives later |
| `isolation` | `worktree`: work in a separate git worktree |
| `output_schema` | a JSON Schema the report must match |
| `to` + `task` | send a follow-up to a sub-agent |
| `to` + `stop: true` | stop a sub-agent |

Several `agent` calls in one step run in parallel. The report ends with a footer that shows the steps, elapsed time, tokens and cost:

```
[agent explore · end_turn · 14 steps · 18s · 61k in (48k cached) / 3.2k out · $0.04 · id s_18eca4…]
```

## Agent profiles

An agent profile is a Markdown file for a sub-agent. The file name is the profile name. Put the file in `~/.config/oi/agents/` or `.oi/agents/`:

```markdown
---
description: Reviews a diff for correctness bugs
tools: [read, bash, mcp__github__*]
mode: read-only
model: openai/gpt-6.2-sol
effort: low
max_steps: 30
---
You review; you never edit. Quote the lines you rely on.
```

| Field | Default | Meaning |
|---|---|---|
| `description` | required | when to use this agent |
| `tools` | the parent's tools | allowed tools; `*` globs work |
| `mode` | `inherit` | a ceiling: `read-only`, `ask`, `auto` or `yolo` |
| `model`, `effort` | `inherit` | the model to run on |
| `max_steps` | `50` | step budget |
| `spawn` | `false` | whether it can start its own sub-agents |
| `context`, `isolation`, `background` | `fresh`, `none`, `false` | defaults for the `agent` tool inputs |
| `network` | `true` | `false` turns network off |

oi adds the body to the instructions of the sub-agent. Plugins can add profiles with `oi.registerAgent`. Plugins can also start sub-agents for a running session with [`oi.agents.spawn`](plugins.md#sub-agents).

Two profiles are built in:

- `general`: the parent's tools, permissions and model.
- `explore`: read-only search with `read`, `grep`, `glob`, web tools and a shell that cannot write outside `$TMPDIR`. It uses the OS sandbox even when `sandbox` is off. On Windows, or without Landlock, it has no shell.

## The strip in the terminal

When the open session has sub-agents, the full-screen UI shows one row above the prompt. Each child is a tab with a status mark, a profile name and a short task label.

```
⠹ explore · scan the auth flow │ ◆ general · fix the login tests     ctrl+g next
```

| Mark | Status | Colour |
|---|---|---|
| `●` | completed | green |
| `○` | cancelled | grey |
| `◆` | error | red |
| spinner | running | yellow |

`ctrl+g` selects the next child. `Enter` with an empty prompt opens the detail view. The detail view shows the status, task, worktree, progress line and report of the child. The report uses the same Markdown renderer as a reply, so its heading, code and emphasis look the same. A click on a tab opens the same view.

The terminal prints a JSON report (`output_schema`) in pretty form. The label is `JSON report · shown as text, this view has no fields` because the terminal has no field view.

On a mono theme, the marks are `*` completed, `-` cancelled, `!` error and `.` running. The detail view repeats that legend.

When the row is full, the strip counts the tabs that do not fit with `+2`. `ctrl+g` still reaches them.

## Background and worktrees

Background sub-agents keep running while the main agent works. Their reports arrive as messages when they finish. `/agents` lists them. `/agents stop <id|all>` stops them.

A worktree is a separate git checkout of the repository. A worktree sub-agent works in its own worktree on branch `oi/<id>`. The report lists its path, branch, commits and diff stat. After the child ends, oi removes the checkout. It runs `git worktree remove --force`, then `git worktree prune`. The branch stays, so committed work survives.

If git refuses to remove the checkout, the report names the path and the reason. Use worktrees, or separate files, for sub-agents that write in parallel.

## Permissions

A sub-agent can never have more access than its parent. Its permission mode is the stricter of the parent's mode and the profile's `mode`. Its tools, write roots and network can only narrow.

Approvals from sub-agents appear in the same place as your approvals. The label names the agent:

```
[explore · find retry logic] bash: rg -n backoff src/
```

## Limits

- `subagent_max_parallel` (default 6) caps how many sub-agents run at once. The rest wait in a queue.
- `subagent_max_depth` (default 1) stops a sub-agent from starting its own sub-agents, unless a profile sets `spawn: true`.
- `budget_usd` stops a turn, sub-agents included, once its cost passes the budget.
- Cancelling a turn (Esc twice) cancels the sub-agents it is waiting on.
- oi adds the cost of a sub-agent to the parent turn.

oi saves each sub-agent as a session linked to its parent. `oi log <child>` shows the history of one child. Rewinding the parent also restores files that its sub-agents changed. Checkpoints include the sub-agents.
