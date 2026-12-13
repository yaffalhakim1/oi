---
title: CLI
summary: Commands, flags, and one shot prompts.
order: 2
---

Every command, its flags, and the one shot output formats, all in PowerShell.

## Commands

| Command | Example | What it does |
| --- | --- | --- |
| `sessions` | `oi sessions` | List 30 recent sessions: id, date, event count, title, folder. Worktree sessions sit under their main repository. |
| `log` | `oi log <session>` | Print the event tree. `●` marks the head path, `◉` the head. |
| `rewind` | `oi rewind <event> --force` | Move the head back and restore the files oi wrote since. |
| `checkpoint` | `oi checkpoint export <session> session.json` | Export a session, or `import` one. |
| `fork` | `oi fork <session> --at <event> --title "what if"` | Copy the branch up to an event into a new session. |
| `move` | `oi move C:\src\app -s <session>` | Repoint a session and its children. |
| `worktree` | `oi worktree list` | List, add, and remove git worktrees of this repository. |
| `/worktree` | `/worktree add ..\app-fix -b fix-login` | In a session: pick a worktree, or add and remove one. |
| `rules` | `oi rules add allow "edit(src/**)" --project "$PWD"` | List, add, or remove permission rules. |
| `render` | `oi render --all --plain` | Run the Markdown renderer with no model. |
| `serve` | `oi serve --web --tunnel` | Run the HTTP daemon. |
| `service` | `oi service status` | Manage the background daemon. |
| `pair` | `oi pair` | Mint one one-use code per link, print the links and a QR code. |
| `tokens` | `oi tokens revoke tk_1a2b3c4d5e6f` | List paired devices, or revoke one. |
| `mcp` | `oi mcp list` | List, log in to, and read MCP servers. |
| `models` | `oi models claude --refresh` | List models and refresh the catalog. |
| `replay` | `oi replay <session> --deep` | Re-run a recorded session against other plugins. |
| `doctor` | `oi doctor` | Report store, shell, sandbox, model, credential, and catalog state. |
| `secret` | `oi secret set anthropic` | Store a secret in the OS keychain. The value comes from stdin. |
| `rpc` | `oi rpc` | Serve JSON-RPC 2.0 (ACP) over stdio. |
| `login` | `oi login codex --device` | Sign in with a ChatGPT or Grok subscription. |
| `logout` | `oi logout codex` | Sign out of a subscription. |
| `usage` | `oi usage codex --json` | Show a subscription's usage limits. |
| `update` | `oi update --check` | Install the latest release. |

## Serve and service

```powershell
oi serve                        # foreground daemon on 127.0.0.1:4173
oi serve --daemon               # detached child
oi serve --web --tunnel         # web UI and public URL
oi serve --port 8090 --host     # another port, every interface
```

| Flag | Effect |
| --- | --- |
| `--port N` | Port. Default 4173. |
| `--web` | Serve the bundled web client. |
| `--tunnel` | Attach the tunnel and print a public HTTPS URL. |
| `--daemon` | Detach, and save the flags as the service settings. |
| `--token` | Require the token on this machine too. |
| `--host [IP]` | Listen on the network. A bare `--host` uses `0.0.0.0`. |
| `--allow-host NAME` | Add a host name to the allowlist. |

```powershell
oi service status
oi service start
oi service stop
oi service restart
oi service set port 8090
oi service set web off
oi service set tunnel off
oi service unset web
oi service autostart on
```

`start` and `restart` read the saved settings. A setting change restarts a running
daemon when its flags would differ. `unset` returns a key to its default: port
4173, web on, tunnel on, disabled off. `autostart` writes a `HKCU` Run entry that
starts the daemon at login.

## Sessions and history

```powershell
oi sessions
oi log <session>
oi rewind <event> --no-files
oi rewind <event> --force
oi checkpoint export <session> session.json
oi checkpoint import session.json
oi fork <session> --at <event> --title "what if"
oi move C:\src\app -s <session>
```

`--no-files` moves the conversation only. `--force` overwrites files you changed
since. A move needs an absolute folder, and a session with a turn running cannot
move.

## Worktrees

A worktree is a second folder that checks out another branch of the same
repository. Git owns the list. oi reads it.

```powershell
oi worktree list
oi worktree add ..\app-fix -b fix-login
oi worktree remove ..\app-fix
oi worktree remove ..\app-fix --force
```

`list` prints the path, the branch, and the number of sessions that ran in that
folder. Outside a repository it prints one error line.

`add` runs `git worktree add` and prints the new path. `-b` creates the branch.
Without `-b`, git names the branch after the folder. If git refuses, oi prints
git's own message. It adds no rule of its own.

