---
title: TUI
summary: Keys, slash commands, and the session list.
order: 3
---

## Layout

Running `oi` with no argument opens a full screen chat when stdin and stderr are
terminals. Three regions stack from top to bottom.

- The transcript: prompts, replies, tool calls, and approval prompts in one
  scroll.
- The composer: where you type.
- The status line: the session, the model, the permission mode, and key hints on
  the right.

If stdin is not a terminal, oi falls back to line mode instead.

## Keys

| Key | Action |
| --- | --- |
| `enter` | Send the prompt. |
| `alt+enter`, `ctrl+j`, or `\` then `enter` | Insert a newline. |
| `/` | Open the command menu. |
| `up`, `down` | Move between lines, then through earlier prompts. |
| `pgup`, `pgdn`, mouse wheel | Scroll the transcript. |
| `ctrl+o` | Show full tool output and thinking. |
| `shift+tab` | Cycle the permission mode: ask, auto, yolo, read-only. |
| `ctrl+c` | Clear the draft. During a turn it cancels the turn. Press it twice to exit. |
| `esc` `esc` | Clear the draft, or cancel a running turn. |
| `ctrl+d` | Exit. |
| `ctrl+l` | Redraw the screen. |
| `ctrl+z` | Suspend oi. |
| `@path` | Attach a file or folder. `@path:10-20` attaches a line range. |
| `ctrl+v` | Paste an image. |

`ctrl+c` is the fastest way out of a running turn. The status line shows
`ctrl+c cancel · ctrl+o detail` while a turn runs, and
`/ commands · shift+tab mode · ctrl+o detail` while it is idle.

## Slash commands

Type `/` to open the menu. Type to filter, use `up` and `down` to move, `tab` to
complete, and `enter` to run. `/help` lists every command and key.

| Command | What it does |
| --- | --- |
| `/help` | Show commands and keys. |
| `/new`, `/clear` | Start a fresh session. |
| `/resume [session]` | Resume a session from this directory. |
| `/sessions [id or query]` | List recent sessions from every directory, or switch to one. |
| `/provider [provider]` | Choose a provider and connect it with an API key. |
| `/login [codex or grok]` | Sign in with a subscription. |
| `/logout [provider]` | Sign out, or remove a provider's stored key. |
| `/usage [codex]` | Show a subscription's usage limits. |
| `/model [provider/model]` | Choose a model, or set one directly. |
| `/effort [level]` | Set the reasoning effort. |
| `/fast [on or off]` | Toggle fast mode. |
| `/mode [ask, auto, yolo, read-only]` | Set the permission mode. |
| `/agent [name]` | Run prompts as an agent profile. |
| `/rules [list, add, or remove ...]` | Show or edit permission rules. |
| `/status`, `/session` | Show the session, model, permissions, and sandbox. |
| `/tree` | Show the session's event tree. |
| `/rewind <event>` | Move the head back. The next message branches from there. |
| `/fork [title]` | Copy the session up to its head into a new one, and switch to it. |
| `/move <dir>` | Repoint the session and its children. |
| `/tools` | List the tools the model can see right now. |
| `/plugins` | List loaded plugins. |
| `/agents [stop <id or all>]` | List sub-agent types and running sub-agents, or stop them. |
| `/reload` | Reload plugins, agent profiles, commands, and skills. |
| `/shells [kill <id>]` | List background shells, or stop one. |
| `/skills` | List installed skills. Run one with `/<name>`. |
| `/exit`, `/quit` | Exit oi. |

## Pickers

Most slash commands take an optional argument, and opening one with no argument
shows a picker. The picker header names what it lists, such as `Models` or
`Sessions`. Type to filter. Group headers are not selectable. The current choice
carries a check mark.

`/effort`, `/mode`, and `/agent` open a picker of fixed values. `/model`,
`/sessions`, `/rewind`, `/move`, and `/resume` build their list from the catalog,
the store, or the filesystem.

## Queueing while a turn runs

You do not have to wait for a turn to end. Typing during a turn queues the prompt
for when it ends. The composer says
`Type to queue a follow-up · ctrl+c cancels the turn`.

Slash commands wait for the turn instead of queueing. The hint reads
`commands wait for the turn: ctrl+c cancels it`. Cancel with `ctrl+c`, then run
the command.

The HTTP API queues the same way. A prompt sent to a busy session gets
`202 {session_id, queued:true, prompt_id}`, and the daemon starts the oldest
queued prompt by itself when the turn ends. See
[HTTP API](/oi/docs/api/).

## /sessions

`/sessions` lists recent sessions from every directory. The list groups by
project first, then by day inside each project.

- A project header shows the directory, with your home shortened to `~`, and the
  session count.
- A day header under it shows `Today`, `Yesterday`, or the UTC date, and the
  count for that day.
- Each session row shows its id, title, and event count.

A typed query filters on directory, title, or session id. `/resume` lists only
sessions from the current directory.

## Profiles and session operations

`/agent <name>` runs the next prompts as an agent profile. The profile defines
the turn's identity: its body replaces the generic system prompt, its permission
mode becomes the ceiling, its tool list becomes the allowlist, and its model and
effort fill in what the session left unset. `/agent` with no name returns to the
root agent.

`/fork` copies the session up to its head into a new session and switches to it.
`/fork "what if"` sets the title. A fork is a copy, not a shared prefix: editing,
rewinding, or appending to one leaves the other alone.

`/move <dir>` repoints the session and the children that share its directory. A
session with a turn running cannot move. A child already elsewhere, such as a
worktree checkout, keeps its directory.

`/rules` with no argument lists the saved rules. `/rules add deny "bash(rm -rf *)"`
saves one. `/rules remove ask "bash(git push *)"` removes one. The same files are
edited by `oi rules` and by `POST /v1/permissions/rules`.

`/status` prints the session id, model, effort, permission mode, sandbox state,
and working directory without changing anything.

## Honest transcript

A model or effort change draws a divider, so the transcript shows where the turn
changed. An edited `AGENTS.md` produces an "Instructions updated" notice. The
prompt carries the current date, not the session's first date.
