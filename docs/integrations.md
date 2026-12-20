# Integrations

oi can be driven by other programs in three ways. A browser can also drive it with the web UI. All of them share sessions, approvals and sub-agents with the terminal UI.

## ACP (`oi rpc`)

`oi rpc` speaks [ACP](https://agentclientprotocol.com) over stdio for editors and other clients. It supports v2 (schema `v2.0.0-beta.4`) and v1 (schema `v1.22`). `initialize` picks the version the client asks for.

- Methods: `initialize`, `session/new`, `session/list`, `session/resume`, `session/close`, `session/prompt`, `session/cancel`, `session/set_config_option` (`model`, `mode`, `effort`, and `fast` on models that have it) and `$/cancel_request`.
- Extensions: `_oi/tree`, `_oi/rewind`, `_oi/models`, `_oi/checkpoint/export` and `_oi/checkpoint/import`.
- Prompts accept text, images and resources. Slash commands are advertised as `availableCommands`.
- Approvals arrive as `session/request_permission`. A file change includes its diff.
- MCP servers in `session/new` and `session/resume` (`mcpServers`, `stdio` and `http`) belong to that session and its sub-agents. They sit beside the `mcp.json` servers. Other sessions do not see them.
  - A resume with a list replaces the session's servers. A resume without a list keeps them.
  - Stdio servers run in the session's `cwd`. Sessions that send the same server from the same `cwd` share one process. The daemon stops a server when no session uses it.
  - The daemon redacts their `env` and `headers` values like any credential. A name accepts `[A-Za-z0-9-]`, and other characters become `-`. The daemon refuses a name already taken by `mcp.json` or used twice in one list, with `-32602`.
- Sub-agents are ACP child sessions. The daemon announces them with `subagent_update`. A child only accepts `session/cancel`.
- Titles arrive as `session_info_update`. The first line of the first message arrives right away. A small model then writes a short title (see `titles` in [Configuration](configuration.md)).

### v1

v1 clients get the same sessions, tools and approvals in the shape of v1.

- Methods: `initialize`, `authenticate`, `session/new`, `session/load`, `session/list`, `session/resume`, `session/close`, `session/prompt`, `session/cancel`, `session/set_mode`, `session/set_config_option` and the `_oi/*` extensions.
- Authentication: `initialize` advertises `oi` in `authMethods`. This method uses configured credentials: API keys from environment variables, configuration or the OS keychain, or an existing `oi login` subscription. The client can advertise terminal auth (`auth.terminal: true` or `_meta["terminal-auth"]: true`). Then `initialize` also advertises `login-codex` and `login-grok` (`type: "terminal"`, `args: ["login", "codex"|"grok"]`). `authenticate` accepts `oi`. It rejects unknown or terminal method ids with `-32602`.
- Prompts answer `{stopReason}` when the turn ends. A failed turn is a JSON-RPC error. A cancelled turn answers `cancelled`. There is no `state_update`.
- History: `session/load` replays the current branch as chunks and tool calls before it answers. `session/resume` does not replay.
- Modes: the permission modes (`ask`, `auto`, `yolo`, `read-only`) are also session `modes`. They stay in step with the `mode` configuration option.
- Approvals: the tool call is sent as `pending` first. `session/request_permission` then refers to it.
- Sub-agents appear as child sessions only when the client advertises `subagents`. Otherwise the root session asks their approvals, and the daemon does not send their other updates. The parent's `agent` tool call carries the report. The daemon sends notices only when the client advertises `session.notices`.
- MCP servers in `session/new`, `session/load` and `session/resume` work as above. A load with a list replaces the session's servers. A stdio server has no `type` in v1. The daemon refuses `sse` servers, and `mcpCapabilities` advertises `http` only.

## HTTP (`oi serve`)

`oi serve` runs a local HTTP API with server-sent events. The default port is 4173. The full specification is at `GET /openapi.json`.

- Access: the daemon creates one API secret at `<data>/secret` on the first run. It uses that secret as the HTTP Basic password for user `oi` and as a Bearer token.
  - Every `/v1` route needs a credential in one of these forms: HTTP Basic with user `oi` and the secret, Bearer with the secret or a session token, the `auth_token` query parameter, or the `oi_session_<port>` cookie. The daemon also accepts the plain `oi_session` cookie name.
  - A session token lasts 400 days. `DELETE /v1/tokens/{id}` or `oi tokens` revokes one paired device. The server secret is never revocable this way.
- Pairing: `GET /auth/connect/{code}` redeems a pairing code. A browser receives an HttpOnly session cookie and a redirect to `/`. A native client receives a token, the device name and the address list. `POST /auth/session` exchanges the raw secret for an HttpOnly session cookie. The cookie uses `SameSite=Lax` and adds `Secure` over the tunnel or an HTTPS proxy.
- Network rules: the daemon listens on `127.0.0.1` by default. It refuses requests from other websites. A browser's `Origin` must be this server or a page on this machine. It also checks the `Host` header. It refuses a name that is not loopback. An IP literal is allowed when the daemon listens beyond loopback. Add other names with `--allow-host`. `GET /health` needs no credential and says whether the daemon requires one. `GET /openapi.json` describes the routes.
- Other devices: `--host` alone listens on every interface, like `vite --host`, and prints a `Network:` URL per address (`Tailscale:` for a tailnet address). `--host <address>` listens on one. Either way a credential is always required. IP-address `Host` headers are accepted then. Add names such as a MagicDNS name with `--allow-host my-box.tailnet.ts.net`. Requests travel as plain HTTP, so use a private network (Tailscale, a VPN) or put a TLS proxy in front.
- `/v1` API: the versioned surface covers these areas.
  - Sessions: `GET /v1/sessions` lists root sessions with cursor paging, and `POST /v1/sessions` creates one. Other routes rename, delete, fork, move, archive, wait, compact, interrupt and read the family or children. `GET /v1/sessions/{id}/messages` projects the event log as messages.
  - Prompts: `POST /v1/sessions/{id}/prompts` starts a turn and answers `202`. It accepts `model`, `effort`, `fast`, `agent`, `images`, `files`, `wait` and `delivery`. `delivery: "steer"` joins the running turn at its next step. `delivery: "queue"` waits for the turn to end. A `409` means a turn is already running on that session.
  - Inbox: `GET /v1/sessions/{id}/inbox` lists pending prompts. `PATCH /v1/sessions/{id}/inbox/{prompt_id}` changes the delivery mode. `DELETE /v1/sessions/{id}/inbox/{prompt_id}` removes one.
  - Approvals and questions: `GET /v1/permissions` and `GET /v1/questions` list open requests. `POST /v1/permissions/{id}/reply` answers an approval. `POST /v1/questions/{id}/reply` answers or dismisses a question.
  - Files: `/v1/fs/list`, `/v1/fs/find`, `/v1/fs/read`, `/v1/fs/write` and `/v1/fs/watch` list, search, read, write and watch files.
  - VCS and worktrees: `/v1/vcs/status`, `/v1/vcs/diff`, `/v1/vcs/branches` and `/v1/vcs/init` read and initialize repositories. `GET /v1/branch` returns a branch name. `GET`, `POST` and `DELETE /v1/worktrees` list, add and remove worktrees.
  - Artifacts: `/v1/artifacts` and `/v1/sessions/{id}/artifacts` create and list artifacts. Versions, comments and reviews have their own routes.
  - Catalogs and service: `GET /v1/models`, `/v1/agents`, `/v1/skills`, `/v1/commands`, `/v1/info` and `/v1/health`. `POST /v1/pair` mints pairing codes. `/v1/tokens` lists and revokes devices.
  - Events: `GET /v1/events` is the resumable event stream.
- Events: `GET /v1/events` accepts `?session=`, `?after=` or a `Last-Event-ID` header. `?types=` filters by event type. The first frame is `stream.ready` with a `stream_id` and the cursor.
  - Durable frames come from the event log and carry an SSE `id:` line and fields `id`, `seq`, `type`, `session_id`, `at_ns` and `data`. A client sends the last id as `Last-Event-ID` to resume replay after a disconnect.
  - Live frames come from kernel updates and carry `type`, `session_id`, `at_ns`, `ephemeral: true` and `data`.
  - Two sentinel frames close the stream. `stream.expired` means the cursor is not on the session's branch. `stream.overflow` means the live queue reached 1024 frames.
- Unversioned routes: the web UI uses these older routes. They accept Bearer with the secret or a session token, `?token=` with the raw secret, or the session cookie. They do not accept HTTP Basic.
  - Web pages: `/`, `/index.html` and `/s/{id}` serve the single-page app when `--web` is set. `GET /health` needs no auth. `GET /openapi.json` returns the OpenAPI document.
  - Sessions: `/session` lists and creates sessions. `/session/{id}` shows, renames and deletes one. `/session/{id}/prompt` starts a turn, `/session/{id}/cancel` cancels it, and `/session/{id}/rewind` moves the head. `/session/{id}/fork`, `/move`, `/children`, `/jobs`, `/checkpoint`, `/tree` and `/inbox` cover the rest.
  - Events: `GET /events` streams updates as `event: <kind>` and `data: <Update>` frames. `?session=` filters to one session and its sub-agents. The daemon sends a keepalive comment every 15 seconds.
  - Approvals and questions: `GET /permission` lists open approvals, and `POST /permission/{id}` answers one. `GET /question` lists open questions, and `POST /question/{id}` answers or dismisses one.
  - Projects and files: `GET`, `POST` and `DELETE /project` manage project directories. `GET /fs?path=` lists a directory, and `&files=1` also lists its files. `POST /upload?name=` saves a file under `<data>/uploads/` with a 32 MB limit and returns its `path`. Mention it as `@path` in a prompt.
  - Catalogs and import: `GET /models`, `/commands`, `/agents` and `/branch` list models, commands, agents and the current branch. `POST /checkpoint` imports a checkpoint document.

## Web UI (`oi serve --web`)

`oi serve --web` serves the web UI from the same port. Open `http://127.0.0.1:4173/`.

The daemon prints a link with the secret after `#` (`/#token=…`). The fragment never reaches a server log or a Referer header. The page reads the token and exchanges it with `POST /auth/session` for an HttpOnly session cookie. The browser does not store the raw token again. If the token is missing or refused, the page shows an access token form. Paste the token from `serve.json`, or open the link the daemon printed.

To use the UI from a phone, run `oi serve --web --host` and open the `Network:` or `Tailscale:` link it prints. Tailscale is the safer choice.

The sidebar groups sessions by project. The New Chat item opens the home page. The home page picks the project the session starts in. To add a project, type its path on the home page and press Enter.

The UI streams turns, shows tool calls and their output, and asks for approvals with the diff. It picks the model per prompt and expands slash commands. The paperclip attaches images, and the upload button saves a file from this device. `@path` mentions attach files, and pasted images work too. "Edit from here" rewinds to an earlier message, and the page exports checkpoints. Sub-agent approvals appear in their parent session.

The page is a single file embedded in the binary. It is served without a credential, cannot be framed by another site, and renders model output through a sanitizer.

## C library (`liboi`)

`zig build lib` builds `liboi` and `oi.h`. Link with `-loi` on Linux and macOS. The main calls are `oi_open`, `oi_session_new`, `oi_prompt` (with an update callback), `oi_cancel`, `oi_set_approval` and `oi_close`. See `include/oi.h` and `tests/c_abi_test.c`.

Set `OI_SANDBOX_HELPER=/path/to/oi` so shell and MCP children are still sandboxed when oi is embedded.
