# Mobile client contract

What a native oi client needs from the daemon. The client pairs once, then
keeps a long-lived event stream. There is no push relay. The source of truth is
`src/serve.zig`. The web client in `web-next/src/oi/` shows the tested behavior
for the same rules.

The web client uses the unversioned routes because it holds a session cookie.
A native client uses `/v1` where a route exists. The legacy routes that have no
`/v1` version are listed at the end.

## Pairing

`oi pair` prints a link for this machine, one link for each remote address,
and a QR code when a remote address exists. A link has this form:

```text
{url}/auth/connect/{code}
```

The local link uses a loopback URL. Each remote link carries its own code,
which is bound to the host of that link.

The QR payload is JSON:

```json
{"code": "…", "urls": ["https://…", "http://192.168.1.5:4173"], "name": "…"}
```

`urls` holds the remote addresses that were live when `oi pair` ran. Loopback
is not in that list. `name` names the computer.

The client must accept all three inputs: the QR JSON, a pasted link, and a
manual base URL with a token.

Every code lives for five minutes and accepts at most eight redemptions. The
top-level `code` in the QR payload is not bound to one address. The client can
redeem it at every listed address and keep the first answer. A printed link
code is bound to the host of its link. It fails on another host. A code that
has spent its eight redemptions fails too.

`POST /v1/pair` mints codes and needs the server secret. A paired session token
answers `403`. A client never calls that route.

On Windows, the daemon lists no LAN address. `--host 0.0.0.0` adds no address
to the list either. `--host` takes an IP address, not a host name. A phone can
reach the daemon over the tunnel, or over the LAN when `oi serve` starts with
`--host <the LAN IP>`. In the second case, the user pastes the URL and token by
hand. The Android network security configuration must allow cleartext HTTP for
a LAN URL.

## Redeem

```http
GET /auth/connect/{code}
```

The route is unauthenticated. The code is the credential. Send no
`Accept: text/html` header, or the daemon answers with a browser redirect and a
cookie. A JSON client sets a User-Agent header, for example
`oi-android/<version>`. The daemon records the first line of the User-Agent,
cut to 40 bytes. With no User-Agent it records `device`.

The answer is JSON:

```json
{"token": "…", "device_name": "…", "urls": ["…"]}
```

- `token` is a session token. It lasts 400 days and can be revoked per device.
- `device_name` is what the daemon recorded for this request.
- `urls` is the address list at redeem time. It includes loopback first. The
  client must skip loopback entries on a phone.

An expired, unknown or spent code answers `401`. A code for another host
answers `401`. The client returns to the pair screen on `401`.

## Auth

Send `Authorization: Basic base64("oi:" + token)` on every `/v1` request,
including the event stream. `Authorization: Bearer <token>` also works. The
daemon answers `401` for a missing, expired or revoked token.

`GET /v1/health` and `GET /v1/info` need auth too. The legacy `GET /health` is
the unauthenticated liveness route. A native client does not call
`POST /auth/session`, because that route exchanges a token for a browser
cookie.

The legacy routes accept the server token as Bearer or as `?token=`. They
accept a paired session token as `Authorization: Bearer` and as the session
cookie. They refuse HTTP Basic. A native client uses Bearer on the legacy-only
routes at the end of this file.

`/v1` also accepts the session cookie and the `auth_token` query parameter.
Prefer the header.

The daemon refuses to start when it cannot load or create its secret.

## Identity and the address race

```http
GET /v1/info
```

```json
{"name": "oi", "server_id": "…", "version": "0.6.22", "pid": 123, "port": 4173,
 "urls": ["…"], "capabilities": ["sessions", "messages", "prompts",
 "permissions", "questions", "models", "commands", "files", "vcs"],
 "tunnel": "https://…"}
```

`server_id` is 32 hex characters derived from the daemon secret. It never
reveals the secret. It is stable across restarts and addresses, and it changes
only when the secret changes. A client uses it to prove that two addresses
reach the same daemon. `tunnel` is the public URL string while the tunnel is
attached, else `null`.

The race:

1. Probe every saved non-loopback address at once with `GET /v1/info` and a
   short timeout.
2. Refuse redirects, non-200 answers and a foreign `server_id`.
3. Keep the first answer whose `server_id` matches the saved value.
4. Remember the winner for this network, but keep every address.
5. Race again when the network changes, when the app returns from a long
   background, when the user asks, or after two timeouts on a live network.
6. Never replace the saved `server_id` with one from another daemon.

`urls` in `/v1/info` puts loopback first. Then it holds the IPv4 addresses of
the up network interfaces on Unix, the explicit `--host` IP when one is set,
and the tunnel when it is up. Windows lists no interface address.

## Sessions

```http
GET /v1/sessions?cwd=&limit=&cursor=
```

```json
{"sessions": [{"id": "s_…", "title": "…", "cwd": "Y:\\work", "head": "e_…",
  "events": 42, "created_ns": 1790000000000000000, "busy": false}],
 "next_cursor": "s_…"}
```

The list holds root sessions, newest first. `cwd` filters by an exact working
directory. `limit` defaults to 50 and is clamped to 1 to 500. `next_cursor` is
an opaque cursor for the next older page, or `null` when no older session
exists. Pass it back as `cursor`. The daemon reads one extra row to decide
whether a next page exists, so `limit` still counts returned sessions. A
session id is the cursor value. The client must treat it as opaque. Repeat the
request with `cursor` until `next_cursor` is `null` to load any number of
sessions.

