---
title: HTTP API
summary: The /v1 routes, the event stream, and auth tokens.
order: 4
---

The daemon answers two surfaces. `/v1` is the versioned API for your own clients.
The unversioned routes are what the bundled web client uses. Both are supported.
New clients should use `/v1`.

The full route tables, request bodies, and response shapes live in
[`docs/api.md`](https://github.com/yaffalhakim1/oi/blob/main/docs/api.md) in the
repository. They are generated from `src/serve.zig`. This page covers the shape of
the API; that file covers every row.

## Base URL

`http://127.0.0.1:4173` by default, or the address the daemon printed. With the
tunnel up, the public URL works too. The port comes from `serve.json` or from
`--port`.

## Authentication

One secret protects the daemon. It lives in `<data>/secret`, where the data
directory is `~/.local/share/oi` on a default install. Send it in one of four
ways:

| Form | Header or value |
| --- | --- |
| HTTP Basic | `Authorization: Basic base64("oi:" + secret)` |
| Bearer | `Authorization: Bearer <secret>`, or a paired session token |
| Query | `?auth_token=<base64("oi:" + token)>`, for clients that cannot set headers |
| Cookie | `oi_session_<port>`, set by a browser that redeems a pair link |

`GET /v1/health` needs no auth and reports whether a token is in use. Every other
route needs one.

A device token is an HMAC session token signed by the secret. Pairing records each
one with a device name. A revoked token fails in every form: Bearer, Basic,
`auth_token`, and the browser cookie. The secret itself is not in the device list
and cannot be revoked there.

## Errors, limits, and types

Errors use one shape:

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

## The /v1 groups

| Group | Routes | What it covers |
| --- | --- | --- |
| Service | `GET /v1/health`, `GET /v1/info`, `POST /v1/pair` | Health, version, port, URLs, capabilities, and pair codes. |
| Sessions | `GET/POST /v1/sessions`, `GET/PATCH/DELETE /v1/sessions/{id}` | List, create, rename, delete, and read a session. |
| Messages | `GET /v1/sessions/{id}/messages` | The transcript, page by `after_seq`. |
| Children | `GET /v1/sessions/{id}/children` | Sub-agent sessions with their state. |
| Turns | `POST /v1/sessions/{id}/prompts`, `.../interrupt`, `.../compact` | Start a turn, stop it, or compact the history. |
| Session operations | `POST .../fork`, `POST .../move`, `GET .../checkpoint` | Copy a branch, repoint a session, export a checkpoint. |
| Prompts inbox | `POST .../prompts` with `wait`, `GET .../inbox`, `DELETE .../inbox/{prompt_id}` | Queue a prompt for a busy session and manage the queue. |
| Realtime | `GET /v1/events` | The resumable Server-Sent Events stream. |
| Paired devices | `GET /v1/tokens`, `DELETE /v1/tokens/{id}` | List and revoke device tokens. |
| Approvals | `GET /v1/permissions`, `POST /v1/permissions/{id}/reply` | Open approval requests and answers. |
| Permission rules | `GET/POST/DELETE /v1/permissions/rules` | Saved allow, ask, and deny rules. |
| Catalogs | `GET /v1/models`, `/agents`, `/skills`, `/commands` | What the session can use. |
| Files | `GET /v1/fs/list`, `/find`, `/read`, `POST /v1/fs/write`, `GET /v1/fs/watch` | Browse, search, read, write, and watch the workspace. |
| Version control | `GET /v1/vcs/status`, `/diff`, `/branches`, `POST /v1/vcs/init` | Status, patches, branches, and repository setup. |
| Worktrees | `GET/POST/DELETE /v1/worktrees` | List, create, and remove worktrees. |
| Shell | `POST/GET /v1/shell`, `GET /v1/shell/{id}`, `/output`, `DELETE` | HTTP-started commands and their logs. |

A failed turn also lands as a `system` message, so a client never sees silence.

## The event stream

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
text even if the deltas were missed.

| Query | Effect |
| --- | --- |
| `after=<event id>` | Replay the durable log past that event, then follow live. |
| `session=<id>` | Narrow to one session and its sub-agents. |
| `types=<list>` | Filter by event type. |

Event types: `session.created`, `session.updated`, `message.created`,
`part.delta`, `tool.started`, `tool.completed`, `session.busy`,
`compaction.completed`, `subagent.activity`, `notice`, `error`.

`part.delta` frames are ephemeral. They carry text as it arrives; they are not
part of the durable log.

## Examples

List sessions with Basic auth:

```sh
curl -s -u "oi:$(cat ~/.local/share/oi/secret)" \
  http://127.0.0.1:4173/v1/sessions
```

```json
{"sessions":[{"id":"s_ab12","title":"fix the build","cwd":"/home/me/app","head":"evt_91","events":42,"created_ns":1765000000000000000,"busy":false}],"next_cursor":null}
```

Stream events from a cursor:

```sh
curl -N -u "oi:$(cat ~/.local/share/oi/secret)" \
  "http://127.0.0.1:4173/v1/events?after=evt_91"
```

Start a turn:

```sh
curl -s -u "oi:$(cat ~/.local/share/oi/secret)" \
  -H 'content-type: application/json' \
  -d '{"text":"run the tests","agent":"explore"}' \
  http://127.0.0.1:4173/v1/sessions/s_ab12/prompts
```

`prompts` accepts `text`, `model`, `effort`, `fast`, `wait`, `images`, `files`,
and `agent`. An unknown agent name answers `400 unknown agent "<name>"`.

## Unversioned routes

The web client uses `/session`, `/events`, `/project`, `/fs`, `/upload`,
`/models`, `/permission`, and `/openapi.json`. They authenticate with the same
bearer token, except the page itself, which `/` serves without one. They are kept
as they are. `docs/api.md` lists them all so nothing is a mystery.

PTY attach and MCP management over HTTP are not implemented.
