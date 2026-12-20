---
title: Skills, commands, and agent profiles
summary: Prompt templates, reusable skills, and sub-agent profiles.
order: 8
---

Skills, commands, and agent profiles are Markdown or JSON files that change
what the agent does. oi loads them at startup. Run `/reload` after you change
them.

## Skills

A skill is a folder with a `SKILL.md` file and any files that the skill uses.
The `SKILL.md` file has frontmatter with `name` and `description`, then the
instructions.

By default, oi looks for skills in these folders. A later folder replaces an
earlier skill with the same name:

1. `~/.agents/skills/`
2. `~/.config/oi/skills/`
3. `.agents/skills/`
4. `.oi/skills/`

You can change skill discovery with the `skills` key in a configuration file:

```json
{
  "skills": {
    "shared_roots": false,
    "exclude": ["noisy-skill"],
    "roots": ["~/team-skills", "tools/skills"]
  }
}
```

- `shared_roots`: set this to `false` to skip the two `.agents/skills/`
  folders. A repository's `.oi\config.json` can disable shared roots, but it
  cannot re-enable them after your own configuration turned them off.
- `exclude`: skill names to hide in every folder. Exclusions add up, so a
  repository cannot clear your exclusions.
- `roots`: extra skill folders, scanned after the built-in folders. A path
  from `.oi\config.json` must stay inside the project folder.

Run `oi doctor` to see the loaded skills, the active folders, and any broken
skills.

The system prompt lists each skill name, description, and path. The model reads
`SKILL.md` with the `read` tool when a task matches. The `skill` tool loads the
same text in one call. You can also run a skill directly with `/<name> task`.
Type `/skills` to list the skills.

A skill name cannot shadow a built-in command such as `compact` or `plan`.

## Custom commands

A custom command is a Markdown file in `~/.config/oi/commands/` or
`.oi/commands/`. The file `review.md` becomes `/review`. The file
`git/commit.md` becomes `/git:commit`.

```markdown
---
description: Review a change for bugs
argument-hint: <path>
model: openai/gpt-6.2-sol        # optional
---
Review the changes in $1 for correctness bugs. Context: $ARGUMENTS
```

`$ARGUMENTS` is everything after the command name. `$1` through `$9` are the
words of the arguments, and quotes group words. If the body has no
placeholder, oi appends the arguments to the end of the prompt.

The `model` field runs the turn on that model for this command.

## Built-in commands

The kernel expands these commands before the model sees the prompt:

| Command | What it does |
| --- | --- |
| `/compact [instructions]` | Summarize the conversation now to free context. The optional text is a focus instruction. |
| `/plan [task]` | Ask the model to plan the task and create a plan artifact for review. |
| `/mcp__<server>__<prompt> [args]` | Fetch an MCP prompt and run it. |

Expansion happens in the kernel, so every client gets the same commands. A
custom command file cannot replace a built-in command.

## Agent profiles

An agent profile is a Markdown file in `~/.config/oi/agents/` or
`.oi/agents/`. The file name is the profile name. You can run a session as a
profile with `/agent <name>`, or start a sub-agent with the `agent` tool.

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
| --- | --- | --- |
| `description` | required | When to use this agent. |
| `tools` | The parent tools | Allowed tools. `*` globs work. |
| `mode` | `inherit` | A ceiling: `read-only`, `ask`, `auto`, or `yolo`. |
| `model`, `effort` | `inherit` | The model and effort to run on. |
| `max_steps` | `50` | The step budget. |
| `spawn` | `false` | Whether the profile can start its own sub-agents. |
| `context`, `isolation`, `background` | `fresh`, `none`, `false` | Defaults for the `agent` tool inputs. |
| `network` | `true` | `false` turns the network off. |

The body of the file joins the profile instructions. A profile that you select
with `/agent` replaces the system prompt with its body.

Two profiles are built in:

- `general`: the parent's tools, permissions, and model.
- `explore`: read-only search with `read`, `grep`, `glob`, the web tools, and
  a shell that cannot write outside `$TMPDIR`. The profile uses the OS sandbox
  even when `sandbox` is off. On Windows, or without Landlock, it has no
  shell.

## Sub-agents

A sub-agent is a separate agent that the main agent starts with the `agent`
tool. It works in its own context and returns only its final report. Set
`"subagents": "explicit"` to delegate only when you ask. Set `false` to turn
sub-agents off.

The `agent` tool accepts these inputs:

| Input | Meaning |
| --- | --- |
| `task` | Full instructions. A fresh sub-agent sees nothing else. |
| `description` | 3 to 6 words that the UI shows. |
| `type` | An agent profile. The default is `general`. |
| `effort` | A reasoning effort override, from `none` to `max`. |
| `context` | `fresh` (default), or `fork` to start from the parent conversation. |
| `background` | Return at once. The report arrives later. |
| `isolation` | `worktree` to work in a separate git worktree. |
| `output_schema` | A JSON Schema that the report must match. |
| `to` and `task` | Send a follow-up to a sub-agent. |
| `to` and `stop: true` | Stop a sub-agent. |

Several `agent` calls in one step run in parallel. A report ends with a footer
that shows the steps, the time, the tokens, and the cost:

```text
[agent explore · end_turn · 14 steps · 18s · 61k in (48k cached) / 3.2k out · $0.04 · id s_18eca4…]
```

### Sub-agents in the terminal UI

When the open session has sub-agents, the terminal UI puts one row above the
prompt. Each child is a tab with a status mark, its profile, and a short task
label.

```text
⠹ explore · scan the auth flow │ ◆ general · fix the login tests     ctrl+g next
```

| Mark | Status |
| --- | --- |
| `●` | completed |
| `○` | cancelled |
| `◆` | error |
| Spinner | running |

`ctrl+g` selects the next child. Press `Enter` with an empty prompt to open
the detail view. The detail view shows the status, the task, the worktree, the
progress line, and the report. A click on a tab opens the same view. On a
`mono` theme, the marks are `*` completed, `-` cancelled, `!` error, and `.`
running.

When the row is full, the tabs that do not fit show as a count (`+2`), and
`ctrl+g` still reaches them.

### Background and worktrees

- A background sub-agent keeps running while the main agent works. Its report
  arrives as a message when it finishes. `/agents` lists the sub-agents, and
  `/agents stop <id|all>` stops them.
- A worktree sub-agent works in a new git worktree on branch `oi/<id>`. The
  report lists the path, the branch, the commits, and the diff stat. When the
  child ends, oi removes the checkout with `git worktree remove --force` and
  `git worktree prune`, and keeps the branch. Use worktrees or separate files
  for sub-agents that write in parallel.

### Permissions and limits

A sub-agent can never have more access than its parent. Its mode is the
stricter of the parent mode and the profile `mode`. Its tools, write roots,
and network can only narrow. Approvals from a sub-agent show in the same place
as yours, labelled with the agent:

```text
[explore · find retry logic] bash: rg -n backoff src/
```

- `subagent_max_parallel` (default 6) limits how many run at once. The rest
  wait in a queue.
- `subagent_max_depth` (default 1) stops sub-agents from starting their own,
  unless a profile sets `spawn: true`.
- `budget_usd` stops a turn, sub-agents included, when its cost passes the
  budget.
- Cancelling a turn with `Esc` twice cancels the sub-agents that it waits on.
- A sub-agent cost adds to its parent turn.

Sub-agents are saved as sessions linked to their parent. `oi log <child>`
shows the history of one. Rewinding the parent also restores the files that
its sub-agents changed, and checkpoints include them.
