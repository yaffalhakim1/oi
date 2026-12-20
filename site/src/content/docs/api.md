---
title: HTTP API
summary: The /v1 routes, the event stream, and authentication.
order: 5
---

The daemon answers two HTTP API surfaces: the `/v1` API for your own clients
and the unversioned routes that the bundled web client uses. This page covers
the main routes and the event stream. The full tables live in
[`docs/api.md`](https://github.com/yaffalhakim1/oi/blob/main/docs/api.md) in
the repository, which matches `src/serve.zig`.

## Base URL

`http://127.0.0.1:4173` by default, or the address that `oi service status`
prints. With the tunnel up, the public URL works too.

## Authentication

One secret protects the daemon. The secret lives in
`%USERPROFILE%\.local\share\oi\secret`. Send the secret in one of four forms:

| Form | Header or value |
| --- | --- |
| HTTP Basic | `Authorization: Basic base64("oi:" + secret)` |
| Bearer | `Authorization: Bearer <secret>`, or a paired session token |
| Query | `?auth_token=<base64("oi:" + token)>`, for clients that cannot set headers |
| Cookie | `oi_session_<port>`, set by a browser that redeems a pair link |

`GET /health` needs no authentication and reports whether the daemon uses a
token. Every `/v1` route needs a credential, including `GET /v1/health` and
`GET /v1/info`.

A device token is a session token signed by the secret, and it lives for 400
days. Pairing records each token with a device name. A revoked token fails in
every form. The secret itself is not in the device list and cannot be revoked.
See [Pairing and remote access](/oi/docs/pairing/#devices-and-revocation).

`POST /v1/pair` needs the server secret itself. A paired device token answers
`403`.

## Errors and limits

```json
{"error":{"code":"not_found","message":"no such session"}}
```

The codes are `bad_request`, `unauthorized`, `forbidden`, `not_found`,
`conflict`, `too_large`, `internal`, `method_not_allowed`, `not_a_directory`,
`not_a_repo`, `git_missing`, `no_base`, `already_a_repo`, and `failed`. The
routes that run a kernel command, such as prompts and rename, return the legacy
string shape `{"error":"..."}` on failure. The unversioned routes always use
the string shape.

| Limit | Value |
| --- | --- |
| JSON body | 32 MB |
| Upload | 32 MB |
| A file read | 8 MiB per request |
| A shell log | 64 MiB |
| An artifact body | 16 MiB |

Timestamps are integers in nanoseconds since the epoch, named `*_ns`.

## Routes

| Group | Routes | What it covers |
| --- | --- | --- |
| Service | `GET /v1/health`, `GET /v1/info`, `POST /v1/pair` | Health, version, port, URLs, capabilities, pair codes. |
| Sessions | `GET/POST /v1/sessions`, `GET/PATCH/DELETE /v1/sessions/{id}` | List, create, rename, delete, and read sessions. |
| Session controls | `POST .../fork`, `.../move`, `.../archive`, `.../unarchive`, `.../wait`, `.../compact` | Copy a branch, move, hide, wait for idle, and compact. |
| Session model and agent | `GET/POST .../model`, `GET/POST .../agent` | Read or set the model, effort, fast mode, and agent profile for later prompts. |
| Messages | `GET /v1/sessions/{id}/messages` | The transcript, paged by `after_seq` or `before_seq`. |
| Children and family | `GET .../children`, `GET .../family` | Sub-agent sessions, and the root with every descendant. |
| Turns | `POST /v1/sessions/{id}/prompts`, `.../interrupt` | Start, queue, steer, or stop a turn. |
| Prompt inbox | `GET .../inbox`, `PATCH/DELETE .../inbox/{prompt_id}` | List, re-deliver, or remove queued prompts. |
| Realtime | `GET /v1/events` | The resumable event stream. |
| Approvals and questions | `GET /v1/permissions`, `POST .../{id}/reply`, `GET /v1/questions`, `POST .../{id}/reply` | Open requests and their answers. |
| Rules | `GET/POST/DELETE /v1/permissions/rules` | Allow, ask, and deny rules. |
| Paired devices | `GET /v1/tokens`, `DELETE /v1/tokens/{id}` | List and revoke device tokens. |
| Catalogs | `GET /v1/models`, `/agents`, `/skills`, `/commands` | What a session can use. |
| Files | `GET /v1/fs/list`, `/find`, `/read`, `/watch`, `POST /v1/fs/write` | Browse, search, read, write, and watch files. |
| Artifacts | `/v1/artifacts`, `/v1/artifacts/{id}`, `.../versions`, `.../comments`, `.../reviews` | Reviewable deliverables, versions, comments, and decisions. |
| Shell and jobs | `POST/GET /v1/shell`, `GET .../shell/{id}`, `.../output`, `GET .../jobs` | HTTP-started commands and background shells. |
| Version control and worktrees | `/v1/vcs/status`, `/diff`, `/branches`, `/init`, `/v1/worktrees` | Status, patches, branches, and worktrees. |

`GET /v1/sessions` supports these query values:

| Query | Effect |
| --- | --- |
| `cwd` | Filter by an exact folder path. |
| `cursor` | Start after the session id from the previous `next_cursor`. |
| `limit` | Page size. Default 50, clamped to 1..500. |
| `q` | Search session titles, case-insensitive. |
| `archived` | `1` lists archived sessions instead of active ones. |

A session object carries `id`, `title`, `cwd`, `head`, `events`,
`created_ns`, `updated_ns`, `busy`, `archived`, `model`, `agent`, `effort`, and
`fast`.

`POST /v1/sessions/{id}/wait?timeout_ms=` holds until the session is idle or
the timeout passes. The default timeout is 25000 ms, clamped to 0..120000 ms.
The reply is `{session_id, busy, timed_out, head}`. The body is ignored.

`GET /v1/info` returns the version, port, URLs, tunnel URL, and a capabilities
list:

```json
["sessions","messages","prompts","permissions","questions","models","commands","files","vcs","artifacts","events","inbox","children","jobs","shell","compact","fork","family","wait","search","archive"]
```

## Prompts

`POST /v1/sessions/{id}/prompts` starts a turn or adds the prompt to the
session inbox. The body accepts these fields:

| Field | Meaning |
| --- | --- |
| `text` | The prompt text. Required unless `images` or `files` is non-empty. |
| `model` | `provider/model`. Defaults to the session model, then the last used model, then the configured default. |
| `effort` | `none`, `minimal`, `low`, `medium`, `high`, `xhigh`, or `max`. |
| `fast` | Boolean fast mode. |
| `agent` | An agent profile name from `GET /v1/agents`. An unknown name answers `400 unknown agent "<name>"`. |
| `delivery` | `steer` or `queue`. The default on a busy session is `queue`. |
| `steer` | The older boolean form of `delivery: "steer"`. |
| `wait` | Hold the reply until the turn ends. A busy session answers `409`. |
| `id` | A client id of at most 255 bytes, for idempotent retries. |
| `images` | An array of `{media_type, data}`. `data` is base64. PNG, JPEG, GIF, or WebP, at most 5 MB and 8000 pixels per side. |
| `files` | An array of `{data, name?, media_type?}` with base64 data, or `{uri, name?}`. A `data:` URI is decoded; a `file:` URI is ignored. |
| `skills` | An array of `{id}`. Each `id` is a skill name or path from `GET /v1/skills`. The instructions join the prompt as one text block. |

When a request omits `model`, `agent`, or `effort`, the server uses the
session selection from `POST .../model` and `POST .../agent`. When it omits
`fast`, the server uses the session value.

A retry with the same `id` and the same text answers
`200 {session_id, duplicate:true, event_id}` and starts no second turn. The
same `id` with different text answers
`409 {"error":"prompt id already used with different text"}`.

### Steering a running turn

`delivery: "steer"` (or `"steer": true`) stores the text as a pending steer in
the session inbox. The running turn reads the steer at its next step, before
the next model request. No second turn starts. `delivery: "queue"` waits for
the turn to end, and the daemon starts one queued prompt per turn.

| Request | Reply |
| --- | --- |
| Idle, no delivery field | `202 {session_id, model, status:"running"}` |
| Idle, `steer: true` | `202 {session_id, model, status:"running", steered:false}`. The steer starts a turn of its own. |
| Busy, `delivery: "steer"` | `200 {session_id, steered:true, pending:true, prompt_id}` |
| Busy, no delivery field or `delivery: "queue"` | `202 {session_id, queued:true, prompt_id}` |
| Busy, `wait: true` without steer | `409 {"error":"a turn is already running on this session"}` |
| Idle, `wait: true` | Waits for the turn to end, then `202` with the turn result |
| Same `id` and same text | `200 {session_id, duplicate:true, event_id}` |
| Same `id` and different text | `409 {"error":"prompt id already used with different text"}` |

A request with no text and no media answers
`400 {"error":{"code":"bad_request","message":"text is required"}}`. An
unknown agent answers `400 unknown agent "<name>"`.

## Event stream

`GET /v1/events` is Server-Sent Events. Each frame is `data: <json>` followed
by a blank line. A durable frame also has an `id: <event id>` line before the
`data:` line. A `:hb` comment arrives every 15 seconds. The first frame is
always `stream.ready`:

```json
{"type":"stream.ready","stream_id":"...","cursor":"<event id>"}
{"id":"e_...","seq":3,"type":"message.created","session_id":"s_...","at_ns":0,"data":{}}
{"type":"part.delta","session_id":"s_...","at_ns":0,"ephemeral":true,"data":{"message_id":"m_...","part":"text","text":"...","chunk":1}}
```

`cursor` echoes the `after` value, or the `Last-Event-ID` header when `after`
is absent. Pass a cursor as `after=<event id>` or send the last durable `id` as
`Last-Event-ID`. The stream replays the durable log past that point before it
follows live. A reconnect therefore ends with the full text.

| Query | Effect |
| --- | --- |
| `after=<event id>` | Replay past that event, then follow live. |
| `session=<id>` | Narrow to one session and its sub-agents. This also turns on durable replay. |
| `types=<list>` | Filter by event type, comma-separated. |

Without `session=`, the stream sends live frames only and no durable replay.

The stream sends a durable frame with `id`, `seq`, `type`, `session_id`,
`at_ns`, and `data`. It sends a live frame with `type`, `session_id`, `at_ns`,
`"ephemeral": true`, and `data`. A live frame has no `id` or `seq`.

Live frame types:

| `type` | `data` |
| --- | --- |
| `part.delta` | `{message_id, part:"text", text, chunk}` or `{message_id, part:"reasoning", text, chunk}` |
| `tool.started` | `{tool_id, name, input}` |
| `tool.completed` | `{tool_id, is_error, output}` |
| `session.busy` | Start: `{busy:true, run_id, user_event_id}`. End: `{busy:false, stop_reason, usage, run_id}` |
| `message.completed` | `{message_id, event_id, transcript_id, stop_reason}`. One assistant step ended. |
| `session.updated` | `{title}` |
| `inbox.updated` | `{inbox:{op, items?}}` |
| `subagent.activity` | `{agent, text, parent_session_id, tool_id, depth}` |
| `notice` | `{text, tool_id, tool_name, is_error, raw, ...}` |
| `error` | `{text, is_error}` |

Durable frame types: `message.created`, `tool.completed`,
`compaction.completed`, `subagent.activity`, and `artifact.updated`.

`run_id` is the raw id of the user event that started the turn. `chunk` counts
the deltas in the current step from 1, separately for text and reasoning. A
client can use `run_id` to match `session.busy`, `message.completed`, and the
transcript message of one run. `message_id` is the live id on `part.delta` and
`tool.*`. `transcript_id` is the id in `/v1/sessions/{id}/messages`, and
`event_id` is the raw log event id.

The stream closes after one of two live sentinel frames:

| Frame | Meaning |
| --- | --- |
| `{"type":"stream.expired","session_id":"s_..."}` | The cursor is not on the session branch, for example after a rewind or a fork. Reload the transcript, then reconnect from the newest head. |
| `{"type":"stream.overflow","session_id":"s_..."}` | The live queue reached 1024 frames. Reconnect at once with the last durable cursor as `Last-Event-ID`. |

A durable frame that `types=` filters out still advances the cursor, so the
client does not replay it forever. A `notice` frame is live only and is not
replayed. A client that connects after an approval or a question was announced
polls `GET /v1/permissions` and `GET /v1/questions` to get the open requests.

A failed turn also lands as an `error` event, which becomes a `system` message,
so a client never sees silence.

## Examples

```powershell
$secret = Get-Content "$env:USERPROFILE\.local\share\oi\secret"
curl.exe -s -u "oi:$secret" http://127.0.0.1:4173/v1/sessions
```

```json
{"sessions":[{"id":"s_ab12","title":"fix the build","cwd":"C:\\src\\app","head":"e_91","events":42,"created_ns":1765000000000000000,"updated_ns":1765000000000000000,"busy":false,"archived":false,"model":"","agent":"","effort":"","fast":null}],"next_cursor":null}
```

Stream events from a cursor:

```powershell
curl.exe -N -u "oi:$secret" "http://127.0.0.1:4173/v1/events?session=s_ab12&after=e_91"
```

Start a turn:

```powershell
'{"text":"run the tests","agent":"explore"}' | curl.exe -s -u "oi:$secret" -H "content-type: application/json" -d "@-" http://127.0.0.1:4173/v1/sessions/s_ab12/prompts
```

Wait for the session to become idle:

```powershell
curl.exe -s -u "oi:$secret" -X POST "http://127.0.0.1:4173/v1/sessions/s_ab12/wait?timeout_ms=30000"
```

## Unversioned routes

The web client uses `/session`, `/events`, `/project`, `/fs`, `/upload`,
`/models`, `/permission`, `/question`, and `/openapi.json`. They authenticate
with the same bearer token, except the page itself, which `/` serves without
one. `docs/api.md` lists every route.

PTY attach and MCP management over HTTP are not implemented.