`head` is the last event id of the session branch. `busy` is true while a turn
runs.

```http
GET /v1/sessions/{id}
```

This route returns only session metadata:

```json
{"id": "s_…", "title": "…", "cwd": "…", "head": "e_…", "busy": false}
```

It does not return the transcript.

```http
POST /v1/sessions        {"cwd": "C:\\work"}
PATCH /v1/sessions/{id}  {"title": "New title"}
DELETE /v1/sessions/{id}
```

`POST /v1/sessions` answers `201 {id}`. `cwd` must be absolute, or start with
`~`. When `cwd` is empty, the session starts in the daemon working directory.
Use `GET /v1/fs/list` to pick an existing directory. There is no `/v1/projects`
route. Group sessions by their `cwd` value, as the web client does.

`PATCH` answers `200 {ok:true}`. An empty title answers `400`. An unknown
session answers `404`. `DELETE` answers `200 {deleted:n}`. The count is the
number of sessions removed. Child sessions and their events are removed too.
An unknown session answers `200 {deleted:0}`.

## Transcript

```http
GET /v1/sessions/{id}/messages?after_seq=&before_seq=&tail=&limit=
```

```json
{"messages": [{"id": "msg_e_…", "seq": 4, "role": "assistant",
  "created_ns": 1790000000000000000, "usage": {"input": 120, "output": 40},
  "model": "…", "parts": [
    {"id": "prt_e_…_0", "type": "text", "text": "…"},
    {"id": "prt_e_…_1", "type": "tool", "call_id": "call_…", "name": "read",
     "state": "completed", "input": {"path": "a.zig"}, "output": "…"}
  ]}]}
```

- `seq` is the index of the event in the session branch. `after_seq=N` is
  inclusive: the first candidate row is event N. To read the next page, pass
  one more than the last `seq`. Skipped bookkeeping events mean the number of
  returned messages is not equal to the last `seq`.
- `limit` caps the number of returned messages. It defaults to 200 and is
  clamped to 1 to 500.
- `before_seq=N` sets an exclusive upper bound: only events before N are
  candidates. `tail=1` or `tail=true` selects the newest `limit` messages
  instead of the oldest. Messages always arrive in time order, oldest first.
- A request with `before_seq` or `tail` is a backward page. Its response adds
  `prev_seq`: pass that value as `before_seq` to load the next older page.
  `prev_seq` is `null` when no older message exists. A forward request has no
  `prev_seq` field.
- A non-number `before_seq` answers `400` with the standard error shape.
- `role` is `user`, `assistant`, `system` or `report`. A `user`, `steer` or
  `context` event becomes a user message. A `compaction`, `error` or
  `instructions` event becomes a system message. An `agent_report` event,
  which records a background sub-agent's report, becomes a report message. An
  assistant event with `stop_reason` `refusal` is dropped.
- A user message can also hold `model`, `effort` and `fast`.
- A report message carries `agent`, `status`, `description`, `child` and
  `footer` when the event has them. `child` is the `agent_id` of the child
  session. Its text part holds the `report` text. Use it to show the result a
  sub-agent returned to its parent.
- Part types are `text`, `reasoning`, `tool`, `image` and `file`. A `text`
  part can carry `"truncated": true` when its text is cut at 4 MiB.
- A `tool` part has `call_id`, `name`, `state`, `input` and `output`. `state`
  is `running`, `completed` or `failed`. `input` is a JSON value. `output` is
  present for a finished call. A call with no matching `tool_result` on the
  branch has `state: "running"`.
- An `image` or `file` part carries only `id` and `type`. It has no URL and no
  data. A client cannot show the attached bytes from the transcript.
- `usage` is `{input, output}` on assistant messages. `model` appears when the
  stored event has one.

The session detail `busy` flag tells whether a turn runs. If `busy` is false
and a tool part still has `state: "running"`, the turn ended before the result
was recorded. The client marks that call as interrupted. This rule matches
`fromHistory` in `web-next/src/oi/timeline.ts`. There is no engine marker for an
interrupted turn.

Failed turns also appear as a `system` message, so the transcript never ends in
silence.

## Event stream

```http
GET /v1/events?session={id}&after={cursor}&types=
```

Send `Accept: text/event-stream` and the same Basic or Bearer auth. The daemon
answers `text/event-stream`. A frame is one `data: {json}` line followed by a
blank line. The `/v1` stream sends no `event:` line. A comment line that starts
with `:` is a keepalive. The daemon sends `:hb` every 15 seconds. The client
must ignore comment lines.

`after` is a durable event id. `types` is a comma-separated list of frame type
names. With no `types`, the stream sends every type. The filter applies to
live frames and durable frames.

The first frame is:

```json
{"type": "stream.ready", "stream_id": "…", "cursor": "…"}
```

`stream_id` is 16 hex characters, new for each connection. `cursor` is the
`after` value (or `Last-Event-ID` header) echoed back, or empty when the
request had neither. It is not the newest cursor. Take the next cursor from
the `id` field of each durable frame. The daemon also sends an SSE `id:` line
before the `data:` line of each durable frame, equal to the event id.

