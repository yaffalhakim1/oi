# oi HTTP API reference

Every route the daemon answers, what it takes, and what it returns. Two
surfaces exist and both are supported:

- **`/v1`**: the versioned API for your own clients. Authenticated.
- **the unversioned routes**: what the bundled web UI uses, kept as they are.
  They are listed at the end so nothing is a mystery, but new clients use
  `/v1`.

Source of truth is `src/serve.zig` (`fn route`, `fn routeApi`) and `src/api/*`.
The endpoint tables below were checked against it.

## Conventions

- **Base**: `http://127.0.0.1:4173` by default, or the public tunnel URL.
- **Content type**: `application/json` unless a row says otherwise.
- **Auth** for `/v1` routes, any one of:
  - `Authorization: Basic base64("oi:" + secret)` where the password is either
    the server secret (`<data>/secret`) or a paired session token,
  - `Authorization: Bearer <secret>` or `Authorization: Bearer <session token>`,
  - `?auth_token=<percent-encoded base64("oi:" + secret or session token)>` for
    clients that cannot set headers,
  - the `oi_session_<port>` cookie (the plain `oi_session` name also works)
    holding a session token.
- **Session tokens** (from pairing or `POST /auth/session`) live 400 days. The
  server secret is never revocable through the device list. A revoked session
  token fails on every form it can be presented in.
- **Host check**: a request whose `Host` is not an allowed address is refused
  with `403`.
