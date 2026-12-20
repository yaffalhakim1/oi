---
title: Configuration
summary: Configuration files, keys, data files, and environment variables.
order: 11
---

oi reads JSON configuration from three places. A later file wins, key by key.
Lists add up across files.

## Files

| Path | What it holds |
| --- | --- |
| `%USERPROFILE%\.config\oi\config.json` | Your defaults. |
| `<project>\.oi\config.json` | Project configuration, shared with the repository. |
| `%USERPROFILE%\.config\oi\projects.json` | Your per-project configuration, keyed by absolute path. |
| `%USERPROFILE%\.config\oi\mcp.json` | MCP servers for every session. |
| `<project>\.oi\mcp.json` | MCP servers for that project. |

A repository `.oi\config.json` file is less trusted than your own files. It cannot
set `yolo`: the server uses `auto` instead. Its hooks need approval before they
run. `auto_mode`, plugin secrets, `web_fetch`, and plugin network grants come
only from your own configuration files.

A file that is not valid JSON stops the run with the file name and the
problem.

## Precedence

From weakest to strongest:

1. Built-in defaults.
2. `%USERPROFILE%\.config\oi\config.json`.
3. `.oi\config.json` in the project.
4. That project's entry in `projects.json`.
5. `OI_PROVIDER`, `OI_MODEL`, and `OI_DB`.
6. Flags for one run, such as `-m`, `--effort`, `--sandbox`, and
   `--write-root`.

Values replace earlier values key by key. Lists add up: `write_roots`,
permission rules, and hooks from every file apply together. A resumed session
continues on the model it last used, unless you pass `-m`.

## A configuration file

```json
{
  "model": "deepseek/deepseek-v4-pro",
  "effort": "max",
  "permission_mode": "auto",
  "write_roots": ["C:\\scratch"]
}
```

| Key | Values | Default |
| --- | --- | --- |
| `model` | `provider/model`. | `anthropic/claude-opus-5-5` |
| `effort` | `none`, `minimal`, `low`, `medium`, `high`, `xhigh`, `max`. Clamped per model. | `high` |
| `fast` | `true`, `false`, `"on"`, or `"off"`. Fast mode where the model has it. | `false` |
| `permission_mode` | `auto`, `ask`, `yolo`, `read-only`. | `auto` |
| `prompt_cache` | `5m`, `1h`, `off`. | `5m` |
| `theme` | `auto`, `system`, `dark`, `light`, `mono`, or a theme file name. Terminal UI only. | `auto` |
| `keys` | Leader keys for the terminal UI: `editor`, `undo`, `model`, `agent`, and `palette`. | `e`, `u`, `m`, `a`, `ctrl+p` |
| `sandbox` | `off`, `on`, `require`. | `off` |
| `network` | Outbound network for shell, MCP, web tools, and plugins. | `true` |
| `write_roots` | Extra writable folders. | none |
| `max_tokens` | Output token cap per request. `0` uses the model's own limit. | model limit |
| `max_steps` | Steps per turn. | `200` |
| `compact_threshold` | Input tokens before compaction. A model with a smaller context window compacts earlier. | `400000` |
| `bash_timeout_ms` | Shell command timeout. | `120000` |
| `auto_update` | Install new releases in the background. | `true` |
| `titles` | Name sessions with a small model: `true`, `false`, or a `provider/model`. | `true` |
| `codemode_mem_mb`, `codemode_timeout_ms` | Codemode memory and time limits. | `64`, `60000` |
| `plugin_mem_mb` | Memory cap per plugin. | `128` |
| `plugins` | Per-plugin `enabled`, `options`, `net`, and `secrets`. | none |
| `subagents` | `true`, `false`, or `"explicit"`. | `true` |
| `subagent_max_parallel` | Sub-agents that run at once. | `6` |
| `subagent_max_depth` | How deep sub-agents nest. | `1` |
| `budget_usd` | Stop a turn when its estimated cost passes this value. `0` means no budget. | none |
| `permissions` | `allow`, `ask`, and `deny` rule lists. | none |
| `hooks` | Shell commands that run during the loop. | none |
| `auto_mode` | The auto-mode reviewer: `model`, and `environment`, `allow`, and `deny` lists. | none |
| `providers` | Custom providers and their keys. | none |
| `skills` | `shared_roots`, `exclude`, and `roots` for skill discovery. | `shared_roots: true` |
| `web_fetch` | `{"allow_private_dns": true}` for fake-IP or TUN proxies. | `false` |
| `web_search` | `{"provider": "brave" | "tavily" | "exa" | "searxng" | "duckduckgo", "url", "api_key"}`. | auto |

`keys` and `theme` apply to the terminal UI, not the web client. `keys` takes
one printable character for each of `editor`, `undo`, `model`, and `agent`, and
case does not matter. An unusable value is ignored, and the first action to
claim a key keeps it. `palette` takes `ctrl+p` or one printable character. A
`ctrl+` value other than `ctrl+p` is ignored.