The daemon closes the stream after two live sentinel frames. Parse `type` and
`session_id` from `data`:

- `stream.expired`: the cursor is not on the session branch. Clear the saved
  cursor, reload the transcript and reconnect from the newest head.
- `stream.overflow`: the live queue hit 1024 frames. Reconnect at once with
  the last durable cursor as `Last-Event-ID`.

A durable frame filtered out by `types=` still advances the cursor.

When `session={id}` is set, the daemon first replays the durable frames for
that session's current branch after `after`, then follows live. The replay
covers the events on that branch, which include its `agent_spawn` and
`agent_report` events. The daemon does not replay the log of a child session.
The live filter matches the session id and the `root_session_id`, so live
updates from sub-agents arrive on the parent stream. When `after` is empty or
the id is not in the current branch, the replay starts at the first event.
The daemon subscribes to live updates before it starts the replay. A live
update that arrives while the replay runs is queued and sent after the replay,
so it is not lost. Pass the session `head` as the first `after` value so the
replay skips history the client already loaded. An unknown session id replays
nothing.

When a turn ends (`turn_end` or `agent_end`) on a stream with `session={id}`,
the daemon sends the durable frames since its last durable frame. The client
gets the live deltas and then the durable rows for the same turn, without a
reconnect.

A durable frame has this shape:

```json
{"id": "e_…", "seq": 4, "type": "message.created", "session_id": "s_…",
 "at_ns": 1790000000000000000, "data": {…}}
```

It has no `ephemeral` field. `seq` is the event index on the branch. The client
stores `id` as the resume cursor and drops an event id it already applied.

A live frame has this shape:

```json
{"type": "part.delta", "session_id": "s_…", "at_ns": 1790000000000000000,
 "ephemeral": true, "data": {…}}
```

Every live frame has `"ephemeral": true`. A live frame has no `id` and no
`seq`. The daemon sends no replay and no durable frames for a request without
`session={id}`. Such a stream carries live updates for every session, such as
`session.busy` and `session.updated`. A client can open a second unfiltered
stream while the session list is visible.

The legacy `/events` stream differs. It sends `event: <legacy kind>` plus a
flat `Update` object in `data`, and its `notice` carries `raw`. The web client
listens to that stream. The `/v1` shapes below are its durable and live
equivalents.

### Frame types

| Type | Kind | `data` |
| --- | --- | --- |
| `message.created` | durable | User, steer and context: `{id, role:"user", text}` with `id: "msg_<event id>"`. Assistant: `{id, role:"assistant", model, usage}` with no text. |
| `part.delta` | live | `{message_id, part:"text"\|"reasoning", text, chunk}`. `message_id` is an `m_…` id that does not match a transcript message id. `chunk` counts deltas in the current step from 1, separately for text and reasoning. |
| `tool.started` | live | `{tool_id, name, input}`. `input` is a JSON string that holds the tool input. |
| `tool.completed` | live and durable | `{tool_id, is_error, output}`. |
| `session.busy` | live | Start: `{busy:true, run_id, user_event_id}`. End: `{busy:false, stop_reason, usage:{input, output, cost_usd}, run_id}`. A cancelled turn has `stop_reason: "cancelled"`. `run_id` is the raw id of the `user` event that started the turn. |
| `message.completed` | live | `{message_id:"m_…", event_id:"e_…", transcript_id:"msg_e_…", stop_reason}`. One assistant step ended. `message_id` matches the `part.delta` and `tool.*` ids, and `transcript_id` matches the message id in the transcript. |
| `session.updated` | live | `{title}`. |
| `inbox.updated` | live | `{inbox:{op}}`. `op` is `added`, `changed`, `cancelled` or `delivered`. |
| `notice` | live | `{text, tool_id, tool_name, is_error, parent_session_id, parent_tool_id, root_session_id, agent, depth, raw}`. For a permission request, `tool_id` is the permission id and `raw` holds the approval detail. For a question, `tool_name` is `question`, `tool_id` is the question id and `raw` holds the question detail. For an artifact change, `tool_name` is `artifact`, `tool_id` is the artifact id and `raw` holds the artifact metadata. |
| `error` | live | `{text, is_error}`. A failed turn is an update type, not a stream fault. |
| `subagent.activity` | live and durable | Live: `{agent, text, parent_session_id, tool_id, depth}`. Durable: `{id}` only. |
| `compaction.completed` | durable | `{id}` with `"msg_<event id>"`. |
| `artifact.updated` | durable | `{action, artifact_id, session_id, root_session_id, kind, title, version, status, summary}` plus `comment_id` for comment events and `decision`, `review_id` for reviewed events. |

The `error` and `instructions` log events produce no durable frame. The
transcript shows them as system messages.

`inbox.updated` with `op:"delivered"` and `items` carries the promoted steers:

```json
{"inbox": {"op": "delivered", "items": [
  {"id": "qi_…", "event_id": "e_…", "text": "…", "images": 0}
]}}
```

`id` is the inbox row id. `event_id` is the new steer event id. `images` is the
image count. An `inbox.updated` with `op:"added"`, `op:"changed"` or
`op:"cancelled"` carries no row. Read `GET /v1/sessions/{id}/inbox` on those
frames. A queue delivery at turn end sends `{"op":"delivered"}` with no
`items`. The client refreshes the inbox on that frame. The turn end reloads the
transcript.