`remove` runs `git worktree remove`. Git refuses a folder with uncommitted
changes. `--force` discards them. oi refuses a folder that is not a registered
worktree of this repository before git runs.

`oi sessions` puts a session from a linked worktree under the main repository's
project. When a project has sessions in more than one folder, the list prints a
`project` header above each project's block.

Inside a session, the same work is one command:

```powershell
/worktree
/worktree add ..\app-fix -b fix-login
/worktree remove ..\app-fix --force
```

`/worktree` opens a picker of this repository's worktrees. Each row shows the
path, the branch, and the session count. Choosing a row resumes the newest
session that ran there. That session keeps its own folder, so its tools and
writes stay in the checkout. Outside a repository, the command prints one line.
A typed path is the same argument as a picked row. `add` and `remove` take the
same flags as the CLI.

## Permission rules

```powershell
oi rules
oi rules add deny "bash(rm -rf *)"
oi rules add allow "edit(src/**)" --project "$PWD"
oi rules remove ask "bash(git push *)"
```

`--project` writes that folder's entry in `projects.json`. Without it, the rule
goes to your user config. See [Permission rules](/oi/docs/permission-rules/).

## Pairing and devices

```powershell
oi pair
oi pair --port 8090
oi tokens
oi tokens revoke <id>
```

`oi pair` starts the daemon when needed, then prints one local link, one link per
public URL, and a QR code. See [Pairing](/oi/docs/pairing/).

## MCP

```powershell
oi mcp list
oi mcp login <server> --scope <scopes>
oi mcp logout <server>
oi mcp resources [server]
oi mcp read <server> <uri>
oi mcp prompts
oi mcp prompt <server> <name> [arg=value ...]
```

`login` opens a browser for OAuth. Set `OI_NO_BROWSER=1` to print the URL instead.

## Models and accounts

```powershell
oi models
oi models claude --refresh
oi models --all
oi login codex
oi login grok --device
oi logout codex
oi usage codex --json
"<key>" | oi secret set anthropic
```

Models are named `provider/model`. `--refresh` downloads the catalog again.
`--all` lists models for providers without a key too. `--device` prints a URL and
a one-time code for a remote machine.

## One shot runs

```powershell
oi -p "summarise this repository"
oi -p "fix the test" --output-format json
oi --prompt-file prompt.txt --output-format stream-json
Get-Content prompt.txt -Raw | oi --prompt-file -
```

| Flag | Meaning |
| --- | --- |
| `-p`, `--print` | Run one turn and print the answer. |
| `--prompt-file <path>` | Read the prompt from a file. `-` reads stdin. |
| `--output-format <fmt>` | `text` (default), `json`, or `stream-json`. |
| `--image <file>` | Attach an image. Repeatable. |
| `--file <file>` | Attach a file. Repeatable. |
| `--no-save` | Keep the session in memory only. |
| `-s`, `--session <id>` | Resume a session. |
| `-c`, `--continue` | Resume the latest session in this folder. |
| `-m`, `--model <ref>` | Set the model for this run. |
| `--effort <level>` | `low`, `medium`, `high`, `xhigh`, or `max`. |
| `--fast` | Fast mode where the model has it. |
| `-y`, `--yes` | Auto mode: a reviewer model checks risky calls. |
| `--yolo` | Approve every call, unreviewed. |
| `--read-only` | Deny writes, shell, and MCP. |
| `--no-net` | Deny outbound network to shell and MCP children. |
| `--sandbox <mode>` | `on`, `require`, or `off`. |
| `--write-root <dir>` | Add a writable root. Repeatable. |
| `--plugin <file>` | Load a plugin. Repeatable. `--no-plugins` disables all. |
| `--db <path>` | Use another event store. |

`-p` and `--prompt-file` cannot be combined with a positional argument.

### Output shapes

`json` prints one object when the turn ends:

```json
{"type":"result","session_id":"s_ab12","model":"anthropic/claude-opus-5-5","stop_reason":"end_turn","is_error":false,"error":"","result":"the answer","steps":3,"usage":{"input_tokens":4210,"output_tokens":312,"cache_read_input_tokens":3900},"cost_usd":0.0123}
```

`stream-json` prints one object per line for each update, then the same result
object. Both formats write no human rendering. `text` prints the answer, then a
dim footer with the model, session id, stop reason, steps, and usage.

## Exit codes

| Code | Meaning |
| --- | --- |
| `0` | The command or turn succeeded. |
| `1` | An error, a failed turn, or a rewind with conflicts. |
| `2` | A usage error, such as a missing argument. |
| `130` | A one shot turn that was cancelled. |
