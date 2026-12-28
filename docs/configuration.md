# Configuration

oi reads JSON configuration from three files. A later file wins, key by key:

1. `~/.config/oi/config.json`: your defaults.
2. `.oi/config.json` in the project: shared with the repository.
3. `~/.config/oi/projects.json`, keyed by project path: your own per-project configuration. "Always allow" answers are saved here.

Flags and `OI_MODEL` override the configuration for one run. Lists (`write_roots`, permission rules, hooks) add up across files.

```json
{
  "model": "deepseek/deepseek-v4-pro",
  "effort": "max",
  "permission_mode": "auto",
  "write_roots": ["/tmp/scratch"]
}
```

| Key | Values | Default |
|---|---|---|
| `model` | `provider/model`; see [Providers](providers.md) | `anthropic/claude-opus-5-5` |
| `effort` | `none`, `minimal`, `low`, `medium`, `high`, `xhigh`, `max` | `high` |
| `fast` | `true`/`false` (or `"on"`/`"off"`): fast mode where the model has it; see [Fast mode](providers.md#fast-mode) | `false` |
| `permission_mode` | `auto`, `ask`, `yolo` or `read-only`; see [Permission modes](permissions.md#permission-modes) | `auto` |
| `auto_mode` | the auto-mode reviewer: `model`, and `environment`, `allow` and `deny` lists; see [Auto mode](permissions.md#auto-mode). Read only from your own configuration | |
| `providers` | custom providers and keys; see [Providers](providers.md) | |
| `prompt_cache` | `5m`, `1h` or `off` | `5m` |
| `theme` | `auto`, `system`, `dark`, `light`, `mono`, or a theme file name; see [Themes](#themes) | `auto` |
| `keys` | `{"editor", "undo", "model", "agent", "palette"}`: the key after `ctrl+x` for each leader action, and the command-menu key, which is `ctrl+p` | `e`, `u`, `m`, `a`, `ctrl+p` |
| `sandbox` | `off`, `on` (run shell, hooks and stdio MCP servers in the OS sandbox) or `require` (refuse to run them without one); see [Security model](security.md) | `off` |
| `network` | allow outbound network for shell, MCP, web tools and plugins | `true` |
| `write_roots` | extra writable directories | |
| `max_tokens` | output token cap per request (`0` = model's own limit, fallback `64000`) | model limit |
| `max_steps` | steps per turn | `200` |
| `compact_threshold` | the most input tokens before the conversation is compacted; a model with a smaller context window compacts earlier (see [Context](tools.md#context)) | `400000` |
| `bash_timeout_ms` | shell command timeout | `120000` |
| `auto_update` | install new releases in the background | `true` |
| `titles` | name new sessions with a small model: `true`, `false`, or the `provider/model` to use | `true` |
| `codemode_mem_mb`, `codemode_timeout_ms` | Codemode memory and time limits | `64`, `60000` |
| `plugin_mem_mb` | memory cap per plugin | `128` |
| `plugins` | per-plugin `enabled`, `options`, `net` (hosts that `oi.fetch` can reach) and `secrets` (credentials it sends); `net` and `secrets` come only from your own configuration. See [Plugins](plugins.md#settings) | |
| `subagents` | `true`, `false`, or `"explicit"` (delegate only when asked) | `true` |
| `subagent_max_parallel` | sub-agents running at once | `6` |
| `subagent_max_depth` | how deep sub-agents nest | `1` |
| `budget_usd` | stop a turn once its estimated cost passes this | none |
| `permissions` | allow, ask and deny rules; see [Permission rules](permissions.md#permission-rules) | |
| `hooks` | shell commands run during the loop; see [Hooks](hooks.md) | |
| `skills` | `{"shared_roots": true \| false, "exclude": ["name"], "roots": ["dir"]}`: disable shared `.agents/skills` roots, exclude skills by name, or add extra skill directories; see [Skills](prompts.md#skills). A project `.oi/config.json` cannot re-enable `shared_roots`, remove your exclusions, or add `roots` outside the project | `shared_roots: true` |
| `web_fetch` | `{"allow_private_dns": true \| false}`: allow hostnames whose DNS resolves to a private IP (for fake-IP / TUN proxies such as Mihomo, Clash, Surge, or Tailscale); literal local, private, and cloud-metadata hosts/IPs stay refused. Read only from your own configuration | `allow_private_dns: false` |
| `web_search` | `{"provider": "brave" \| "tavily" \| "exa" \| "searxng" \| "duckduckgo", "url", "api_key": {"env" \| "keychain"}}`: the search backend; `searxng` needs `url` | auto |

The UI saves a model, effort, fast mode, or permission mode selection to the configuration. If `.oi/config.json` already sets the key, the UI writes the value there. Otherwise, the UI writes it to your user configuration.

A repository `.oi/config.json` cannot run commands on its own. Its hooks need your approval. See [Hooks](hooks.md).

## Themes

The `theme` key picks the colors of the full-screen UI.

| Name | Colors |
| --- | --- |
| `auto` | the terminal's own palette (default) |
| `system` | the same as `auto` |
| `dark` | built-in dark palette |
| `light` | built-in light palette |
| `mono` | no color; bold, dim, italic, underline and reverse stay |

`/theme` lists the theme names and switches the theme at once. The pick saves the name to the configuration file.

A file named `<name>.json` in `<config>/themes/` or `<cwd>/.oi/themes/` adds a theme called `<name>`. The project file overrides the global file. A file sets the roles it needs. A role that the file leaves out keeps the terminal color.

```json
{"colors": {"accent": "#7aa2f7", "success": "#9ece6a", "error": "#f7768e", "warn": "#e0af68", "steer": "#bb9af7", "muted": "#8993b5", "text": "#c0caf5"}}
```

The roles map to the eight ANSI colors the UI paints with. The accent role is cyan, success is green, error is red, warn is yellow, steer is magenta, muted is bright black, and text is white. The text role also paints plain text that has no color of its own. A light theme uses dark text, and a dark theme uses light text.

Five more roles set the surfaces: `bar` (header and status bar background), `selection` (selected menu row), `border` (boxes and the ask badge), `scroll` (scrollbar thumb) and `scroll_active` (dragged thumb). If a theme file sets `text` but no surfaces, it picks the dark or light surface set from the brightness of `text`.