The `notice` frame on `/v1` carries the same request fields as a legacy
`/events` `Update`. Parse `raw` as a JSON string. A frame with `tool_name`
`question` is a question request. Any other `notice` with a non-empty `tool_id`
is a permission request. `raw.permission_id` or `raw.question_id` matches
`tool_id`. The notice text starts with `permission <id>: ` or `question <id>: `.

A notice is live only and is not replayed. Read `GET /v1/permissions` and
`GET /v1/questions` on connect and on resume to find requests announced while
the client was away. After a live notice, a client can build the card from the
frame directly. A poll is still safe if the client wants to re-sync the list.

`subagent.activity` collapses the start, status and end updates into one frame
type. The frame has no field that tells them apart. `text` carries the status
line or the stop reason. Read `GET /v1/sessions/{id}/children` to get child
state. A durable `subagent.activity` carries only an event id. Reload the
children list or the transcript on activity frames.

### Stream handling

- On the first stream open, refresh the permissions and the questions. On a
  reconnect, also refresh the session list, the open transcript, the inbox and
  the jobs. The web client does this in `onStreamOpen` and `resume`.
- On `part.delta`, append the text to a local live assistant item. The item is
  not a stored message. The delta `message_id` is an `m_…` id and does not
  match a transcript message id.
- On `message.created` and `tool.completed`, a client can apply the frame
  directly or reload the open transcript. The web client applies its legacy
  stream updates in place and reloads the transcript when the turn ends.
- On `session.busy` with `busy:true`, set the session running. Refresh the
  inbox. Refresh the jobs when the session is open.
- On `session.busy` with `busy:false`, clear the running flag, close the live
  assistant item, remove the permission and question cards for that root
  session, refresh the session list, the inbox and the jobs, and reload the
  open transcript.
- On `session.updated`, replace the title in the session list and the open
  session. Refresh the session list when the session id was unknown.
- On `tool.started`, add a running tool item and parse `input` as JSON. On
  `tool.completed`, apply the output and state to the item with that `tool_id`.
  A transcript reload replaces both from stored messages.
- On `notice`, parse `raw` from the frame. Add a permission or question card
  for `tool_id`. Read `GET /v1/permissions` and `GET /v1/questions` on connect
  and on resume. Add an inline note only when the text is not a permission or
  question prompt. A notice with `tool_name:"artifact"` refreshes the session
  artifacts instead of adding a card.
- On durable `artifact.updated` or the legacy artifact notice, refresh the
  session artifact list. If the open artifact matches `artifact_id`, refresh
  its metadata, versions and comments.
- On `error`, add an inline error note. Do not treat it as a disconnected
  stream.

## Prompts, steering and the queue

```http
POST /v1/sessions/{id}/prompts
```

```json
{"text": "…", "id": "client-message-id", "delivery": "steer",
 "model": "provider/model", "effort": "high", "fast": false,
 "agent": "explore", "images": [], "files": []}
```

`text` is required unless `images` or `files` has an entry. `model` must be a
known model ref. When `model` is empty, the turn uses the model the session
last used, then the server default. `effort` must be one of `none`, `minimal`,
`low`, `medium`, `high`, `xhigh` or `max`. `agent` must name a known profile.
Unknown values answer `400`.

`images` holds `{media_type, data}` objects. Supported image types are PNG,
JPEG, GIF and WebP. Each image is at most 5 MB and 8000 pixels per side. The
web client sends at most 8 images. `files` holds either `{name?, media_type?,
data}` with base64 `data`, or `{uri, name?}`. A `data:` URI is decoded like
`data`. oi ignores a `file:` URI because the prompt text carries the path as
an `@` mention, and expansion attaches it with permission checks. `skills`
holds `{id}` objects. Each `id` is a skill `path` or `name` from
`GET /v1/skills`. The skill instructions become one text block. A file is at
most 32 MB. The JSON body limit is 32 MB, and base64 makes the body larger
than the decoded file. A file near 32 MB does not fit in the body.

`delivery` is `steer` or `queue`. When `delivery` is absent, the older boolean
`steer: true` means `delivery: "steer"`. The default on a busy session is
`queue`. While a turn runs:

- `steer` stores a pending steer in the inbox. The running turn promotes it at
  its next step boundary. The answer is `200 {session_id, steered:true,
  pending:true, prompt_id}`.
- `queue` stores a queued prompt. One queued prompt starts at each normal turn
  end. The answer is `202 {session_id, queued:true, prompt_id}`.

When the session is idle, both modes start a turn and answer
`202 {session_id, model, status:"running"}`. A steer on an idle session adds
`"steered":false`. `wait:true` holds the request until the turn ends, then
answers `202` with `{session_id, model, stop_reason, steps, tokens_in,
tokens_out, cost_usd, error}`. On the legacy `/session/{id}/prompt` route the
same reply is `200`. A busy session with `wait:true` and no steer answers
`409`. A mobile client does not use `wait:true`.

