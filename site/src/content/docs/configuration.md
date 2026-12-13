---
title: Configuration
summary: config.json, the project entry, and service settings.
order: 6
---

oi reads JSON. Files, then environment variables, then flags. Later values win,
key by key. Lists add up.

## Config files

| Path | What it holds |
| --- | --- |
| `~/.config/oi/config.json` | Your defaults. |
| `<project>/.oi/config.json` | Project settings, shared with the repository. |
| `~/.config/oi/projects.json` | Your own per-project settings, keyed by absolute project path. |
| `~/.config/oi/mcp.json` | MCP servers for every session. |
| `<project>/.oi/mcp.json` | MCP servers for sessions in that project. |

`XDG_CONFIG_HOME` moves the config directory to `$XDG_CONFIG_HOME/oi`. Without
it, oi uses `~/.config/oi`.

A repository's `.oi/config.json` is less trusted than your own files. It cannot
set `yolo`; it gets `auto` instead. Its hooks need your approval before they run.
It cannot re-enable shared skill roots, remove your skill exclusions, or add skill
roots outside the project. `auto_mode`, `plugins` network and secrets, and
`web_fetch` are read only from your own config.

A file that is not valid JSON stops the run with the file name and the problem.

## A config file

```json
{
  "model": "deepseek/deepseek-v4-pro",
  "effort": "max",
  "permission_mode": "auto",
  "write_roots": ["/tmp/scratch"]
}
```

| Key | Values | Default |
| --- | --- | --- |
| `model` | `provider/model`. | `anthropic/claude-opus-5-5` |
| `effort` | `none`, `minimal`, `low`, `medium`, `high`, `xhigh`, `max`. | `high` |
| `fast` | `true`/`false`, or `"on"`/`"off"`. | `false` |
| `permission_mode` | `auto`, `ask`, `yolo`, `read-only`. | `auto` |
| `prompt_cache` | `5m`, `1h`, `off`. | `5m` |
| `sandbox` | `off`, `on`, `require`. | `off` |
| `network` | Allow outbound network to shell, MCP, web tools, plugins. | `true` |
| `write_roots` | Extra writable directories. | none |
| `max_steps` | Steps per turn. | `200` |
| `compact_threshold` | Input tokens before the conversation is compacted. | `400000` |
| `bash_timeout_ms` | Shell command timeout. | `120000` |
| `auto_update` | Install new releases in the background. | `true` |
| `titles` | Name new sessions with a small model: `true`, `false`, or a model. | `true` |
| `subagents` | `true`, `false`, or `"explicit"`. | `true` |
| `budget_usd` | Stop a turn when its estimated cost passes this. | none |
| `permissions` | `allow`, `ask`, `deny` rule lists. | none |
| `hooks` | Shell commands run during the loop. | none |
| `providers` | Custom providers and their keys. | none |

Picking a model, effort, fast mode, or permission mode in the UI saves it to
config. It goes to `.oi/config.json` when that file already sets the key, else to
your user config.

Custom providers live under `providers`. They take `api` (`anthropic-messages`,
`openai-responses`, `openai-completions`, or `google-generative-ai`), `base_url`,
`api_key`, `headers`, and a `models` map. `api_key` must be
`{"env": "VAR"}` or `{"keychain": "name"}`. A plaintext key is rejected.

```json
{ "model": "vllm/qwen3-coder",
  "providers": { "vllm": { "api": "openai-completions", "base_url": "http://gpu:8000/v1",
      "api_key": { "env": "VLLM_KEY" },
      "models": { "qwen3-coder": { "context": 262144, "max_output": 32768, "reasoning": true } } } } }
```

## The projects file

`projects.json` maps an absolute project path to a config object:

```json
{
  "/home/me/src/app": {
    "model": "openai/gpt-6.2-sol",
    "permissions": { "allow": ["bash(zig build *)"] }
  }
}
```

`oi` and the HTTP API write project rules here. An "always allow" answer in an
approval prompt also lands here. Relative path rules are resolved against the
project directory, so a moved checkout still matches.

