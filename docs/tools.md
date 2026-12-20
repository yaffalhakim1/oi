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

With the plugin plane on, the request lists every active tool. The list includes the built-ins, `agent`, `tool_search`, `codemode`, every plugin tool, up to 64 cached MCP tools and the background shell readers (`bash_output`, `bash_kill`). The system prompt also names each tool with a short purpose. The model therefore does not need to search for a tool that is already in the list. A tool stays out of the list when the allowlist of the scope blocks it. A tool also stays out when read-only mode or `--no-net` blocks its class, or when its MCP server has no cached catalog yet. oi loads the MCP catalogs before the first model step of a turn. `tool_search` lists all plugin and MCP tools again. It finds tools past the up-front cap, and it refreshes a server whose tool list changed.

Calls the model makes in one step run in parallel, with one exception. A call that touches a file that an earlier `write` or `edit` in the same step changes waits for it. That covers a `read`, `write` or `edit` of the same file, and any `grep`, `glob`, `bash`, `codemode` or `agent` call. Two edits of one file never race. A `read` placed after an edit sees the edit.

## Long output

oi saves a result longer than about 30 KB whole to `<data dir>/tool-output/<session>/`. The model sees its beginning and end, cut at whole lines, and the path of the file. It can then page through the rest with `read` (offset and limit) or search it with `grep`. Shell output keeps more of its end, where errors and the exit code are. oi removes saved outputs once their session has been idle for 14 days.

`read` itself stops at about 30 KB of whole lines and reports the `offset` to continue from.

## Context

Before each model call, oi estimates the size of the request. It adds the provider's count for the last call to what was added since. When the estimate crosses the compaction point, oi summarizes the conversation. The compaction point is `compact_threshold`, or 85% of the model's context window after room for the reply, whichever is lower.

A compaction keeps the most recent messages verbatim (up to about 20k tokens, and at least the last model turn and its results). It replaces the rest with a summary. The summary carries forward:

- the user messages, verbatim (the last 8, each up to 4 KB).
- the files read and changed so far.
- plugin and MCP tools in the request, which stay callable.

Usually the summary request reuses the cached conversation, so it costs little. When the conversation is too large to resend, oi summarizes a shortened transcript instead, with tool output cut. If the provider still rejects a request as too long for the model's window, oi compacts and retries the request, at most twice per turn.

Other recoveries in the loop:

- Cut-off reply: oi continues a reply that hits the output limit (`max_tokens`). It raises the limit to the model's own for the rest of the turn. A tool call cut off mid-way is not run. oi asks the model to re-issue the call in smaller pieces. A reply that spent the whole limit on reasoning lowers the reasoning effort one level. Three cut-offs in a row end the turn.
- Empty reply: oi answers an empty reply once with a request to continue.
- Repeated failure: oi flags a call to the model when it fails a second time with the same tool and input. On the fourth failure the turn stops. A sub-agent writes its report first.
- Provider error: oi retries rate limits, overload and server errors up to 8 times. The wait follows the provider's `Retry-After` when it sends one. Otherwise the wait doubles from 1 s (up to 60 s), with jitter.

## Web

`web_fetch` and `web_search` are off with `network: false` or `--no-net`. `web_fetch` refuses local and private addresses unless a `web_fetch(domain:...)` rule allows the host. Behind a fake-IP / TUN proxy (Mihomo, Clash, Surge, Tailscale), set `"web_fetch": { "allow_private_dns": true }` in `~/.config/oi/config.json` (or `~/.config/oi/projects.json`). This setting allows DNS-resolved private IPs. It still blocks literal local, private, and cloud-metadata hosts/IPs.

`web_search` uses the `web_search` backend from configuration, otherwise the first of `BRAVE_API_KEY`, `TAVILY_API_KEY` or `EXA_API_KEY` that is set, otherwise DuckDuckGo.