`id` is scoped to the session and at most 255 bytes. It makes a retry
idempotent at every point, including after the turn started. A retry with the
same `id` and the same text answers `200 {session_id, duplicate:true,
event_id}` and starts no second turn. The same `id` with different text
answers `409 {"error":"prompt id already used with different text"}`. A
client keeps the `id` across retries of the same send.

`model`, `effort`, `fast` and `agent` apply when a turn starts. When the
request omits them, the server uses the session's selected values
(`GET/POST /v1/sessions/{id}/model` and `/agent`), then its defaults. A steer
that joins a running turn uses only its text and attachments. The server still
validates the other fields on a steer.

The web client sends a prompt in one of three ways:

- Send when idle: `text`, model, effort, fast, agent and images. It adds a local
  user item before the request and removes it when the request fails.
- Queue: the same fields with `delivery:"queue"`.
- Steer while a turn runs: text, images, `delivery:"steer"` and `steer:true`.
  A new client can send only `delivery`.

When the reply has `queued:true`, the client removes its local user item and
adds a queued row. When the reply has `steered:true`, the client adds a pending
steer row. A `409` means another turn started first. The client restores the
draft and shows the error.

### Inbox

```http
GET    /v1/sessions/{id}/inbox
PATCH  /v1/sessions/{id}/inbox/{prompt_id}   {"delivery": "steer" | "queue"}
DELETE /v1/sessions/{id}/inbox/{prompt_id}
```

`GET` returns `{inbox:[{prompt_id, text, model, effort, delivery}]}`. The rows
are ordered oldest first. `text`, `model` and `effort` come from the stored
prompt body, so `model` and `effort` are empty strings when that body has none.
The rows carry no images, files or creation time.

`PATCH` changes the delivery mode:

- `{"delivery":"steer"}` on a busy session answers `200 {session_id, prompt_id,
  delivery:"steer", pending:true}`. The row waits for the next step boundary.
- `{"delivery":"steer"}` on an idle session takes the row and starts a turn. It
  answers `202` with `{session_id, model, status:"running"}`, or the `200`
  steer reply when the stored prompt body asked for a steer.
- `{"delivery":"queue"}` answers `200 {session_id, prompt_id,
  delivery:"queue", pending:false}`.

`DELETE` cancels the row and answers `200 {ok:true}`. Both `PATCH` and `DELETE`
answer `404` when the row already started. The client treats `404` as success
and drops the row. A bad `delivery` on `PATCH` answers `400` with the legacy
error shape.

The event stream tells clients about inbox changes. On `added`, `changed` and
`cancelled`, reload the inbox. On `delivered` with `items`, remove those rows
from the queue and pending list by `id`, then append each item as a visible
user message with `steer:true` unless that event id is already in the
transcript. On `delivered` without `items`, reload the inbox. The turn end
reloads the transcript.

The inbox is a SQLite row and survives a daemon restart. The daemon starts one
turn per session with pending rows on start. A row that is a steer goes before
a queued row. A user stop resumes pending steers only. Queued prompts stay
parked until a client promotes one with `PATCH`, or until a later normal turn
end takes one.

The web client draws a queue row with Steer or Send, Edit and Remove. Send uses
`PATCH {"delivery":"steer"}`. Edit cancels the row with `DELETE` and puts its
text back in the composer. Remove uses `DELETE`. Pending steers render as muted
Pending bubbles at the end of the transcript, not in the queue strip.

## Turn controls

```http
POST /v1/sessions/{id}/interrupt
POST /v1/sessions/{id}/compact       {"focus": "…"}
POST /v1/sessions/{id}/fork          {"event_id": "…", "title": "…"}
POST /v1/sessions/{id}/move          {"cwd": "…"}
```

`interrupt` answers `202 {ok:true}`. It answers `409` when no turn runs. The
web client treats `409` as success and clears its running flag. Then it reloads
the inbox.

`compact` answers `202 {session_id, status:"compacting"}`. It answers `409`
when the session is busy or has nothing to compact. An unknown session answers
`404`.

`fork` answers `201 {id, session_id, parent_session, head}`. `head` is the fork
point, which is `event_id` or the current head when `event_id` is empty. It
copies the branch from the root to that point. An event outside the session
answers `404`. An unknown session answers `404`.

`move` answers `200 {moved:n, cwd}`. The directory must exist. A relative path
answers `400`. A busy session answers `409`. An unknown session answers `404`.

`GET /v1/sessions/{id}/checkpoint` returns a checkpoint document. A client can
save the JSON. The import route exists only in the legacy surface.

## Approvals and questions

A turn can block on a tool approval or a `question` tool call. The client must
show the request and send the answer. The turn waits at most 10 minutes for a
question.

```http
GET  /v1/permissions
POST /v1/permissions/{id}/reply   {"decision": "allow" | "always" | "reject"}
GET  /v1/questions
POST /v1/questions/{id}/reply     {"answers": [["…"]], "dismiss": false, "message": "…"}
```

`GET /v1/permissions` returns `{permissions: [Update]}`. Each entry is the full
notice object, not a flat permission object. It carries the same fields as a
legacy `/events` `Update`: `session_id`, `text`, `tool_id`, `tool_name`,
`is_error`, `parent_session_id`, `parent_tool_id`, `root_session_id`, `agent`,
`depth`, `tokens_in`, `tokens_out`, `cost_usd` and `raw`.

