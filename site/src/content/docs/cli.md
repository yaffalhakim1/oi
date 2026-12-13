---
title: CLI
summary: Commands, flags, and one shot prompts.
order: 2
---

## Commands

`oi --help` prints the command list and every flag. Each command below shows one
short example.

| Command | What it does | Example |
| --- | --- | --- |
| `sessions` | List up to 30 recent sessions: id, date, event count, title, directory. | `oi sessions` |
| `log` | Print a session's event tree. `●` marks the head path, `◉` the head. | `oi log <session>` |
| `rewind` | Move the head to an earlier event and restore the files oi wrote since. The next prompt branches. | `oi rewind <event> --force` |
| `checkpoint` | Export a session with its sub-agents and file snapshots, or import one. | `oi checkpoint export <session> session.json` |
| `fork` | Copy the branch up to an event into a new session. Default event is the head. | `oi fork <session> --at <event> --title "what if"` |
| `move` | Repoint a session and the children that share its directory. | `oi move ~/src/app -s <session>` |
| `rules` | List, add, or remove permission rules. `--project` writes the project entry. | `oi rules add allow "edit(src/**)" --project "$PWD"` |
| `render` | Run the transcript Markdown renderer with no model and no terminal. | `oi render --all --plain` |
| `service` | Manage the background daemon and its saved settings. | `oi service status` |
| `tokens` | List paired devices, or revoke one. | `oi tokens revoke tk_1a2b3c4d5e6f` |
| `serve` | Run the local HTTP daemon. | `oi serve --web --tunnel` |
| `pair` | Mint a one-use code and print the links and a QR code. | `oi pair` |
| `mcp` | List, log in to, and read MCP servers. | `oi mcp list` |
| `models` | List models and refresh the catalog. | `oi models claude --refresh` |
| `replay` | Re-run a recorded session against other plugins. | `oi replay <session> --deep` |
| `doctor` | Report sandbox, store, model, credential, catalog, and skill status. | `oi doctor` |
| `secret` | Store a secret in the OS keychain. The value comes from stdin. | `printf %s "$KEY" \| oi secret set anthropic` |
| `rpc` | Serve JSON-RPC 2.0 (ACP) over stdio. | `oi rpc` |
| `login` | Sign in with a ChatGPT or Grok subscription. | `oi login codex --device` |
| `logout` | Sign out of a subscription. | `oi logout codex` |
| `usage` | Show a subscription's usage limits. | `oi usage codex --json` |
| `update` | Install the latest release. | `oi update --check` |

## mcp

```sh
oi mcp list
oi mcp login <server> [--scope <scopes>]
oi mcp logout <server>
oi mcp resources [server]
oi mcp read <server> <uri>
oi mcp prompts
oi mcp prompt <server> <name> [arg=value ...]
```

`login` opens a browser for OAuth. `OI_NO_BROWSER=1` prints the URL instead.

## serve

```sh
oi serve                        # foreground daemon on 127.0.0.1:4173
oi serve --daemon               # detached child, same address
oi serve --web --tunnel         # add the web UI and the public URL
oi serve --port 8090 --host     # another port, every interface
```

- `--port N` sets the port. The default is 4173.
- `--web` serves the bundled web client.
- `--tunnel` attaches the native tunnel and prints a public HTTPS URL.
- `--daemon` starts the same command as a detached child and saves the flags as
  the service settings.
- `--token` requires the token on this machine too.
- `--host [IP]` listens on the network. A bare `--host` uses `0.0.0.0`. The
  address must be an IP, not a name.
- `--allow-host NAME` adds a host name to the allowlist.

`oi serve` prints the owner-only record path, the `/v1` address, and the web UI
link with its token when `--web` is set.

## service

```sh
oi service status
oi service start
oi service stop
oi service restart
oi service set port 8090
oi service set tunnel off
oi service set disabled true
oi service unset web
oi service autostart on
```

`start` and `restart` read the saved settings. A setting change restarts a
running daemon when its flags would differ. `unset` returns a key to its default:
port 4173, web on, tunnel on, disabled off. `autostart` is wired for Windows
(`HKCU` Run entry). On other systems, add `oi service start` to your session
manager.

`oi service set disabled true` stops `oi` and `oi pair` from starting the daemon
on their own.

## pair and tokens

```sh
oi pair
oi pair --port 8090
oi tokens
oi tokens revoke <id>
```

`oi pair` starts the daemon when it is not running, then prints one local link,
one link per public URL, and a QR code. See
[Pairing and remote access](/oi/docs/pairing/).

## One shot runs

```sh
oi -p "summarise this repository"
oi -p "fix the test" --output-format json
oi --prompt-file prompt.txt --output-format stream-json
cat prompt.txt | oi --prompt-file -
```

| Flag | Meaning |
| --- | --- |
| `-p`, `--print` | Run one turn and print the answer. |
| `--prompt-file <path>` | Read the prompt from a file. `-` reads stdin. |
| `--output-format <fmt>` | `text` (default), `json`, or `stream-json`. |
| `--image <file>` | Attach an image. Repeatable. |
| `--file <file>` | Attach a file. Repeatable. |
| `--no-save` | Keep the session in memory only. Nothing is written to disk. |
| `-s`, `--session <id>` | Resume a session. |
| `-c`, `--continue` | Resume the latest session in this directory. |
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
object. With either format, oi writes no human rendering to stdout or stderr.

`text` prints the answer, then a dim footer with the model, session id, stop
reason, step count, and usage.

## Exit codes

| Code | Meaning |
| --- | --- |
| `0` | The command or turn succeeded. |
| `1` | An error. A failed turn, a missing session, or a rewind with conflicts. |
| `2` | A usage error, such as a missing argument. |
| `130` | A one shot turn that was cancelled. |
