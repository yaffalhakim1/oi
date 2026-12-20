---
title: Terminal UI
summary: Keys, slash commands, pickers, and the session list.
order: 3
---

The terminal UI is the full screen chat. Run `oi` with no argument to open it.
The transcript stays in one scroll, with prompts, thinking blocks, tool calls,
approvals, and sub-agent reports.

## Keys

| Key | Action |
| --- | --- |
| `enter` | Send the prompt. During a turn, steer the running turn. |
| `ctrl+enter` | During a turn, queue the draft for the next turn. |
| `ctrl+q` | Review the queued prompts: steer one now, delete it, or put it back in the composer. |
| `alt+enter`, `ctrl+j`, or `\` then `enter` | Insert a newline. |
| `/` | Open the command menu. |
| `ctrl+p` | Open the command menu from an empty composer. |
| `up`, `down` | Move between lines, then through earlier prompts. |
| `pgup`, `pgdn`, wheel | Scroll the transcript. |
| `ctrl+o` | Open or close every thinking block and tool call. |
| `ctrl+t` | Open or close the newest thinking block or tool call. |
| `shift+tab` | Cycle the permission mode: ask, auto, yolo, read-only. |
| `ctrl+c` | Clear the draft. During a turn, it cancels the turn. Press twice to exit. |
| `esc` `esc` | Clear the draft, or cancel a running turn. |
| `ctrl+d` | Exit. |
| `ctrl+l` | Redraw the screen. |
| `ctrl+z` | Suspend oi. |
| `ctrl+x` `e` | Open the draft in `$VISUAL` or `$EDITOR`, then read it back. |
| `ctrl+x` `u` | Take back the last message and the work after it. |
| `ctrl+x` `m` | Choose a model. |
| `ctrl+x` `a` | Choose an agent profile. |
| `!` | Run a shell command. `enter` runs it, `esc` leaves, and `ctrl+c` cancels. |
| `@path` | Attach a file or folder. `@path:10-20` attaches a line range. |
| `ctrl+v` | Paste an image. |

The leader keys above are defaults. The `keys` key in the configuration defines
them. Each of `editor`, `undo`, `model`, and `agent` takes one printable
character, and case does not matter. `palette` takes `ctrl+p` or one printable
character; a `ctrl+` value other than `ctrl+p` is ignored. A value that is not
one of those forms is ignored, and the first action to claim a key keeps it.
A plain palette character opens the menu only while the composer is empty. In
other cases, the character types as usual.

```json
{"keys": {"editor": "v", "undo": "z", "model": "o", "agent": "s", "palette": "p"}}
```

## Themes

The `theme` key sets the colors of the terminal UI.

| Name | Colors |
| --- | --- |
| `auto` | The terminal's own palette. This is the default. |
| `system` | The same as `auto`. |
| `dark` | The built-in dark palette. |
| `light` | The built-in light palette. |
| `mono` | No color. Bold, dim, italic, underline, and reverse stay. |

A file named `<name>.json` in `<config>/themes/` or `<cwd>/.oi/themes/` adds a
theme called `<name>`. The project file overrides the global file. A theme
file sets the roles it needs, and a role it leaves out keeps the terminal
color. Run `/theme` to list the names and switch at once. The choice is saved
to the configuration file.

## Slash commands

| Command | What it does |
| --- | --- |
| `/help` | Show commands and keys. |
| `/editor [text]` | Edit `text` in `$VISUAL` or `$EDITOR`. The result becomes the draft. |
| `/new`, `/clear` | Start a fresh session. |
| `/resume [session]` | Resume a session from this folder. |
| `/sessions [id or query]` | List recent sessions from every folder, or switch to one. |
| `/provider [provider]` | Connect a provider with an API key. |
| `/login [codex or grok]` | Sign in with a subscription. |
| `/logout [provider]` | Sign out, or remove a stored key. |
| `/usage [codex]` | Show a subscription's usage limits. |
| `/model [provider/model]` | Choose a model, or set one directly. |
| `/theme [name]` | Choose a color theme, or switch to a theme file from `<config>/themes`. |
| `/effort [level]` | Set the reasoning effort. |
| `/fast [on or off]` | Toggle fast mode. |
| `/mode [ask, auto, yolo, read-only]` | Set the permission mode. |
| `/agent [name]` | Run prompts as an agent profile. |
| `/rules [list, add, or remove ...]` | Show or edit permission rules. |
| `/status`, `/session` | Show the session, model, permissions, and sandbox. |
| `/pair` | Print a browser link and a QR code for the web UI. |
| `/tree` | Show the session's event tree. |
| `/btw <question>` | Ask a side question about the conversation. The exchange is not added to the session. |
| `/rewind <event>` | Move the head back. The next message branches from there. |
| `/undo [--force]` | Drop the last message and its work, and put the text back in the composer. |
| `/fork [title]` | Copy the session into a new one, and switch to it. |
| `/move <dir>` | Repoint the session and its children. |
| `/worktree [path]` | Open the newest session of a worktree, or add and remove a worktree. |
| `/tools` | List the tools the model can see now. |
| `/plugins` | List loaded plugins. |
| `/agents [stop <id or all>]` | List sub-agent types and this session's sub-agents, or stop running ones. |
| `/reload` | Reload plugins, profiles, commands, and skills. |
| `/shells [kill <id>]` | List background shells, or stop one. |
| `/skills` | List installed skills. Run one with `/<name>`. |
| `/exit`, `/quit` | Exit oi. |

These commands expand like a prompt, not like a command menu entry:

| Command | What it does |
| --- | --- |
| `/compact [instructions]` | Summarize the conversation now to free context. |
| `/plan [task]` | Ask the model to plan the task and create a plan artifact for review. |
| `/mcp__<server>__<prompt> [args]` | Fetch and run an MCP prompt. |
| `/<name> [args]` | Run a custom command from `~/.config/oi/commands/` or `.oi/commands/`, or a skill from a skill folder. |

Sending a slash command during a running turn does not run it. Enter puts the
line back in the composer, and the status bar says
`cannot use slash command when turn running`. A skill is a prompt, not a
command. The composer sends its line back without a message. Send it after
the turn, or cancel the turn with `ctrl+c`.

## Pickers

Most commands take an optional argument. With no argument, the command opens a
picker. Type to filter, use `up` and `down` to move, `tab` to complete, and
`enter` to choose. Group headers are not selectable, and the current choice
carries a check mark.

`/model` asks for a provider first. The provider list puts connected providers
first, and the check mark shows the current one. Choosing a provider then
lists only that provider's models, with the current model first.
`/model <provider>/` opens that second list at once.

## Steer the turn that is running

Enter during a turn sends the draft to the running turn. The model reads it at
the next step of the turn. The transcript shows the text as `↳ steer`. A steer
is not a prompt, so no second turn starts. The composer reads
`Enter steers this turn · ctrl+enter queues · ctrl+c cancels the turn`.

Press `ctrl+enter` to queue the draft instead. A queued prompt waits in the
session inbox and starts as a new prompt when the turn ends, one prompt per
turn. The inbox is a row in the store, so the queue survives a restart and
holds only the session it belongs to. If the turn ends before the steer
arrives, the draft becomes a queued prompt, and the hint says so.

The composer foot shows `N queued · ctrl+q`. Press `ctrl+q` to open the review
list above the queue. `enter` steers the selected prompt into the running turn
now, `d` deletes it, and `e` deletes it and puts its text back in the composer.
`esc` closes the list. The list is a box above the composer with a preview of
each prompt, and the first prompt is selected.

A queued prompt starts a turn of its own. It cannot be a command, a shell
command, or a prompt with an attachment. `ctrl+enter` refuses those cases and
says why, and the draft stays in the composer. Send an attachment as a steer,
or wait for the turn to end.

A running turn shows one row above the composer: a spinner and
`working 12s`. The composer keeps its shape, and the transcript adds no
summary line when the turn ends.

The HTTP API steers with `"steer": true` or `"delivery": "steer"`. Without
them, a busy session queues the prompt. See
[HTTP API](/oi/docs/api/#steering-a-running-turn).

## Shell mode

Type `!` in an empty composer. The border turns yellow and the composer shows
`!`. Enter runs the command in the workspace with the same shell that the
`bash` tool uses. The output joins the transcript as a tool result labelled
with the command. The output is not sent to the model. Escape leaves shell
mode. `ctrl+c` stops a running command. A command stops after two minutes.

## Editor handoff

Press `ctrl+x` then `e` to edit the draft in `$VISUAL`, or in `$EDITOR` when
`$VISUAL` is unset. oi writes the draft to a temp file and opens it. When the
editor exits, the file becomes the draft. If the editor fails or returns an
empty file, oi keeps the old draft and shows a toast. `/editor [text]` does the
same for a new draft, seeded with `text`.

## Undo

Press `ctrl+x` then `u`, or run `/undo`, to take back the last message. oi
moves the head to the message before it, restores the files from the
checkpoints that those steps wrote, and puts the message text back in the
composer. Files that you changed by hand stay as they are. `/undo --force`
drops those changes too. Sending a new prompt continues from the point you
returned to.

## /sessions

`/sessions` lists recent sessions from every folder, grouped by project and
then by day.

| Row | Shows |
| --- | --- |
| Project header | The folder, with your profile shortened to `~`, and the session count. |
| Day header | `Today`, `Yesterday`, or the UTC date, and the count. |
| Session | Id, title, and event count. |

A typed query filters on the folder, the title, or the session id. `/resume`
lists only this folder.

## Resume with -s

When oi exits, it prints the session id and a short resume command:

```text
session s_... · resume with: oi -s 1a2b3c4d
```

`-s` accepts that short id, the full id, or an id prefix. The short id is the
last eight characters of the id. If no session matches, oi prints
`oi: no session <id>` and exits with status 1.

## Profiles and sessions

| Command | Effect |
| --- | --- |
| `/agent <name>` | Run prompts as a profile. Its body replaces the system prompt, its mode is the ceiling, its tools are the allowlist, and its model and effort fill the gaps. |
| `/fork [title]` | Copy the session up to its head and switch to the copy. A fork is a copy, not a shared prefix. |
| `/move <dir>` | Repoint the session and the children that share its folder. A running session cannot move. |
| `/rules add deny "bash(rm -rf *)"` | Save a rule. `/rules` lists the rules, and `/rules remove` drops one. |
| `/status` | Print the session, model, effort, mode, sandbox, and folder. |

## Approvals

With the permission mode set to `ask`, an approval prompt takes one key:

| Key | Answer |
| --- | --- |
| `1` or `y` | Allow this call. |
| `2` or `a` | Always allow. Saves a rule to `projects.json`. |
| `3` or `n` | Deny the call. |

`enter` confirms the selected answer, `esc` denies, and the arrow keys move
between the three answers. When no reusable rule fits the call, "always"
behaves like "yes".

## Transcript

A model or effort change draws a divider. An edited `AGENTS.md` produces an
"Instructions updated" notice. The prompt carries the current date.

A thinking block and a tool call each take one line while closed. A thinking
line says only `thinking`, with a spinner while the model reasons. A tool line
repeats the argument that names the call, such as `bash git status --porcelain`
or `edit src/cli/tui.zig`. A running call carries a spinner and says `running…`
on its line. When a call finishes, the line takes the green mark, or the red
mark and the reason it failed. A failed call keeps its red mark and its reason
while closed, as its exit code or the first line of the error. `ctrl+t` opens
or closes the newest block, a click opens the block under the pointer, and
`ctrl+o` opens or closes every block. An open block adds its full text below
its line. Closing the block returns the line alone. The state lasts for the
session.

A `mermaid` fence is drawn as a text diagram, not as code. Flowcharts
(`flowchart` and `graph`) show boxes, arrows, and branch labels. Sequence
diagrams show participants, lifelines, and message arrows. Any other diagram
type, or a block that the parser cannot read, shows as a titled box that holds
the source. A diagram too wide for the transcript gets a narrower layout,
then a vertical chain, then that source box. No line is wider than the
transcript.