```json
{"session_id": "s_…", "text": "permission p1: [bash] … (POST /permission/p1 …)",
 "tool_id": "p1", "tool_name": "bash", "parent_session_id": "", "root_session_id": "s_…",
 "agent": "", "is_error": false, "raw": "{\"permission_id\":\"p1\",\"command\":\"…\",\"diff\":\"…\",\"rules\":[\"bash(echo *)\"]}"}
```

The client parses `raw` as a JSON string. `raw.permission_id` is the reply id.
`raw.command` and `raw.diff` are shown to the user. `raw.rules` lists the rules
that `always` saves. The web client shows the Always button only when `rules`
is not empty. The summary is `text` with the prefix `permission <id>: ` and the
trailing ` (POST /permission/<id> …)` hint removed. A reply answers
`200 {ok:true}`. `404` on reply means the request was answered, expired or
cancelled. Remove the card and do not show an error. Clear cards for the
session on turn end.

`GET /v1/questions` returns `{questions: [Update]}`. The fields match the
permission object. `tool_name` is `question` and `tool_id` is the question id.
`raw` parses to:

```json
{"question_id": "q1", "questions": [
  {"header": "Framework", "question": "Which router should I use?",
   "options": [{"label": "Add router", "description": "Install and wire it"}],
   "multiple": false}
]}
```

`answers` holds one string list per question, in question order. An empty list
means the user did not answer that question. A free-form answer is a normal
string. `dismiss:true` cancels the request. With `message`, the model reads the
message as feedback and the turn continues. Without `message`, the step ends.
A reply answers `200 {ok:true}`. A `404` means the request was answered,
expired or cancelled. Remove the card and do not show an error. Clear cards for
the session on turn end.

`GET /v1/permissions/rules`, `POST /v1/permissions/rules` and
`DELETE /v1/permissions/rules` list and change saved rules. A phone client can
skip these routes.

## Sub-agents, jobs, catalogs and workspace

```http
GET /v1/sessions/{id}/children
GET /v1/sessions/{id}/jobs
GET /v1/models
GET /v1/agents
GET /v1/commands
GET /v1/skills
GET /v1/branch?path=
```

`children` returns `{children:[{id, agent, title, state, events, spawn_event}]}`.
`state` is `queued`, `running` or `done`. A child is a session. Read its
transcript with the same `/messages` route. The stream carries child updates
with the child as `session_id`, the root session in `root_session_id` and the
direct parent in `parent_session_id`. A `session={id}` filter matches a child
update when the child is a descendant of that session.

The v1 transcript does not include `agent_spawn`. It includes each
`agent_report` as a `report` message with the report text and child metadata.
The parent transcript shows the report. A durable `subagent.activity` frame
carries only an event id. The client can also show child state from `children`
and open the child transcript through the same `/messages` route.

`jobs` returns `{jobs:[{id, kind, status, summary, started_ns}]}` for background
shells that still run for the session and its sub-agents. `kind` is `shell`.
`id` is the shell id for `/v1/shell/{id}` and `/v1/shell/{id}/output`. The text
transcript does not make a live job chip. Read `jobs` on connect, resume,
turn start and turn end, as the web client does.

`models` returns `{current, effort, fast, models:[{id, name, provider,
provider_name, connected, efforts, fast}]}`. `efforts` is `[]` for a model that
does not reason, `null` for a model that accepts any level, or the accepted
levels. The client clamps its chosen effort to the nearest lower level the
model accepts. `fast` tells whether the model has a fast mode.

`agents` returns `{agents:[{name, description, model, effort, mode, spawn,
background, worktree, context}]}`. A prompt can name one with `agent`. The
default agent sends an empty `agent`.

`commands` returns `{commands:[{name, description, argument_hint, source}]}`.
The list joins builtin commands, custom commands and skills. A skill entry has
`argument_hint` `[task]` and its skill path as `source`. A client can show a
slash picker from this list and send the chosen command as prompt text.

`skills` returns `{skills:[{name, description, dir, path}]}`.

`branch` answers `{branch}` for a directory path. It answers `404` when the
directory is not in a repository.

Files, version control, worktrees and shells exist under `/v1`. See
`docs/api.md`. A client can list and read files with `GET /v1/fs/list`,
`GET /v1/fs/find` and `GET /v1/fs/read`. `GET /v1/fs/watch` is a separate SSE
stream with `watch.ready` and `fs.changed` frames and `:hb` keepalives.
`watch.ready` carries `{type, path}`. `fs.changed` carries
`{type, path, at_ns, size, exists}`.

The web client uploads a non-image file to the daemon with legacy `POST
/upload`, then puts an `@path` mention in the prompt. A native client can send
files inline with the prompt `files` field instead. There is no `/v1/upload`
route.

## Artifacts

Artifacts are persisted server records for reviewable deliverables. The full
route table is in `docs/api.md`. A mobile client needs the list, the detail,
the content bytes, comments and reviews.

```http
GET    /v1/artifacts?session={id}&status=&kind=&limit=&before=
GET    /v1/artifacts/{id}
GET    /v1/artifacts/{id}/versions?limit=&before=
GET    /v1/artifacts/{id}/versions/{version}
GET    /v1/artifacts/{id}/versions/{version}/content
GET    /v1/artifacts/{id}/comments?version=&limit=&after=
POST   /v1/artifacts/{id}/comments
DELETE /v1/artifacts/{id}/comments/{comment_id}
POST   /v1/artifacts/{id}/reviews
POST   /v1/sessions/{id}/artifacts
POST   /v1/artifacts/{id}/versions
```