- **Errors**: `/v1` answers use `{"error":{"code":"…","message":"…"}}` with
  codes `bad_request`, `unauthorized`, `forbidden`, `not_found`, `internal`,
  `method_not_allowed`, `too_large`, `not_a_directory`, `not_a_repo`,
  `git_missing`, `no_base`, `already_a_repo`, `failed`, `conflict`. Command routes (see
  [Errors](#errors)) and the unversioned routes use legacy `{"error":"…"}`.
- **Timestamps**: integers, nanoseconds since the epoch, named `*_ns`.
- **Limits**: JSON bodies 32 MB, uploads 32 MB, a file read 8 MiB per request,
  a shell log 64 MiB, artifact create/update bodies 16 MiB. Artifact content
  limits are 256 KiB for diagram, 1 MiB for text kinds, and 10 MiB for image.

## Service

| Method | Path | Request | Response |
| --- | --- | --- | --- |
| GET | `/v1/health` | — | `{ok, name, version, token}`. Requires auth like every `/v1` route: without it the answer is `401`. `token` is a boolean: the daemon requires a credential. The unversioned `GET /health` is the unauthenticated one and returns the same shape. |
| GET | `/v1/info` | — | `{name, server_id, version, pid, port, urls[], capabilities[], tunnel}`. `server_id` is 32 hex characters derived from the secret, stable across restarts and addresses. `urls` lists every reachable address, loopback first, plus the tunnel URL while up. `capabilities` is `["sessions","messages","prompts","permissions","questions","models","commands","files","vcs","artifacts"]`. `tunnel` is the public URL string while the tunnel is attached, else `null`. |
| POST | `/v1/pair` | Bearer or Basic with the server secret | `{code, expires_in, name, urls[], links[]}`. Needs the server secret (or the legacy token), not a paired session token: a paired token answers `403 {"error":{"code":"forbidden","message":"pairing requires the server secret"}}`. `expires_in` is 300. `links` holds one `{url, code, kind}` per printed link: `kind` is `local` for the first (loopback) address and `remote` for every other. Each `links[].code` is bound to the host of its link. Every code lives for 300 s and accepts at most 8 redemptions; a browser that already holds a valid session cookie is redirected without spending one. The top-level `code` and `urls` keep the old shape with one unbound code for the QR payload and older clients. |
| GET | `/auth/connect/{code}` | — | The code is the credential. A code bound to a host only redeems when the request `Host` matches. **Browser branch** (the `Accept` header contains `text/html`, case-insensitive): sets the `oi_session_<port>` cookie (`Path=/`, `HttpOnly`, `SameSite=Lax`, `Max-Age=400 days`, plus `Secure` over the tunnel or a `https` `X-Forwarded-Proto`) and answers `302 /`. A browser that already holds a live session cookie gets `302 /` without a new cookie and without spending a use. **JSON branch** (no `Accept: text/html`, for example curl or a native client): `200 {token, device_name, urls[]}`. The device name is the first line of the User-Agent, trimmed and cut to 40 bytes, or `"device"` when the header is absent. Used, expired or wrong-host code: `401`. |
| POST | `/auth/session` | `{token}` or `Authorization: Bearer <raw token>` | Exchanges the raw server secret or legacy token for the HttpOnly session cookie (`200 {ok:true}`). A valid existing session cookie answers `200 {ok:true}` without a new cookie. A session token is not accepted here. Invalid or missing token: `401 {"error":{"code":"unauthorized",…}}`. Any method other than POST: `405` with code `method_not_allowed`. |

### Errors

`/v1` routes answer `{"error":{"code":"…","message":"…"}}`. Routes that run a
kernel command (prompts, rename, interrupt, compact, fork, move, delete,
checkpoint, inbox PATCH, permission rule add and remove, and the catalogs) pass
the command result through. Those failures use the legacy
`{"error":"…"}` string shape. Examples: `"no such session"`, `"the session is
busy"`, `"title is required"`, `"no turn is running on this session"`,
`"a turn is already running on this session"`, `"delivery must be steer or
queue"`, `"unknown agent \"x\""`, `"unknown model \"x\""`. A prompt with no
text and no media answers `400 {"error":{"code":"bad_request","message":"text
is required"}}`. The unversioned routes always use `{"error":"…"}`.

## Sessions

| Method | Path | Request | Response |
| --- | --- | --- | --- |
| GET | `/v1/sessions` | `?cwd=&cursor=&limit=&q=&archived=` | `{sessions:[{id,title,cwd,head,events,created_ns,updated_ns,busy,archived,model,agent,effort,fast}], next_cursor}`. Root sessions only, newest first. `limit` defaults to 50 and is clamped to 1..500. `cwd` is an exact string filter. `q` searches titles, case-insensitive. `archived=1` lists archived sessions instead of active ones. `cursor` is the opaque `next_cursor` from the previous page; it selects sessions older than that id. `next_cursor` is the last shown session id when an older page exists, else `null`. |
| POST | `/v1/sessions` | `{cwd?}` | `201 {id}`. `cwd` must be absolute or start with `~`, else `400 {"error":{"code":"bad_request","message":"cwd must be absolute"}}`. |
| GET | `/v1/sessions/{id}` | — | `{id,title,cwd,head,events,created_ns,updated_ns,busy,archived,model,agent,effort,fast}` metadata only. It does not include the transcript. Use the messages route or the legacy `GET /session/{id}`. Unknown id: `404`. |
| PATCH | `/v1/sessions/{id}` | `{title}` | `{ok:true}`. `400 {"error":"title is required"}` on an empty title, `404` unknown. |
| DELETE | `/v1/sessions/{id}` | — | `{deleted:n}`. Children and their events go too. An unknown session answers `200 {deleted:0}`. |
| GET | `/v1/sessions/{id}/messages` | `?after_seq=&before_seq=&tail=&limit=` | `{messages:[{id,seq,role,created_ns,usage?,model?,effort?,fast?,agent?,status?,description?,child?,footer?,parts[]}], prev_seq?}`. `prev_seq` appears only for a backward request. See below. |
| GET | `/v1/sessions/{id}/children` | — | `{children:[{id,agent,title,state,events,spawn_event}]}` with `state` `queued`, `running` or `done`. |
| GET | `/v1/sessions/{id}/jobs` | — | `{jobs:[{id,kind,status,summary,started_ns}]}`: background shells still running for the session and its sub-agents. `kind` is `shell` and `summary` is the command. |
| POST | `/v1/sessions/{id}/fork` | `{event_id?, title?}` | `201 {id, session_id, parent_session, head}`. |
| POST | `/v1/sessions/{id}/move` | `{cwd}` | `{moved:n, cwd}`. |
| GET | `/v1/sessions/{id}/family` | — | `{sessions:[root], children:[...]}`. The root is the session itself; `children` lists every descendant, newest first. Unknown id: `404`. |
| POST | `/v1/sessions/{id}/wait` | `?timeout_ms=` | `{session_id, busy, timed_out, head}`. Holds until the session is idle or `timeout_ms` passes (default 25000, clamped to 0..120000). Idle: `{busy:false, timed_out:false, head}`. Timeout: `{busy:true, timed_out:true}`. The body is ignored. |
| POST | `/v1/sessions/{id}/archive` | `{}` | `{session_id, archived:true}`. Hides the session from the default list. Unknown id: `404`. |
| POST | `/v1/sessions/{id}/unarchive` | `{}` | `{session_id, archived:false}`. |
| GET | `/v1/sessions/{id}/model` | — | `{session_id, model, effort, fast}`. |
| POST | `/v1/sessions/{id}/model` | `{model?, effort?, fast?}` | `{session_id, model, effort, fast}`. Records the selection that later prompts on this session run with. Unknown model or effort: `400`. |
| GET | `/v1/sessions/{id}/agent` | — | `{session_id, agent}`. An empty string means the root default. |
| POST | `/v1/sessions/{id}/agent` | `{agent}` | `{session_id, agent}`. Unknown profile: `400`. An empty string resets it. |
| GET | `/v1/sessions/{id}/checkpoint` | — | portable checkpoint document. |

### Messages

`GET /v1/sessions/{id}/messages` projects the session's event log into
messages. Unknown session: `404`.

- **`after_seq`** is the starting event index, inclusive. The default is 0.
  Indexes past the end give an empty list.
- **`limit`** is the maximum number of messages, not events. The default is
  200 and it is clamped to 1..500.
- **`before_seq`** is an exclusive upper bound: only events before this index
  are candidates. A non-number value answers `400 {"error":{"code":"bad_request","message":"before_seq must be a number"}}`.
- **`tail=1`** or **`tail=true`** takes the newest `limit` messages instead of
  the oldest. Messages are always returned in time order, oldest first.
- A request with `before_seq` or `tail` is a backward request. Its response
  adds `prev_seq`: the `before_seq` value for the next older page, or `null`
  when no older message exists. A forward request has no `prev_seq` field.
- **`seq`** is the index of the event in the session path (0 based). It counts
  every log event, so `seq` values can have gaps where bookkeeping events were
  skipped.
- **`id`** is `msg_<event id>`.
- **`role`** is `user`, `assistant`, `system` or `report`. `user`, `steer` and
  `context` events become `user` messages. `assistant` events become
  `assistant` messages, except an assistant event with
  `stop_reason: "refusal"`, which is dropped. `compaction`, `error` and
  `instructions` events become `system` messages. `agent_report` events, which
  record background sub-agent reports, become `report` messages. Bookkeeping
  events (`tool_result`, `tools_activated`,
  `plugin_load`, `plugin_reload`, `inner_tool_call`, `agent_spawn`, `title`)
  produce no message of their own.
- A **report** message carries `agent`, `status`, `description`, `child` and
  `footer` when the event has them. `child` is the child session id (`agent_id`
  in the event). Its text part holds the report text.
- **`usage`** is `{input, output}` on assistant messages. `model` appears when
  the event carries one. On user messages `model`, `effort` and `fast` appear
  when the event payload carries them.
- **`parts`**:
  - `{"id","type":"text","text"}`. Text longer than 4 MiB is cut to 4 MiB and
    carries `"truncated":true`.
  - `{"id","type":"reasoning","text"}` from a `thinking` or
    `redacted_thinking` block. Text longer than 4 MiB is cut and marked
    `"truncated":true`. A redacted block keeps an empty text.
  - `{"id","type":"tool","call_id","name","input","state","output?","…"}`.
    `state` is `running` while no matching `tool_result` exists. Otherwise it
    is `completed` or `failed`, and `output` holds the result text. `input` is
    the JSON value of the call input, or `null`.
  - `{"id","type":"image"}` and `{"id","type":"file"}` on user messages with
    attached blocks. Never hold the payload. Newer events add `name`,
    optional `path`, `media_type`, `bytes` and `kind`; older events keep only
    `id` and `type`.
  - A part `id` is `prt_<event id>_<index>`.

A failed turn also lands as an `error` event, which becomes a `system`
message so a client never sees silence.

A fork copies the history from the root to `event_id` (default: the current
head) into a new root session, with fresh event ids. It is a copy, not a shared
prefix: deleting or rewinding one does not touch the other, and appending to the
fork leaves the source alone. A `keep_from` inside a copied compaction is
remapped into the copy. An `event_id` outside the session answers `404`.

Move repoints a session and the children that shared its working directory to
`cwd`. Children already elsewhere (a worktree checkout) keep theirs. `cwd` must
exist and be absolute (`~` expands to the home directory). A missing directory
is `400`, an unknown session is `404`, and a session with a turn running is
`409`.

## Turns

| Method | Path | Request | Response |
| --- | --- | --- | --- |
| POST | `/v1/sessions/{id}/prompts` | `{text, model?, effort?, fast?, agent?, wait?, delivery?, steer?, id?, images[], files[]}` | Idle: `202 {session_id, model, status:"running"}`. Busy with steer: `200 {session_id, steered:true, pending:true, prompt_id}`. Busy with queue: `202 {session_id, queued:true, prompt_id}`. Busy with `wait:true` (and no steer): `409 {"error":"a turn is already running on this session"}`. Idle with `wait:true`: holds the reply until turn end, then `202 {session_id, model, stop_reason, steps, tokens_in, tokens_out, cost_usd, error}`. See below. |
| POST | `/v1/sessions/{id}/interrupt` | — | `202 {ok:true}`. Nothing running: `409 {"error":"no turn is running on this session"}`. |
| POST | `/v1/sessions/{id}/compact` | `{focus?}` | `202 {session_id, status:"compacting"}`. Busy: `409 {"error":"the session is busy"}`. Nothing to compact: `409 {"error":"nothing to compact yet"}`. Unknown session: `404`. |

### Prompt body

- **`text`**: string. Required unless `images` or `files` is non-empty. A
  request with neither answers `400` with code `bad_request`.
- **`model`**: `provider/model`. Defaults to the model selected for the session,
  then the model the session last used, then the configured default. Unknown
  name: `400`.
- **`effort`**: `none`, `minimal`, `low`, `medium`, `high`, `xhigh` or `max`.
  Defaults to the session's selected effort, then the configured one. Another
  value: `400`.
- **`fast`**: boolean.
- **`agent`**: agent profile name from `GET /v1/agents`. Defaults to the
  agent selected for the session. The profile becomes the turn's identity,
  permission ceiling and tool allowlist, and fills in an unset model and
  effort. Unknown name: `400 {"error":"unknown agent \"<name>\""}`.
- **`wait`**: boolean, default false. Holds the reply until the turn ends and
  returns `{session_id, model, stop_reason, steps, tokens_in, tokens_out,
  cost_usd, error}` where `error` is `null` or a string. `wait` does not queue
  a busy session: it answers `409`.
- **`delivery`**: `steer` or `queue`. Another value: `400 {"error":"delivery
  must be steer or queue"}`. The default while a turn runs is `queue`. The
  older boolean `steer: true` means `delivery: "steer"` when `delivery` is
  absent.
- **`id`**: client id string, at most 255 bytes. It makes a retry idempotent,
  including a retry after the turn started. The server stores a digest of the
  id on the user event. A retry with the same id and the same text answers
  `200 {session_id, duplicate:true, event_id}` and starts no second turn. The
  same id with different text answers
  `409 {"error":"prompt id already used with different text"}`. While the
  prompt is still in the inbox, the inbox also keeps one row per session and
  client id.
- **`images`**: array of `{media_type, data}`. `data` is base64. Also accepts
  `mimeType` in place of `media_type`. PNG, JPEG, GIF or WebP only, at most
  5 MB decoded and 8000 pixels per side. The magic bytes must match the
  declared type. One bad image fails the request with `400`.
- **`files`**: array of `{data, name?, media_type?}` or `{uri, name?}`. With
  `data`, the value is base64: at most 32 MB decoded. `filename` and
  `mimeType` are accepted as aliases. With `uri`, a `data:` URI is decoded
  into the same shape and a `file:` URI is ignored because the prompt text
  already names the path as an `@` mention, which expansion attaches with
  its permission checks. A text file up to 1 MB is inlined, a native image,
  PDF or audio within inline limits is sent as a media block, and any other
  file is saved under `<data>/uploads` and attached as a path reference.
- **`skills`**: array of `{id}`. Each `id` is a skill `path` or `name` from
  `GET /v1/skills`. The skill instructions are attached as one text block.

### Delivery and replies

While a turn runs, `delivery` picks where the prompt waits. `steer` stores a
pending steer in the inbox. The running turn promotes it into a `steer` event
at its next step boundary. `queue` waits for the turn to end and then starts
one queued prompt per turn. See
[Steering a running turn](#steering-a-running-turn).

| Request | Reply |
| --- | --- |
| idle, no `steer` | `202 {session_id, model, status:"running"}` |
| idle, `delivery:"steer"` or `steer:true`, turn still idle | `202 {session_id, model, status:"running", steered:false}`: a steer with no turn to join starts a turn of its own |
| busy, `delivery:"steer"` or `steer:true` | `200 {session_id, steered:true, pending:true, prompt_id}` |
| busy, `delivery:"queue"` or no delivery field | `202 {session_id, queued:true, prompt_id}` |
| busy, `wait:true` and no steer | `409 {"error":"a turn is already running on this session"}` |
| idle, `wait:true` | waits for turn end, then `202` with the turn result |
| same `id`, same text as an earlier prompt | `200 {session_id, duplicate:true, event_id}` |
| same `id`, different text | `409 {"error":"prompt id already used with different text"}` |
| unknown session | `404 {"error":"no such session"}` |

## Prompt inbox (server-side queue)

Sending to a busy session queues the prompt instead of refusing it.

| Method | Path | Request | Response |
| --- | --- | --- | --- |
| GET | `/v1/sessions/{id}/inbox` | — | `{inbox:[{prompt_id, text, model, effort, delivery}]}`, oldest first. `model` and `effort` are empty strings when the stored prompt has none. |
| PATCH | `/v1/sessions/{id}/inbox/{prompt_id}` | `{delivery:"steer" \| "queue"}` | `delivery:"steer"` while busy: `200 {session_id, prompt_id, delivery:"steer", pending:true}`. Any delivery: `200 {session_id, prompt_id, delivery:<value>, pending:<delivery is steer>}`. `delivery:"steer"` while idle takes the row and starts a turn, then replies with that prompt's reply (`202` or `200`). Bad delivery: `400 {"error":"delivery must be steer or queue"}`. Missing or already started row: `404 {"error":{"code":"not_found","message":"no such prompt in the inbox"}}`. |
| DELETE | `/v1/sessions/{id}/inbox/{prompt_id}` | — | `{ok:true}`. Missing or already started row: `404 {"error":{"code":"not_found","message":"not found"}}`. |

The inbox is a SQLite row, so a pending prompt survives a daemon restart. On
start the daemon starts one turn per session with pending rows. It is listed
until a turn promotes a steer, a turn end takes one queued prompt, a client
changes its delivery, or a client deletes it.

One queued prompt starts at each normal turn end. A user stop resumes pending
steers only. Queued prompts stay parked until a client steers one.

Every inbox change emits an event. The legacy `/events` stream sends kind
`inbox` with `raw` set to `{"op":"added"}`, `{"op":"changed"}`,
`{"op":"cancelled"}` or `{"op":"delivered"}`. The `/v1/events` stream sends
`inbox.updated` with data `{"inbox":{"op":…}}`. When a running turn promotes
steers, the delivered event carries the new event ids:
`{"op":"delivered","items":[{"id":"<prompt_id>","event_id":"<event id>","text":…,"images":<count>}]}`.
The web client uses these items to turn pending steers into visible `steer`
messages.

The web client uses the legacy mirrors `GET /session/{id}/inbox`,
`PATCH /session/{id}/inbox/{prompt_id}` and
`DELETE /session/{id}/inbox/{prompt_id}`. They answer the same JSON and accept
the same legacy credentials as the other `/session` routes.

Verified: a busy steer answered `200` with `pending:true` and showed in the
inbox as `delivery:"steer"`. The next step promoted it to a `steer` event. A
queued row was flipped `queue -> steer -> queue -> steer` with `PATCH` and ran
at the next boundary. A normal turn end started one queued prompt. After a stop
the queue stayed parked, and `PATCH {delivery:"steer"}` woke it.

## Realtime

| Method | Path | Request | Response |
| --- | --- | --- | --- |
| GET | `/v1/events` | `?session=&after=&types=`, or `Last-Event-ID` header | Server-Sent Events |

Every frame is `data: <json>` followed by a blank line. A durable frame also
has an `id: <event id>` line before its `data:` line, so a client can send it
back as `Last-Event-ID` on reconnect. The stream sends a `:hb` comment every
15 s. The first frame is `stream.ready`:

```json
{"type":"stream.ready","stream_id":"<16 hex>","cursor":"<the after value>"}
```

`cursor` echoes `after` (or `Last-Event-ID` when `after` is absent) exactly
as sent, or an empty string when absent.

Two frame shapes follow. **Durable frames** come from the event log and carry
`id`, `seq`, `type`, `session_id`, `at_ns` and `data`:

```json
{"id":"e_…","seq":3,"type":"message.created","session_id":"s_…","at_ns":0,"data":{…}}
```

**Live frames** come from kernel updates. They carry `type`, `session_id`,
`at_ns`, `"ephemeral":true` and `data`. They have no `id` or `seq`:

```json
{"type":"part.delta","session_id":"s_…","at_ns":0,"ephemeral":true,"data":{"message_id":"m_…","part":"text","text":"…"}}
```

`types=` is a comma-separated list of event type names. It filters live and
durable frames. Unknown names match nothing.

`session=` narrows live frames to one session and its sub-agents (matched by
`session_id` or `root_session_id` prefix). It also turns on replay: the stream
first writes durable frames from the session log, starting after the event with
id `after` (or `Last-Event-ID`, or from the start when both are absent), then
follows live. The
daemon subscribes to live updates before it starts the replay, so an update
that arrives during replay is queued and sent after the replay. After
each `turn_end` or `agent_end` update, the stream writes the durable rows the
deltas summarised and advances its cursor. A client that stays connected
therefore gets the durable rows for every turn. The assistant `message.created`
row has no text, so the client reads the transcript from
`/v1/sessions/{id}/messages`. Without `session=` there is no replay and no
durable frames: the stream sends live ephemeral frames only. Without `session=`
a `types=` filter still applies to live frames.

The stream closes after one of two live sentinel frames when the client must
recover:

| `data` | Meaning |
| --- | --- |
| `{"type":"stream.expired","session_id":"s_…"}` | The cursor is not on the session's branch (for example a rewound or forked session). Reload the transcript, then reconnect from the newest head with a new cursor. |
| `{"type":"stream.overflow","session_id":"s_…"}` | The live queue hit 1024 frames. Reconnect at once, with the last durable cursor as `Last-Event-ID`. |

A durable frame that `types=` filters out still advances the cursor, so the
client does not replay it forever.

### Live frame types

| `type` | Source update | `data` |
| --- | --- | --- |
| `part.delta` | text | `{message_id, part:"text", text, chunk}` |
| `part.delta` | thinking | `{message_id, part:"reasoning", text, chunk}` |
| `tool.started` | tool_call | `{tool_id, name, input}` where `input` is a JSON string |
| `tool.completed` | tool_result | `{tool_id, is_error, output}` |
| `session.busy` | turn_start | `{busy:true, run_id, user_event_id}` |
| `session.busy` | turn_end | `{busy:false, stop_reason, usage:{input, output, cost_usd}, run_id}` |
| `message.completed` | step_end | `{message_id:"m_…", event_id:"e_…", transcript_id:"msg_e_…", stop_reason}`. One assistant step ended. `message_id` is the live id on `part.delta` and `tool.*`, `transcript_id` is the id in `/v1/sessions/{id}/messages`, and `event_id` is the raw log event id. Live only. |
| `session.updated` | title | `{title}` |
| `inbox.updated` | inbox | `{inbox:{op, items?}}` with `op` one of `added`, `changed`, `cancelled`, `delivered` and `items:[{id,event_id,text,images}]` on a delivered steer batch |
| `notice` | notice | `{text, tool_id, tool_name, is_error, parent_session_id, parent_tool_id, root_session_id, agent, depth, raw}`. `raw` is a JSON string with the permission, question or artifact metadata. `tool_name:"artifact"` marks an artifact change. |
| `error` | error | `{text, is_error}` |
| `subagent.activity` | agent_start, agent_end, agent_status | `{agent, text, parent_session_id, tool_id, depth}` |

There is no `session.created` event. A turn end maps to `session.busy` with
`busy:false`.

### Durable frame types

| `type` | Log event | `data` |
| --- | --- | --- |
| `message.created` | user, steer, context | `{id:"msg_<event id>", role:"user", text}` |
| `message.created` | assistant | `{id:"msg_<event id>", role:"assistant", model, usage:{input, output}}` |
| `tool.completed` | tool_result | `{tool_id, is_error, output}` |
| `compaction.completed` | compaction | `{id:"msg_<event id>"}` |
| `subagent.activity` | agent_spawn, agent_report | `{id:"<event id>"}` only |
| `artifact.updated` | artifact | `{action, artifact_id, session_id, root_session_id, kind, title, version, status, summary}` plus `comment_id` for comment events and `decision`, `review_id` for reviewed events |

Other log events have no durable frame. The durable `subagent.activity` frame
is a weak shape: it carries only the event id. The parent transcript carries a
`report` message for each `agent_report` event through `/v1/sessions/{id}/messages`.

`run_id` is the raw id of the `user` event that started the turn, and
`chunk` counts deltas in the current step from 1, separately for text and
reasoning. A client can match `session.busy`, `message.completed` and the
transcript message to the same run.

A live `notice` frame carries the same fields as a legacy `Update`, including
`tool_id`, `tool_name` and `raw`. Parse `raw` as JSON to get the permission or
question detail. `tool_name: "question"` marks a question request. A notice is
live only and is not replayed. A client that connects after the request was
announced polls `GET /v1/permissions` and `GET /v1/questions` to get open
requests.

## Artifacts

Artifacts are persisted server records for reviewable deliverables: plans,
walkthroughs, diffs, diagrams, images, HTML, and text. Metadata lives in
SQLite. Content lives in content-addressed files under
`<data>/artifacts/blobs/`. Artifacts belong to a session; a child session's
artifact is listed under its root session. The agent creates them with the
`artifact` tool. The HTTP routes below use the same records.

| Method | Path | Request | Response |
| --- | --- | --- | --- |
| GET | `/v1/artifacts` | `?session=&status=&kind=&limit=&before=` | `{artifacts:[Artifact], next_before}`. Newest updated first. `before` is the last id of the previous page. `limit` defaults to 50 and is clamped to 1..200. |
| POST | `/v1/sessions/{id}/artifacts` | `{kind, title, media_type?, content?|data?, summary?, review?}` | `201 Artifact`. `data` is base64 for binary kinds. `kind` is `plan`, `walkthrough`, `diff`, `diagram`, `image`, `html`, or `text`. `media_type` must match the kind. `review` defaults to true for plan and walkthrough, else false. A body over 16 MiB answers `413`. |
| GET | `/v1/artifacts/{id}` | — | `Artifact` with its current `version` and comment counts. |
| POST | `/v1/artifacts/{id}/versions` | `{content?|data?, media_type?, summary?, review?, if_version?}` | `201 Artifact` with the new current version. `if_version` is an optimistic check; a stale value answers `409`. A new version resets status to `pending_review` when `review` is true, else `draft`. |
| GET | `/v1/artifacts/{id}/versions` | `?before=&limit=` | `{versions:[Version], next_before}`. Newest version first; `before` is a version number. |
| GET | `/v1/artifacts/{id}/versions/{version}` | — | `Version`. |
| GET | `/v1/artifacts/{id}/versions/{version}/content` | — | Raw bytes. Headers: `content-type: application/octet-stream`, `cache-control: private, no-store`, `x-content-type-options: nosniff`, `content-disposition: attachment; filename="<id>-v<version>.<ext>"`. Render HTML and SVG only in a sandboxed frame with network blocked. |
| GET | `/v1/artifacts/{id}/comments` | `?version=&limit=&after=` | `{comments:[Comment], next_after}`. Oldest first; `version` 0 returns all versions. |
| POST | `/v1/artifacts/{id}/comments` | `{version?, line_start?, line_end?, quote?, body}` | `201 Comment`. Line ranges are 1-based and checked against the version content. `body` is required; `quote` is at most 1024 bytes. |
| DELETE | `/v1/artifacts/{id}/comments/{comment_id}` | — | `{ok:true}`. A comment already attached to a review prompt answers `409`. |
| POST | `/v1/artifacts/{id}/reviews` | `{version, decision, note?, resume?, delivery?}` | `200 {artifact, review, prompt}`. `decision` is `approve` or `reject`. The artifact must be `pending_review` on the current version, else `409`. With `resume:true` the server sends a prompt to the artifact's session that carries the decision, the note, and the unsubmitted comments; `prompt` is the prompt reply and `delivery` defaults to `queue`. With `resume:false`, `prompt` is `null`. |

`Artifact` fields: `{id, session_id, root_session_id, kind, title, status,
current_version, created_ns, updated_ns, version, comments,
unsubmitted_comments}`. `status` is `draft`, `pending_review`, `approved`, or
`rejected`.

`Version` fields: `{artifact_id, version, media_type, size, summary,
created_ns, created_by}`.

`Comment` fields: `{id, artifact_id, version, line_start, line_end, quote, body,
author, created_ns, submitted}`.

`Review` fields: `{id, artifact_id, version, decision, note, author,
created_ns, prompt_event_id}`.

The `artifact` tool has `create`, `update`, `list` and `read`. `read` returns
artifact metadata, versions, review history, all comments with id, version,
line range, quote and body, and numbered content capped with a line-range
continuation hint. `list` returns the session root's artifacts.

When the agent calls the artifact tool with `review:true`, the turn ends with
stop reason `review` after the tool result. The user reviews the artifact and
posts a decision. `resume` defaults to true. A review sent with `resume:false`
can be resent later while its prompt was never delivered. Comments and the
review are marked delivered only when a real turn starts from the prompt, not
when the prompt queues. An ordinary user message also delivers open comments
and undelivered reviews as a tainted `context` event before the first model
step.

Wire words map as follows: decision `reject` writes status `rejected`, and the
web and Android labels say "Changes requested". Status `pending_review` means
submitted for review. Each artifact change appends an `artifact` log event and
sends a live `notice` with `tool_name:"artifact"`; the durable stream maps the
log event to `artifact.updated`. A reviewed payload also carries `decision` and
`review_id`. Clients refresh their artifact list on either frame.

## Paired devices

Pairing records the token it issues with a device name (the first line of the
User-Agent, cut to 40 bytes). List them to see what is connected, and revoke
one without rotating the server secret.

| Method | Path | Request | Response |
| --- | --- | --- | --- |
| GET | `/v1/tokens` | — | `{tokens:[{id,name,created_ns,revoked_ns}]}`. `revoked_ns` is 0 while the token works. |
| DELETE | `/v1/tokens/{id}` | — | `{ok:true}`. Unknown or already revoked id: `404`. |

The secret itself is not in this list and cannot be revoked here. A revoked
token fails on every form it can be presented in: Bearer, Basic, `auth_token`
and the browser cookie.

## Approvals and questions

| Method | Path | Request | Response |
| --- | --- | --- | --- |
| GET | `/v1/permissions` | — | `{permissions:[Update]}`. Each entry is the full `Update` object of its notice, oldest first. |
| POST | `/v1/permissions/{id}/reply` | `{decision:"allow"\|"always"\|"reject"}` | `{ok:true}`. Bad decision: `400` with code `bad_request`. Answered, expired or cancelled: `404` with code `not_found`. |
| GET | `/v1/questions` | — | `{questions:[Update]}`. Each entry is the full `Update` object of its `question` notice, oldest first. |
| POST | `/v1/questions/{id}/reply` | `{answers?: string[][], dismiss?: boolean, message?: string}` | `{ok:true}`. `400` without a truthy `dismiss` and a non-empty `answers`. Answered, expired or cancelled: `404` with code `not_found`. |

An `Update` is the data object of a legacy `/events` message:

```json
{"session_id":"…","text":"…","tool_id":"…","tool_name":"…","is_error":false,"parent_session_id":"…","parent_tool_id":"…","root_session_id":"…","agent":"…","depth":0,"tokens_in":0,"tokens_out":0,"cost_usd":0,"raw":"<JSON string>"}
```

These lists do not flatten the permission fields. The details live in `raw`,
which is a **JSON string**, not an object. Parse it a second time.

- For an approval, `tool_id` and `raw.permission_id` hold the id `p<id>`.
  `tool_name` holds the tool name. `raw` parses to
  `{"permission_id","command","diff","rules"}`. `rules` is the list of rules
  that `always` saves. `text` is a summary line.
- For a question, `tool_id` and `raw.question_id` hold the id `q<id>`.
  `tool_name` is `question`. `raw` parses to
  `{"question_id","questions":[{header,question,options:[{label,description}],multiple}]}`.

The `/v1/events` `notice` frame carries the same request detail fields as the
list entry, including `tool_id`, `tool_name` and `raw`. The web client still
polls both
lists on connect, on reconnect, on resume and on every `notice` to re-sync.
A client that connects after the ask was announced needs the list poll: the
notice is live only and is not replayed.

A question request carries `questions`: one entry per question, each
`{header, question, options:[{label, description}], multiple}`. `answers` is one
string list per question, in the same order. An empty list means the user did
not answer. `dismiss: true` cancels the questions: with `message`, the message
is model-facing feedback and the turn continues. Without it, the step ends.
A free-form answer is a normal string in the list, so it needs no option in
`options`.

The model reads one line back:
`User has answered your questions: "<question>"="<answers joined by , >". You can now continue with the user's answers in mind.`,
or `Unanswered` in place of the answers. Several questions are joined with
`, `.

A `question` call is governed by a permission rule named `question` with
resource `*`, so `deny question(*)` blocks it before any dialog appears. With
no client that can show the dialog (line mode, a headless caller), the call
fails with `no client can answer questions in this mode`. The daemon waits at
most 10 minutes for an answer.

The legacy `/events` notice for a question carries the whole call in `raw`:

```json
{"session_id":"ses_1","tool_name":"question","tool_id":"q1","raw":"{\"question_id\":\"q1\",\"questions\":[{\"header\":\"Framework\",\"question\":\"Which router should I use?\",\"options\":[{\"label\":\"Add router\",\"description\":\"Install and wire it\"}],\"multiple\":false}]}"}
```

Answered with `answers`, one string list per question, in order:

```bash
curl -s localhost:4173/question/q1 -H 'authorization: Bearer <token>' \
  -H 'content-type: application/json' \
  -d '{"answers":[["Add router"]]}'
```

```json
{"ok":true}
```

Or dismissed, with an optional message the model reads instead of an answer:

```bash
curl -s localhost:4173/question/q1 -H 'authorization: Bearer <token>' \
  -H 'content-type: application/json' \
  -d '{"dismiss":true,"message":"Use the file router instead"}'
```

```json
{"ok":true}
```

## Steering a running turn

`delivery: "steer"` (or `"steer": true`) on either prompt route stores the text
as a pending steer in the session inbox. It is not injected into a model
stream and no second turn starts. The running turn promotes pending steers into
`steer` events at its next step boundary, before the next model request, and
the inbox emits a delivered event with the new event id. A `steer` event is
replayed as a user message on the next request, so the model reads it in the
same turn with no new user prompt.

| Request | Reply |
| --- | --- |
| `{"text":"also check the tests","delivery":"steer"}` on a busy session | `200 {"session_id":"s_…","steered":true,"pending":true,"prompt_id":"qi_…"}` |
| the same, but the turn ended first | `202 {"session_id":"s_…","model":"…","status":"running","steered":false}`: it starts a turn of its own |
| `{"text":"…"}` with no `delivery` or `steer` on a busy session | `202 {"session_id":"s_…","queued":true,"prompt_id":"qi_…"}` |
| `PATCH .../inbox/{prompt_id}` `{"delivery":"steer"}` while busy | `200 {session_id, prompt_id, delivery:"steer", pending:true}` |
| the same while idle | `202` (or `200` for a steered reply) with the prompt reply: the row is taken and a turn starts |
| `PATCH .../inbox/{prompt_id}` `{"delivery":"queue"}` | `200 {session_id, prompt_id, delivery:"queue", pending:false}` |

The web client draws a pending steer at the end of the timeline, muted and
marked Pending, until the `inbox` delivered event arrives. That event turns it
into a visible `steer` message and removes the pending row. A queued prompt sits
in the queue strip above the composer with Steer, Edit and Remove actions.

```sh
curl -s -X POST -H "Authorization: Bearer $TOKEN" -H "content-type: application/json" \
  -d '{"text":"also check the tests","delivery":"steer"}' \
  "http://127.0.0.1:4173/v1/sessions/$SID/prompts"
# {"session_id":"s_…","steered":true,"pending":true,"prompt_id":"qi_…"}
```

## Catalogs

| Method | Path | Response |
| --- | --- | --- |
| GET | `/v1/models` | `{current, effort, fast, models:[{id,name,provider,provider_name,connected,efforts,fast}]}`. `efforts` is `[]` when the model does not reason, `null` when it accepts any level, else the list of levels. |
| GET | `/v1/agents` | `{agents:[{name,description,model,effort,mode,spawn,background,worktree,context}]}` |
| GET | `/v1/skills` | `{skills:[{name,description,dir,path}]}` |
| GET | `/v1/commands` | `{commands:[{name,description,argument_hint,source}]}` |

### Choosing the agent for a prompt

`POST /v1/sessions/{id}/prompts` (and the legacy `/session/{id}/prompt`) accept
`"agent": "<name>"`. The profile defines the turn's identity: its body replaces
the generic "you are a coding agent" system prompt, the way an agent's `system`
replaces the base prompt in OpenCode. Its permission mode becomes the scope's
ceiling, its tool list becomes the allowlist, and its model and effort fill in
what the request left unset. Project instructions, skills and the environment
block are still added. An unknown name answers `400 unknown agent "<name>"`.
`GET /v1/agents` and the legacy `GET /agents` list the profiles.

Verified: asking "which agent are you running as?" with `agent: "clicky"` made
the turn answer "CLICKY FRONTEND ENGINEER ... I implement frontend work in the
clicky-frontend-nextjs repo using its existing patterns", with `explore` it
answered "I search and read the codebase; I never modify files", and with no
agent the reply stayed "I am oi, the coding agent".

Verified end to end: prompting with `agent: "explore"` made the model report
"This session is in explore mode, which allows only searching and reading", the
write tool was unavailable and the file was not created. The web UI's composer
picker was driven the same way and refused the write it was asked to perform.

## Files

`?cwd=` on any of these scopes the call to that directory. Without it, or when
`cwd` is not an absolute path, the daemon's own directory is the root. A path
that resolves outside the root is refused with `403` and code `forbidden`.
`read`, `write` and `watch` require `path` and answer `400` with code
`bad_request` without it. `find` requires `query`. A path that names a file
instead of a directory answers `400` with code `not_a_directory`.

| Method | Path | Request | Response |
| --- | --- | --- | --- |
| GET | `/v1/fs/list` | `?path=&cwd=&files=1` | `{path,parent,home,sep,dirs[],files[]}`. `files` is populated only with `files=1`. At most 5000 entries. |
| GET | `/v1/fs/find` | `?query=&limit=&timeout_ms=&cwd=` | `{matches:[{path,line,text}]}`. `query` is required (`400`). `limit` defaults to 100 and is clamped to 1..200. `timeout_ms` defaults to 5000 and is clamped to 1..30000. |
| GET | `/v1/fs/read` | `?path=&after=` or `Range: bytes=a-b` | bytes. `Content-Type` comes from the file extension. `ETag`, `Last-Modified`, `Accept-Ranges: bytes`, `Cache-Control: private, no-cache` and `X-Content-Type-Options: nosniff` are set. `If-None-Match` or `If-Modified-Since` answers `304` with no body when the file is unchanged. Sensitive files answer `403`. `after` is a byte offset. At most 8 MiB per request. `206` with `Content-Range` when `after` is above 0 or a Range header supplied an end. Suffix ranges are ignored. |
| POST | `/v1/fs/write` | `?path=`, body is the content | `{path,bytes}`. The path must name a file, not a directory. |
| GET | `/v1/fs/watch` | `?path=&cwd=` | Server-Sent Events. See [Watch a file](#watch-a-file). |

## Version control

All of these take `?cwd=`.

| Method | Path | Request | Response |
| --- | --- | --- | --- |
| GET | `/v1/vcs/status` | — | `{cwd,branch,clean,ahead,behind,files:[{path,status}]}`. `status` is the two-letter porcelain code or `??`. |
| GET | `/v1/vcs/diff` | `?mode=working\|staged\|branch&base=&context=` | unified patch, `text/x-patch; charset=utf-8`. `context` defaults to 3 and is clamped to 0..10. |
| GET | `/v1/vcs/branches` | — | `{current,branches:[{name,upstream,ahead,behind}]}` |
| POST | `/v1/vcs/init` | — | `{ok:true}`. Already a repository: `409` with code `already_a_repo`. |

Outside a repository: `400` with code `not_a_repo`. `git` missing: `500` with
code `git_missing`. Branch mode with no base and no upstream: `409` with code
`no_base`. Output over the cap: `413` with code `too_large`.

`GET /v1/branch?path=` returns `{branch}` for the repository that contains
`path`, or `404`. `path` is absolute or starts with `~`. When it is absent or
not absolute, the daemon's working directory is used. The legacy surface has
the same route as `GET /branch?path=`, which the web UI uses for its header
with the legacy credentials.

## Worktrees

| Method | Path | Request | Response |
| --- | --- | --- | --- |
| GET | `/v1/worktrees` | `?cwd=` | `{repo, worktrees:[{path,branch,head,detached}]}` |
| POST | `/v1/worktrees` | `?cwd=`, `{path, branch, create_branch}` | `201 {repo, worktrees:[entry]}`: the same shape as the list with the new entry. `path` must be absolute and must not exist. `create_branch: true` runs `git worktree add -b <branch> <path>`, else `git worktree add <path> -- <branch>`. Missing `path` or `branch`: `400`. |
| DELETE | `/v1/worktrees` | `?cwd=`, `{path, force}` | `{ok:true}`. `force: true` discards a modified checkout. Missing `path`: `400`. |

The repository directory comes from `?cwd=`. Not a repository: `400` with code
`not_a_repo`.

## Shell

Commands run through the platform shell (`cmd.exe /c` or `/bin/sh -c`) in
`?cwd=`, with combined output written to `<data>/shell/<id>.log`. The daemon
keeps at most 64 jobs. Starting a new one evicts the oldest.

| Method | Path | Request | Response |
| --- | --- | --- | --- |
| POST | `/v1/shell` | `?cwd=`, `{command}` | `201 {shell_id, pid, path}`. Missing `command`: `400`. |
| GET | `/v1/shell` | — | `{shells:[{shell_id,pid,status,exit,command}]}` |
| GET | `/v1/shell/{id}` | — | `{shell_id,pid,status:"running"\|"exited"\|"unknown",exit,path}`. Unknown id: `404`. |
| GET | `/v1/shell/{id}/output` | `?after=0&max=65536` | `{after,next,eof,data}`. `max` defaults to 65536 and is clamped to 1..1 MiB. `data` is a string. `next` is the byte offset to continue from. |
| DELETE | `/v1/shell/{id}` | — | `{ok:true}`. Unknown id: `404`. |

## Watch a file

`GET /v1/fs/watch?path=&cwd=` is Server-Sent Events. The first frame is
`data: {"type":"watch.ready","path":"<resolved path>"}`. After that the stream
sends `data: {"type":"fs.changed","path":…,"at_ns":…,"size":…,"exists":…}`
when the file's mtime or size changes, with `:hb` every 15 s. The stream polls
about once per second. A path outside the workspace root answers `403`. A
missing `path` answers `400`.

## Permission rules

Saved rules refine the permission mode. A rule is `tool` or `tool(spec)`. See
the table below for the shapes.

| Method | Path | Request | Response |
| --- | --- | --- | --- |
| GET | `/v1/permissions/rules` | — | `{rules:[{effect, rule, tool, trusted, spec}]}`. `spec` is a string or `null`. |
| POST | `/v1/permissions/rules` | `{effect, rule, scope?, cwd?}` | `201 {effect, rule, scope, saved_to}`. `rule` is the live rule text. `scope` is `user` or `project`. |
| DELETE | `/v1/permissions/rules` | `{effect, rule, scope?, cwd?}` | `{removed:true, live, saved_to}`. `404 {"error":"no such rule"}` when neither the live set nor the file held it. |

`effect` is `allow`, `ask` or `deny`. `scope` is `user` or `project`. With no
scope, a `cwd` makes it a project rule and no `cwd` makes it a user rule. A
project rule needs an absolute `cwd` (a directory), and its path patterns are
stored relative and resolved against it, so the rule survives a moved checkout.
A user rule goes to `config.json`, a project rule to that directory's entry in
`projects.json`. Bad input answers `400 {"error":"…"}` with the reason. A file
write failure after the live rule was applied answers `500` and includes
`"applied":true`.

A new rule applies to the next tool call, and the next daemon start loads it
from the file. No restart is needed: the set the kernel consults is edited in
place. Duplicate adds change nothing and answer `201`. Deny beats ask beats
allow beats the mode, and no rule loosens read-only mode.

Verified end to end: with `deny bash(echo *)` saved, a turn's bash call returned
`permission denied: denied by permission rule bash(echo *)`. After `DELETE` the
same session ran the command and got `hi-deny-test`, exit 0. A rule added over
HTTP was listed again after a daemon restart.

## Unversioned routes (the web UI's surface)

These predate `/v1` and still work. They accept `Authorization: Bearer` with
the raw server secret or a paired session token, `?token=<raw server secret>`
(query only matches the raw token, not a session token), or the
`oi_session_<port>` (or `oi_session`) session cookie. They do not accept HTTP
Basic. They answer legacy errors `{"error":"…"}`. The page itself is served
without a credential.

| Method | Path | Notes |
| --- | --- | --- |
| GET | `/` , `/index.html`, `/s/{id}` | the single-page app (only with `--web`) |
| GET | `/health` | `{ok,name,version,token}`. No auth. |
| GET | `/openapi.json` | the original OpenAPI 3.1 document |
| GET | `/events` | SSE; `?session=` filters. Frames are `event: <kind>` plus `data: <Update>`. A `: keepalive` comment every 15 s. |
| GET/POST | `/session` | list and create. `GET` takes `?cwd=&limit=`, default 100, clamped 1..2000, and returns `{sessions:[{id,title,cwd,head,events,created_ns,updated_ns,running}]}`. `POST {cwd?}` answers `201 {id}`. |
| GET/PATCH/DELETE | `/session/{id}` | show, rename (`{title}`) and delete (`{deleted:n}`) |
| GET | `/session/{id}` | full branch: `{id,title,cwd,head,running,path:[{id,kind,ts_ns,tokens_in,tokens_out,tainted,payload}]}`. This full branch has no `/v1` version. |
| GET | `/session/{id}/tree` | the event tree as text |
| POST | `/session/{id}/prompt` | start a turn with `{text,model,effort,fast,agent,wait,delivery,steer,id,images,files}`. Same body shapes as `/v1/.../prompts`. A `wait:true` turn ends with `200` on this route. |
| POST | `/session/{id}/cancel` | cancel the running turn. `202 {ok:true}` or `409`. |
| POST | `/session/{id}/rewind` | `{event_id,files,force}`: move the head and restore files. `event_id` is required (`400`). Answers `{session_id,head,restored,conflicts,failed}`. No `/v1` version. |
| POST | `/session/{id}/fork` | `{event_id?,title?}`: copy the history into a new session; `201 {id}` |
| POST | `/session/{id}/move` | `{cwd}`: repoint the session and its children; `{moved}` |
| GET | `/session/{id}/children` | sub-agent sessions |
| GET | `/session/{id}/jobs` | background shells still running |
| GET | `/session/{id}/checkpoint` | export |
| POST | `/checkpoint` | import a checkpoint document; `201 {id}` or `400`. No `/v1` version. |
| GET/POST/DELETE | `/project` | list, add, remove project directories. `GET` answers `{default,home,projects:[{path,name,sessions,last_ns}]}`. `POST {path}` answers `201 {path}`. `DELETE {path}` answers `{path}`. No `/v1` version. |
| GET | `/fs` | list a directory (`?path=&files=1`) |
| POST | `/upload` | save an attachment (`?name=`), at most 32 MB. Answers `201 {path,name,size}`. No `/v1` version. |
| GET | `/models`, `/commands`, `/agents` | catalogs |
| GET | `/branch` | `?path=`, returns `{branch}` or `404` |
| GET | `/permission` | open approvals: `{permissions:[Update]}` |
| POST | `/permission/{id}` | answer one: `{decision:"allow"\|"always"\|"reject"}`. `{ok:true}`, `400` or `404`. |
| GET | `/question` | open questions: `{questions:[Update]}` |
| POST | `/question/{id}` | answer or dismiss one: `{answers?,dismiss?,message?}`. `{ok:true}`, `400` or `404`. |
| GET/PATCH/DELETE | `/session/{id}/inbox` | list, change delivery and remove pending prompts |
| PATCH/DELETE | `/session/{id}/inbox/{prompt_id}` | change delivery or remove one pending prompt |

## Not implemented

PTY and terminal attach, and MCP management over HTTP.