## MCP servers

Server entries go in `mcp.json`. Use `command` for a stdio server and `url` for a
remote one:

```json
{ "servers": {
    "github": { "command": "github-mcp", "args": ["stdio"],
      "env": { "GITHUB_TOKEN": { "keychain": "github" } } },
    "docs": { "url": "https://mcp.example.com/mcp",
      "headers": { "X-Api-Key": { "env": "DOCS_KEY" } } } } }
```

Secrets in `env` and `headers` must be `{"keychain": "name"}` or
`{"env": "VAR"}`. Servers start lazily. A session in a project uses that
project's servers.

## The data directory

The data directory is `~/.local/share/oi`. `XDG_DATA_HOME` moves it to
`$XDG_DATA_HOME/oi`.

| File or folder | What it holds |
| --- | --- |
| `secret` | The API secret. It is the Basic password and the Bearer token. |
| `serve.json` | The running daemon: URL, token, pid, port, web, tunnel. |
| `service.json` | Saved settings: `port`, `web`, `tunnel`, `disabled`. |
| `tokens.json` | Paired devices: id, name, SHA-256 of the token, created and revoked times. |
| `oi.db` | The event store. |
| `tunnel/` | The tunnel identity: `tunnel.json`, `token`, `certificate.pem`, `chain.pem`, `private-key.pem`. |
| `shell/` | Logs from HTTP-started shells, as `<id>.log`. |
| `tool-output/` | Long tool results, spilled per session. |

`serve.json` records a daemon. A pid is trusted only when its port answers
`/health`, so a stale record does not point at a dead process.

The service settings are written by `oi service set` and by
`oi serve --daemon`:

```json
{"port":4173,"web":true,"tunnel":true,"disabled":false}
```

## Environment variables

| Variable | Effect |
| --- | --- |
| `OI_MODEL` | Sets the model. Overrides the config files. |
| `OI_PROVIDER` | Sets the provider. |
| `OI_DB` | Sets the event store path. |
| `OI_SERVE_TOKEN` | Sets the daemon token, overriding the generated secret. |
| `OI_MODELS_URL` | Points at a catalog URL in the models.dev format. |
| `OI_OFFLINE` | Turns catalog and subscription model fetching off. |
| `OI_TUNNEL_DEBUG` | Traces every tunnel frame to stderr. |
| `OI_KEYCHAIN_FILE` | Uses a file instead of the OS keychain for secrets. |
| `OI_NO_BROWSER` | Prints sign-in URLs instead of opening a browser. |
| `OI_NO_UPDATE` | Turns the daily update check off. |
| `OI_SHELL` | Uses another shell for the `bash` tool. |
| `OI_SANDBOX_HELPER` | Points the sandbox at another oi binary. |
| `OI_RELEASES_URL` | Points the updater at another release feed. |
| `OI_CODEX_ISSUER`, `OI_GROK_ISSUER` | Point the subscription OAuth endpoints elsewhere. |
| `OI_MOCK_SCRIPT`, `OI_MOCK_RECORD` | Run against a scripted mock provider, and record its requests. |
| `XDG_CONFIG_HOME`, `XDG_DATA_HOME`, `XDG_CACHE_HOME` | Move the config, data, and cache directories. |

Provider API key variables work too, such as `ANTHROPIC_API_KEY` or
`GEMINI_API_KEY`. A key set in config wins over the environment, which wins over
the keychain.

## Precedence

From weakest to strongest:

1. Built-in defaults.
2. `~/.config/oi/config.json`.
3. `.oi/config.json` in the project.
4. That project's entry in `projects.json`.
5. `OI_PROVIDER`, `OI_MODEL`, and `OI_DB`.
6. Flags for one run, such as `-m`, `--effort`, `--sandbox`, and `--write-root`.

Values replace earlier values key by key. Lists add up: `write_roots`, permission
rules, and hooks from every file apply together.

A resumed session continues on the model it last used, unless `-m` is given.