`GET /v1/artifacts?session={id}` returns `{artifacts:[Artifact], next_before}`.
`Artifact` is `{id, session_id, root_session_id, kind, title, status,
current_version, created_ns, updated_ns, version, comments,
unsubmitted_comments}`. `kind` is `plan`, `walkthrough`, `diff`, `diagram`,
`image`, `html`, or `text`. `status` is `draft`, `pending_review`, `approved`,
or `rejected`. The nested `version` carries `{artifact_id, version, media_type,
size, summary, created_ns, created_by}`.

The content route returns raw bytes with `content-type: application/octet-stream`,
`cache-control: private, no-store`, `x-content-type-options: nosniff` and an
attachment filename. Decode text as UTF-8, image bytes with the image decoder,
and render HTML in a sandboxed WebView with JavaScript only for HTML and all
network, file and content access blocked. Render SVG as an image with
JavaScript disabled. Do not inject artifact text as HTML into the native view.

Comments are `{id, artifact_id, version, line_start, line_end, quote, body,
author, created_ns, submitted}`. `POST /comments` takes `{version,
line_start?, line_end?, quote?, body}`. A line range is 1-based and must match
the version content. A submitted comment cannot be deleted (`409`).

Post `{version, decision, note?, resume:true, delivery:"queue"}` to
`/reviews`. `decision` is `approve` or `reject`. The artifact must be
`pending_review` on the current version, else `409`. The reply is `{artifact,
review, prompt}`. When the session was waiting for this review, the server
starts a new turn with a prompt that carries the decision and unsubmitted
comments. Reload the transcript, the busy flag and the artifact after a
successful review.

The `artifact` tool can also read and list artifacts for the agent. Open
comments are delivered to the agent in the next session turn. A queued review
prompt marks its review and comments delivered only when a turn starts. Wire
status `rejected` maps to the UI label "Changes requested".

Each artifact change sends a live `notice` with `tool_name:"artifact"` and
`raw` set to JSON with `artifact_id` and the metadata. The durable stream maps
the stored event to `artifact.updated` with the same metadata in `data`. Refresh
the artifact list on either frame. A client that connects later gets the durable
frame from the session replay.

## Paired devices

```http
GET    /v1/tokens
DELETE /v1/tokens/{id}
```

`GET` returns `{tokens:[{id, name, created_ns, revoked_ns}]}`. `name` is the
first line of the User-Agent at pairing, cut to 40 bytes. `revoked_ns` is 0
while the token works. `DELETE` answers `{ok:true}` and `404` for an unknown or
already revoked id. A revoked token fails on every request with `401`. The
server secret is not in this list and stays valid. A client can list devices
and revoke its own entry. Revoking itself returns the app to the pair screen.

## Background behavior without a relay

There is no push in this contract. A client in the foreground holds the event
stream. In the background the operating system can freeze the app and close the
socket. The web client handles this with a visibility listener and a 3 second
away check. The native client does the same on resume:

1. Refresh permissions and questions.
2. Refresh the inbox and jobs of the open session.
3. Re-run the address race when the network changed.
4. Cancel the old stream and reconnect with the last durable cursor.
5. Reload the open session and the inbox when the stream cannot resume.
6. Refresh the session list.

A completion that happens while the app is asleep is visible on the next
resume, not as a notification.

## Interrupted turns and failed turns

The v1 log has no interrupted-turn marker. The client derives the state from
the transcript and the session `busy` flag. When `busy` is false, a tool part
with `state:"running"` has no recorded result. The client shows it as
interrupted. A failed turn lands as a `system` message. If a turn died before
the engine stored any assistant event, there is no row to mark. The stream
event `session.busy` with `busy:false` is the signal to reload the transcript
and refresh the lists.

## Errors

`/v1` uses two shapes. The standard shape is:

```json
{"error": {"code": "unauthorized", "message": "…"}}
```

The command routes also return the legacy shape:

```json
{"error": "…"}
```

The legacy shape appears on errors from prompts, session rename, delete,
interrupt, compact, fork and move. It also appears on a bad `delivery` on inbox
`PATCH`, a `413` body limit, and a store failure on a read route. The standard
shape appears on auth failures, unknown `/v1` routes, session create with a
relative `cwd`, a missing prompt text or bad JSON body, an inbox `DELETE` `404`,
an inbox `PATCH` `404` for a taken row, and permission and question reply
errors. The client must read both shapes. For the legacy shape, use the string
as the message and pick a code from the HTTP status.

Status codes:

- `400`: malformed body, unknown `delivery`, unknown model, unknown agent, a
  bad effort, an empty title or a relative `cwd`.
- `401`: missing, expired or revoked token. Return to the pair screen.
- `403`: a paired token called `POST /v1/pair`, a cross-site request, or a bad
  `Host` header.
- `404`: the session, prompt, inbox row, permission or question does not exist.
  A client treats `404` on an inbox row or a reply as already handled.
- `409`: a turn is already running, the session is busy, nothing runs to stop,
  or there is nothing to compact.
