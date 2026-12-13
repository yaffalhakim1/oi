---
title: HTTP API
summary: The /v1 routes, the event stream, and auth tokens.
order: 5
---

The `/v1` HTTP API: auth, route groups, and the resumable event stream. The full
tables live in
[`docs/api.md`](https://github.com/yaffalhakim1/oi/blob/main/docs/api.md) in the
repository, generated from `src/serve.zig`.

## Base URL

`http://127.0.0.1:4173` by default, or the address `oi service status` prints.
With the tunnel up, the public URL works too.

## Authentication

One secret protects the daemon. It lives in
`%USERPROFILE%\.local\share\oi\secret`. Send it in one of four forms:

| Form | Header or value |
| --- | --- |
| HTTP Basic | `Authorization: Basic base64("oi:" + secret)` |
| Bearer | `Authorization: Bearer <secret>`, or a paired session token |
| Query | `?auth_token=<base64("oi:" + token)>`, for clients that cannot set headers |
| Cookie | `oi_session_<port>`, set by a browser that redeems a pair link |

`GET /v1/health` needs no auth and reports whether a token is in use. Every other
route needs one.

A device token is an HMAC session token signed by the secret. Pairing records each
one with a device name. A revoked token fails in every form. The secret itself is
not in the device list and cannot be revoked. See
[Pairing](/oi/docs/pairing/#devices-and-revocation).

## Errors and limits

```json
{"error":{"code":"not_found","message":"no such session"}}
```

Codes are `bad_request`, `unauthorized`, `forbidden`, `not_found`, `conflict`,
`too_large`, `unsupported`, and `internal`. The unversioned routes answer
`{"error":"..."}` instead.

| Limit | Value |
| --- | --- |
| JSON body | 32 MB |
| Upload | 32 MB |
| A file read | 8 MiB per request |
| A shell log | 64 MiB |

Timestamps are integers in nanoseconds since the epoch, named `*_ns`.

## Routes

| Group | Routes | What it covers |
| --- | --- | --- |
| Service | `GET /v1/health`, `GET /v1/info`, `POST /v1/pair` | Health, version, port, URLs, capabilities, pair codes. |
| Sessions | `GET/POST /v1/sessions`, `GET/PATCH/DELETE /v1/sessions/{id}` | List, create, rename, delete, read. |
| Messages | `GET /v1/sessions/{id}/messages` | The transcript, page by `after_seq`. |
| Children | `GET /v1/sessions/{id}/children` | Sub-agent sessions and their state. |
| Turns | `POST /v1/sessions/{id}/prompts`, `.../interrupt`, `.../compact` | Start, stop, or compact a turn. |
| Session operations | `POST .../fork`, `POST .../move`, `GET .../checkpoint` | Copy a branch, repoint, export. |
| Prompt inbox | `POST .../prompts`, `GET .../inbox`, `DELETE .../inbox/{prompt_id}` | Queue a prompt for a busy session. |
| Realtime | `GET /v1/events` | The event stream. |
| Paired devices | `GET /v1/tokens`, `DELETE /v1/tokens/{id}` | List and revoke device tokens. |
| Approvals | `GET /v1/permissions`, `POST /v1/permissions/{id}/reply` | Open approvals and answers. |
| Rules | `GET/POST/DELETE /v1/permissions/rules` | Allow, ask, and deny rules. |
| Catalogs | `GET /v1/models`, `/agents`, `/skills`, `/commands` | What the session can use. |
| Files | `GET /v1/fs/list`, `/find`, `/read`, `POST /v1/fs/write`, `GET /v1/fs/watch` | Browse, search, read, write, watch. |
| Version control | `GET /v1/vcs/status`, `/diff`, `/branches`, `POST /v1/vcs/init` | Status, patches, branches, setup. |
| Worktrees | `GET/POST/DELETE /v1/worktrees` | List, create, remove. |
| Shell | `POST/GET /v1/shell`, `GET /v1/shell/{id}`, `/output`, `DELETE` | HTTP-started commands and logs. |

A failed turn also lands as a `system` message, so a client never sees silence.

## Event stream

`GET /v1/events` is Server-Sent Events. Frames are `data: <json>` with a blank
line after each one. A `:hb` comment arrives every 15 seconds. The first frame is
always `stream.ready`:

```json
{"type":"stream.ready","stream_id":"...","cursor":"<event id>"}
{"id":"evt_...","seq":3,"type":"message.created","session_id":"s_...","at_ns":0,"data":{}}
{"type":"part.delta","session_id":"s_...","at_ns":0,"ephemeral":true,"data":{"part":"text","text":"..."}}
```

The `cursor` is an event id. Pass it back as `after=<event id>` and the stream
replays the durable log past that point before it follows live. After each turn
the durable `message.created` rows are sent, so a reconnect ends with the full
text.

| Query | Effect |
| --- | --- |
| `after=<event id>` | Replay past that event, then follow live. |
| `session=<id>` | Narrow to one session and its sub-agents. |
| `types=<list>` | Filter by event type. |

Event types: `session.created`, `session.updated`, `message.created`,
`part.delta`, `tool.started`, `tool.completed`, `session.busy`,
`compaction.completed`, `subagent.activity`, `notice`, `error`.

`part.delta` frames are ephemeral. They carry text as it arrives and are not part
of the durable log.

## Examples

```powershell
$secret = Get-Content "$env:USERPROFILE\.local\share\oi\secret"
curl.exe -s -u "oi:$secret" http://127.0.0.1:4173/v1/sessions
```

```json
{"sessions":[{"id":"s_ab12","title":"fix the build","cwd":"C:\\src\\app","head":"evt_91","events":42,"created_ns":1765000000000000000,"busy":false}],"next_cursor":null}
```

Stream events from a cursor:

```powershell
curl.exe -N -u "oi:$secret" "http://127.0.0.1:4173/v1/events?after=evt_91"
```

Start a turn:

```powershell
'{"text":"run the tests","agent":"explore"}' | curl.exe -s -u "oi:$secret" -H "content-type: application/json" -d "@-" http://127.0.0.1:4173/v1/sessions/s_ab12/prompts
```

`prompts` accepts `text`, `model`, `effort`, `fast`, `wait`, `images`, `files`,
and `agent`. An unknown agent name answers `400 unknown agent "<name>"`.

## Unversioned routes

The web client uses `/session`, `/events`, `/project`, `/fs`, `/upload`,
`/models`, `/permission`, and `/openapi.json`. They authenticate with the same
bearer token, except the page itself, which `/` serves without one. `docs/api.md`
lists them all.

PTY attach and MCP management over HTTP are not implemented.