A model, effort, fast mode, or permission mode that you pick in the UI is saved
to configuration. It goes to `.oi\config.json` when that file already sets the
key. In other cases, it goes to your user configuration.

A model change in a running session writes only the `model` key and leaves the
rest of the file as it was.

## Custom providers

Custom providers take these keys:

| Key | Meaning |
| --- | --- |
| `api` | `anthropic-messages`, `openai-responses`, `openai-completions`, or `google-generative-ai`. |
| `base_url` | The server address. |
| `api_key` | Must be `{"env": "VAR"}` or `{"keychain": "name"}`. A plaintext key is rejected. |
| `headers` | Extra request headers. |
| `models` | A map of model definitions. |

## Project configuration

`projects.json` maps an absolute path to a configuration object:

```json
{
  "C:\\src\\app": {
    "model": "openai/gpt-6.2-sol",
    "permissions": { "allow": ["bash(zig build *)"] }
  }
}
```

`oi` and the API write project rules here. An "always allow" answer in an
approval prompt also lands here. Relative path rules resolve against the
project folder, so a moved checkout still matches.

## Themes

The `theme` key picks the colors of the terminal UI. The [Terminal UI](/oi/docs/tui/#themes) page lists the theme names and the custom theme file format. Run `/theme` to list the names and switch at once. The choice is saved to the configuration file.

## MCP servers

Use `command` for a stdio server and `url` for a remote server:

```json
{ "servers": {
    "github": { "command": "github-mcp", "args": ["stdio"],
      "env": { "GITHUB_TOKEN": { "keychain": "github" } } },
    "docs": { "url": "https://mcp.example.com/mcp",
      "headers": { "X-Api-Key": { "env": "DOCS_KEY" } } } } }
```

Secrets in `env` and `headers` must be `{"keychain": "name"}` or
`{"env": "VAR"}`. See [MCP](/oi/docs/mcp/) for the protocol and the login
steps.

## Data folder

The data folder is `%USERPROFILE%\.local\share\oi`.

| File or folder | What it holds |
| --- | --- |
| `secret` | The API secret. |
| `serve.json` | The running daemon: URL, token, pid, port, web, and tunnel. |
| `service.json` | Saved settings: `port`, `web`, `tunnel`, and `disabled`. |
| `supervisor.json` | The pid of the supervisor process. |
| `tokens.json` | Paired devices: id, name, SHA-256 of the token, and created and revoked times. |
| `secrets.json` | Stored secrets on a machine without an OS keychain. Only your user can read it. |
| `oi.db` | The event store. |
| `tunnel\` | The tunnel identity: `tunnel.json`, `token`, certificates, and the private key. |
| `shell\` | Logs from HTTP-started shells, as `<id>.log`. |
| `uploads\` | Files that a client uploaded for a prompt. |
| `tool-output\` | Long tool results, saved per session. |
| `artifacts\blobs\` | Artifact content, stored by hash. |

A pid in `serve.json` is trusted only when its port answers `/health`, so a
stale record does not point at a dead process.

```json
{"port":4173,"web":true,"tunnel":true,"disabled":false}
```

## Environment variables

| Variable | Effect |
| --- | --- |
| `OI_MODEL` | Sets the model. Overrides the configuration files. |
| `OI_PROVIDER` | Sets the provider. |
| `OI_DB` | Sets the event store path. |
| `OI_SERVE_TOKEN` | Sets the daemon token, overriding the generated secret. |
| `OI_MODELS_URL` | Points at a catalog URL in the models.dev format. |
| `OI_OFFLINE` | Turns catalog and subscription model fetching off. |
| `OI_TUNNEL_DEBUG` | Traces every tunnel frame to stderr. |
| `OI_KEYCHAIN_FILE` | Uses a file instead of the OS keychain for secrets. |
| `OI_NO_BROWSER` | Prints sign-in URLs instead of opening a browser. |
| `OI_NO_UPDATE` | Turns the daily update check off. |
| `OI_NO_DAEMON` | Stops `oi` from starting the daemon. Tests use this. |
| `OI_SHELL` | Uses another shell for the `bash` tool. |
| `OI_SANDBOX_HELPER` | Points the sandbox at another oi binary. |
| `OI_RELEASES_URL` | Points the updater at another release feed. |
| `OI_CODEX_ISSUER`, `OI_GROK_ISSUER` | Point the subscription OAuth endpoints elsewhere. |
| `OI_MOCK_SCRIPT`, `OI_MOCK_RECORD` | Run against a scripted mock provider, and record the requests. |
| `OI_VERSION`, `OI_INSTALL_DIR` | Pin the release and the folder for the install script. |

Provider API key variables work too, such as `ANTHROPIC_API_KEY` or
`GEMINI_API_KEY`. A key in configuration wins over the environment, which wins
over the keychain.
