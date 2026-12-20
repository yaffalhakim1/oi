# Tools

| Tool | What it does |
| --- | --- |
| `read` | read a text file, a directory listing, or an image |
| `write`, `edit` | create or overwrite a file; replace an exact string. Both can be [rewound](rewind.md) |
| `bash` | run a command (in the sandbox when it's on; `write_paths` names other directories it writes to); `run_in_background` for dev servers and watchers |
| `bash_output`, `bash_kill` | read a background shell's output; stop it |
| `grep` | regex search over file contents, respecting `.gitignore` |
| `glob` | find files by glob, newest first, respecting `.gitignore` |
| `web_fetch` | fetch a URL as Markdown, text or an image |
| `web_search` | search the web |
| `agent` | start a [sub-agent](subagents.md) |
| `question` | ask the user one or more multiple-choice questions and wait for the answers; a free-form answer is always offered |
| `session_rename` | rename a session; the default is the current one, and another session must be in this project |
| `skill` | load one installed skill's instructions for the current task |
| `tool_search`, `codemode` | find more tools; run a script that chains tool calls (see [Codemode](codemode.md)) |

`grep` and `glob` are built in, so they work the same everywhere without `rg`. They skip `.git` and credential stores.

With the plugin plane on, every active tool is listed in the request: the built-ins, `agent`, `tool_search`, `codemode`, every plugin tool, the cached MCP tools (up to 64) and the background shell readers (`bash_output`, `bash_kill`). The system prompt also names each tool with a short purpose, so the model does not need to search for a tool that is already there. A tool stays out of the list when the scope's allowlist blocks it, when its class is blocked by read-only mode or `--no-net`, or when its MCP server has no cached catalog yet. `tool_search` lists all plugin and MCP tools again, finds tools past the up-front cap, and refreshes a server whose tool list changed.

Calls the model makes in one step run in parallel, with one exception: a call that touches a file an earlier `write` or `edit` in the same step changes waits for it. That covers a `read`, `write` or `edit` of the same file, and any `grep`, `glob`, `bash`, `codemode` or `agent` call. Two edits of one file never race, and a `read` placed after an edit sees it.

## Long output

A result longer than about 30 KB is saved whole to `<data dir>/tool-output/<session>/` and the model sees its beginning and end, cut at whole lines, with the file's path. It can then page through the rest with `read` (offset and limit) or search it with `grep`. Shell output keeps more of its end, where errors and the exit code are. Saved outputs are removed once their session has been idle for 14 days.

`read` itself stops at about 30 KB of whole lines and says which `offset` to continue from.

## Context

Before each model call, oi estimates the request's size: the provider's count for the last call, plus what was added since. When it crosses the compaction point, the conversation is summarized. The compaction point is `compact_threshold`, or 85% of the model's context window after room for the reply, whichever is lower.

A compaction keeps the most recent messages verbatim (up to about 20k tokens, and at least the last model turn and its results) and replaces the rest with a summary. The summary carries forward:

- the user's own messages, verbatim (the last 8, each up to 4 KB);
- the files read and changed so far;
- plugin and MCP tools in the request, which stay callable.

Usually the summary request reuses the cached conversation, so it costs little. When the conversation is too large to resend, oi summarizes a shortened transcript instead, with tool output cut. If the provider still rejects a request as too long for the model's window, oi compacts and retries the request, at most twice per turn.

Other recoveries in the loop:

- **Cut-off replies.** A reply that hits the output limit (`max_tokens`) is continued, and the limit is raised to the model's own for the rest of the turn. A tool call cut off mid-way is not run; the model is asked to re-issue it in smaller pieces. A reply that spent the whole limit on reasoning lowers the reasoning effort one level. Three cut-offs in a row end the turn.
- **Empty replies.** An empty reply is answered once with a request to continue.
- **Repeated failures.** A call that fails a second time with the same tool and input is flagged to the model. On the fourth failure the turn stops (a sub-agent writes its report first).
- **Provider errors.** Rate limits, overload and server errors are retried up to 8 times. The wait follows the provider's `Retry-After` when it sends one, and otherwise doubles from 1 s (up to 60 s), with jitter.

## Web

`web_fetch` and `web_search` are off with `network: false` or `--no-net`. `web_fetch` refuses local and private addresses unless a `web_fetch(domain:...)` rule allows the host. Behind a fake-IP / TUN proxy (Mihomo, Clash, Surge, Tailscale), set `"web_fetch": { "allow_private_dns": true }` in `~/.config/oi/config.json` (or `~/.config/oi/projects.json`) to allow DNS-resolved private IPs while still blocking literal local, private, and cloud-metadata hosts/IPs.

`web_search` uses the `web_search` backend from config, otherwise the first of `BRAVE_API_KEY`, `TAVILY_API_KEY` or `EXA_API_KEY` that is set, otherwise DuckDuckGo.