- `413`: the request body is over 32 MB.
- `500`: store or daemon failure.

## Legacy routes with no `/v1` version

The web client uses these routes because it holds a cookie. A native client
needs Bearer auth on them. Basic auth fails on legacy routes.

| Route | Why the client needs it |
| --- | --- |
| `POST /session/{id}/rewind` `{event_id, files, force}` | Undo a branch and restore files. No `/v1` route exists. |
| `GET/POST/DELETE /project` | Registered project directories for the web sidebar. `/v1` has no project list. A mobile client can group sessions by `cwd` instead. |
| `POST /upload?name=` | Save a file from the browser to the daemon machine. A mobile client sends `files` inline on a prompt instead. |
| `POST /checkpoint` | Import a checkpoint. `/v1` has export only. |
| `GET /session/{id}` | The full stored event branch. A native client uses `/v1/sessions/{id}/messages` instead. |
| `GET /session/{id}/tree` | The event tree as text. No `/v1` route exists. |
| `POST /session/{id}/cancel` | The v1 name is `POST /v1/sessions/{id}/interrupt`. |

## Testing the engine

The contract can be tested without a client:

- Pair: run `oi pair`, decode the QR JSON, redeem the code at a remote address,
  call `/v1/info` with the returned token, and compare `server_id` across the
  LAN and tunnel addresses. Redeem a host-bound link code on another host and
  expect `401`. Redeem one code eight times and expect `401` on the ninth. An
  expired code answers `401`.
- Auth: Basic with the token, Bearer with the token, a revoked token, no token,
  and a token from another daemon.
- Sessions: create sessions with `cwd`, list pages with `limit` and `cursor`,
  rename one, read transcript pages with `after_seq`, `before_seq` and `tail`,
  and delete one. Prove that `after_seq` includes the given index and that
  `limit` counts messages. Prove that repeated `cursor` calls reach every
  session and end with `next_cursor: null`. Prove that `tail=1` returns the
  newest messages and that `before_seq=prev_seq` walks older pages in time
  order until `prev_seq` is `null`. Check that a bad `before_seq` answers
  `400`.
- Report message: run a background sub-agent and read the parent transcript.
  Prove that the parent has a `report` message with the report text and child
  metadata.
- Stream: connect with `session=` and `after=<head>`, send a prompt, check the
  frame types and data, take the cursor from a durable frame `id`, reconnect
  with that cursor, and make sure that no durable event is lost or repeated.
  Make sure that `stream.ready.cursor` equals the `after` value. Check that the
  durable rows arrive after the turn end without a reconnect.
- Live notices: trigger a permission request and a question call on a
  `/v1/events` stream. Check that each `notice` frame has `tool_id`,
  `tool_name` and `raw`, and that `raw` parses to the full request.
- Inbox: send a steer and a queue prompt while a turn runs. List the inbox,
  PATCH the delivery, DELETE a row, and restart the daemon to prove the row
  survives. Check the `inbox.updated` frames for `added`, `changed`,
  `cancelled` and `delivered`.
- Approvals and questions: trigger a permission request and a question call,
  read both lists, answer both, and make sure that a second reply answers
  `404`.
- Errors: read one response of each error shape and make sure that the client
  parses both.


## Session controls

These routes exist for mobile clients that record selection and manage
sessions without sending a prompt.

| Method | Path | Request | Response |
| --- | --- | --- | --- |
| GET | `/v1/sessions` | `?cwd=&cursor=&limit=&q=&archived=` | Each session adds `archived`, `model`, `agent`, `effort`, `fast`. `q` searches titles. `archived=1` lists archived sessions. |
| GET | `/v1/sessions/{id}` | — | Same fields as one list entry. |
| GET | `/v1/sessions/{id}/family` | — | `{sessions:[root], children:[...]}` with every descendant. |
| POST | `/v1/sessions/{id}/wait` | `?timeout_ms=` body `{}` | `{session_id, busy, timed_out, head}`. Long-polls until idle or timeout (default 25000 ms, max 120000 ms). |
| POST | `/v1/sessions/{id}/archive` | `{}` | `{session_id, archived:true}`. |
| POST | `/v1/sessions/{id}/unarchive` | `{}` | `{session_id, archived:false}`. |
| GET | `/v1/sessions/{id}/model` | — | `{session_id, model, effort, fast}`. |
| POST | `/v1/sessions/{id}/model` | `{model?, effort?, fast?}` | Stores the selection used by later prompts. Unknown model or effort: `400`. |
| GET | `/v1/sessions/{id}/agent` | — | `{session_id, agent}`. |
| POST | `/v1/sessions/{id}/agent` | `{agent}` | Stores the profile. Empty resets it. Unknown profile: `400`. |

`GET /v1/info` lists the supported features in `capabilities`: `sessions`,
`messages`, `prompts`, `permissions`, `questions`, `models`, `commands`,
`files`, `vcs`, `artifacts`, `events`, `inbox`, `children`, `jobs`, `shell`,
`compact`, `fork`, `family`, `wait`, `search` and `archive`.

A pending permission or question is stored in the database. After a daemon
restart, `GET /v1/permissions` and `GET /v1/questions` still list the open
items. A reply to a stale item answers `404`, and the client drops the card.
