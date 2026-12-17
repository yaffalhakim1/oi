# oi HTTP API reference

Every route the daemon answers, what it takes, and what it returns. Two
surfaces exist and both are supported:

- **`/v1`**: the versioned API for your own clients. Authenticated.
- **the unversioned routes**: what the bundled web UI uses, kept as they are.
  They are listed at the end so nothing is a mystery, but new clients should use
  `/v1`.

Source of truth is `src/serve.zig` (`fn route`, `fn routeApi`); the endpoint
tables below were generated from it.

## Conventions

- **Base**: `http://127.0.0.1:4173` by default, or the public tunnel URL.
- **Content type**: `application/json` unless a row says otherwise.
- **Auth**: one of
  - `Authorization: Basic base64("oi:" + secret)` (secret in `<data>/secret`),
  - `Authorization: Bearer <secret>` or a paired session token,
  - `?auth_token=<base64("oi:"+token)>` for clients that cannot set headers,
  - the `oi_session_<port>` cookie a browser gets from pairing.
- **Errors**: `{"error":{"code":"…","message":"…"}}` with codes
  `bad_request`, `unauthorized`, `forbidden`, `not_found`, `conflict`,
  `too_large`, `unsupported`, `internal`. The unversioned routes use
  `{"error":"…"}` instead.
- **Timestamps**: integers, nanoseconds since the epoch, named `*_ns`.
- **Limits**: JSON bodies 32 MB, uploads 32 MB, a file read 8 MiB per request,
  a shell log 64 MiB.

## Service

| Method | Path | Request | Response |
| --- | --- | --- | --- |
| GET | `/v1/health` | — | `{ok, name, version, token}`. No auth. |
| GET | `/v1/info` | — | `{name, version, pid, port, urls[], capabilities[], tunnel}` |
| POST | `/v1/pair` | `Authorization: Bearer <server secret>` | `{code, expires_in, name, urls[], links[]}`. Needs the server secret, not a paired device token. `links` holds one `{url, code, kind}` per printable link: `kind` is `local` for the loopback address and `remote` for every other. Each `links[].code` is bound to the host of its link. Every code lives for 300 s and accepts at most 8 redemptions; a browser that already holds a valid session cookie is redirected without spending one. The top-level `code` and `urls` keep the old shape with one unbound code for the QR payload and older clients. |
| GET | `/auth/connect/{code}` | — | JSON client: `{token}`. Browser: `302 /` plus the HttpOnly session cookie, or `302 /` without a new cookie when the request already has a live session cookie. Used up or expired: `401`. |
| POST | `/auth/session` | `{token}` or Bearer | Exchanges the raw server token for an HttpOnly session cookie (`200 {ok:true}`). Invalid token: `401`. |

## Sessions

| Method | Path | Request | Response |
| --- | --- | --- | --- |
| GET | `/v1/sessions` | `?cwd=&limit=` | `{sessions:[{id,title,cwd,head,events,created_ns,busy}], next_cursor}` |
| POST | `/v1/sessions` | `{cwd}` | `201 {id}` |
| GET | `/v1/sessions/{id}` | — | `{id,title,cwd,head,busy}` |
| PATCH | `/v1/sessions/{id}` | `{title}` | `{ok:true}`; `400` on an empty title, `404` unknown |
| DELETE | `/v1/sessions/{id}` | — | `{deleted:n}`; children and their events go too |
| GET | `/v1/sessions/{id}/messages` | `?after_seq=&limit=` | `{messages:[{id,seq,role,created_ns,usage?,model?,parts[]}]}` |
| GET | `/v1/sessions/{id}/children` | — | `{children:[{id,agent,title,state,events,spawn_event}]}` |
| GET | `/v1/sessions/{id}/jobs` | — | `{jobs:[{id,kind,status,summary,started_ns}]}`: background shells still running for the session and its sub-agents |
| POST | `/v1/sessions/{id}/fork` | `{event_id?, title?}` | `201 {id, session_id, parent_session, head}` |
| POST | `/v1/sessions/{id}/move` | `{cwd}` | `{moved:n, cwd}` |
| GET | `/v1/sessions/{id}/checkpoint` | — | portable checkpoint document |

Part types are `text`, `reasoning`, `tool` (with `call_id`, `name`, `state`,
`input`, `output`), `image`, `file`. A failed turn also lands as a `system`
message so a client never sees silence.

A fork copies the history from the root to `event_id` (default: the current
head) into a new root session, with fresh event ids. It is a copy, not a shared
prefix: deleting or rewinding one does not touch the other, and appending to the
fork leaves the source alone. A `keep_from` inside a copied compaction is
remapped into the copy. An `event_id` outside the session answers `404`.

Move repoints a session and the children that shared its working directory to
`cwd`; children already elsewhere (a worktree checkout) keep theirs. `cwd` must
exist and be absolute (`~` expands to the home directory). A missing directory
is `400`, an unknown session is `404`, and a session with a turn running is
`409`.

## Turns

| Method | Path | Request | Response |
| --- | --- | --- | --- |
| POST | `/v1/sessions/{id}/prompts` | `{text, model?, effort?, fast?, wait?, delivery?, steer?, images[], files[]}` | `202 {session_id, model, status}` when idle; while busy: `200 {steered:true, pending:true, prompt_id}` for a steer or `202 {queued:true, prompt_id}` for a queue prompt; `400` for invalid input; `409` with `wait:true` |
| POST | `/v1/sessions/{id}/interrupt` | — | `202 {ok:true}`; `409` when nothing runs |
| POST | `/v1/sessions/{id}/compact` | `{focus?}` | `202 {session_id, status:"compacting"}`; `409` when busy or when the session has nothing to compact |

While a turn runs, `delivery` picks where the prompt waits. `steer` stores a
pending steer in the inbox; the running turn promotes it into a `steer` event
at its next step boundary. `queue` waits for the turn to end and then starts
one queued prompt per turn. The older boolean `steer: true` means
`delivery: "steer"`. See [Steering a running turn](#steering-a-running-turn).

## Realtime

| Method | Path | Request | Response |
| --- | --- | --- | --- |
| GET | `/v1/events` | `?session=&after=&types=` | Server-Sent Events |

Frames are `data: <json>` with a blank line, a `:hb` comment every 15 s, and
`stream.ready` first:

```json
{"type":"stream.ready","stream_id":"…","cursor":"<event id>"}
{"id":"evt_…","seq":3,"type":"message.created","session_id":"s_…","at_ns":0,"data":{…}}
{"type":"part.delta","session_id":"s_…","at_ns":0,"ephemeral":true,"data":{"part":"text","text":"…"}}
```

`after=<event id>` replays the durable log past that point, then follows live;
after each turn the durable `message.created` rows are sent, so a reconnect ends
with the full text. `types=` filters by event type. `session=` narrows to one
session and its sub-agents.

Event types: `session.created`, `session.updated`, `message.created`,
`part.delta`, `tool.started`, `tool.completed`, `session.busy`, `compaction.completed`,
`subagent.activity`, `notice`, `error`, `inbox.updated`.

## Paired devices

Pairing records the token it issues with a device name (the first product in the
User-Agent). List them to see what is connected, and revoke one without rotating
the server secret.

| Method | Path | Request | Response |
| --- | --- | --- | --- |
| GET | `/v1/tokens` | — | `{tokens:[{id,name,created_ns,revoked_ns}]}`; `revoked_ns` is 0 while the token works |
| DELETE | `/v1/tokens/{id}` | — | `{ok:true}`; `404` for an unknown or already revoked id |

The secret itself is not in this list and cannot be revoked here. A revoked
token fails on every form it can be presented in: Bearer, Basic, `auth_token`
and the browser cookie.

## Approvals and questions

| Method | Path | Request | Response |
| --- | --- | --- | --- |
| GET | `/v1/permissions` | — | `{permissions:[{id,session_id,tool,command,summary,diff,rules}]}` |
| POST | `/v1/permissions/{id}/reply` | `{decision:"allow"\|"always"\|"reject"}` | `{ok:true}`; `404` when it was answered, expired or cancelled |
| GET | `/v1/questions` | — | `{questions:[Update]}`: the data of each `question` notice, including `raw` (`{question_id, questions}`) |
| POST | `/v1/questions/{id}/reply` | `{answers?, dismiss?, message?}` | `{ok:true}`; `400` without `answers` or `dismiss`; `404` when it was answered, expired or cancelled |

A question request carries `questions`: one entry per question, each
`{header, question, options:[{label, description}], multiple}`. `answers` is one
string list per question, in the same order; an empty list means the user did
not answer. `dismiss: true` cancels the questions: with `message`, the message
is model-facing feedback and the turn continues; without it, the step ends.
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

The /events notice for a question carries the whole call in `raw`:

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

## Catalogs

| Method | Path | Response |
| --- | --- | --- |
| GET | `/v1/models` | `{current, effort, fast, models:[{id,name,provider,provider_name,connected,efforts,fast}]}` |
| GET | `/v1/agents` | `{agents:[{name,description,model,effort,mode,spawn,background,worktree,context}]}` |
| GET | `/v1/skills` | `{skills:[{name,description,dir,path}]}` |
| GET | `/v1/commands` | `{commands:[{name,description,argument_hint,source}]}` |

## Files

`?cwd=` on any of these scopes the call to that directory; without it the
daemon's own directory is the root. A path that resolves outside the root is
refused with `403`.

| Method | Path | Request | Response |
| --- | --- | --- | --- |
| GET | `/v1/fs/list` | `?path=&files=1` | `{path,parent,home,sep,dirs[],files[]}` |
| GET | `/v1/fs/find` | `?query=&limit=&timeout_ms=` | `{matches:[{path,line,text}]}` |
| GET | `/v1/fs/read` | `?path=&after=` or `Range: bytes=a-b` | bytes; `206` with `Content-Range` for a range |
| POST | `/v1/fs/write` | `?path=`, body is the content | `{path,bytes}` |
| GET | `/v1/fs/watch` | `?path=&cwd=` | Server-Sent Events; see [Watching a file](#watch-a-file) |


## Version control

All take `?cwd=`.

| Method | Path | Request | Response |
| --- | --- | --- | --- |
| GET | `/v1/vcs/status` | — | `{cwd,branch,clean,ahead,behind,files:[{path,status}]}` |
| GET | `/v1/vcs/diff` | `?mode=working\|staged\|branch&base=&context=` | unified patch, `text/x-patch` |
| GET | `/v1/vcs/branches` | — | `{current,branches:[{name,upstream,ahead,behind}]}` |
| POST | `/v1/vcs/init` | — | `{ok:true}`; `409` when it is already a repository |

## Worktrees

| Method | Path | Request | Response |
| --- | --- | --- | --- |
| GET | `/v1/worktrees` | `?cwd=` | `{repo, worktrees:[{path,branch,head,detached}]}` |
| POST | `/v1/worktrees` | `?cwd=`, `{path, branch, create_branch}` | `201` with the new entry |
| DELETE | `/v1/worktrees` | `?cwd=`, `{path, force}` | `{ok:true}` |

## Shell

Commands run through the platform shell (`cmd.exe /c` or `/bin/sh -c`) in
`?cwd=`, with combined output written to `<data>/shell/<id>.log`.

| Method | Path | Request | Response |
| --- | --- | --- | --- |
| POST | `/v1/shell` | `?cwd=`, `{command}` | `201 {shell_id,pid,path}` |
| GET | `/v1/shell` | — | `{shells:[{shell_id,pid,status,exit,command}]}` |
| GET | `/v1/shell/{id}` | — | `{shell_id,pid,status:"running"\|"exited"\|"unknown",exit,path}` |
| GET | `/v1/shell/{id}/output` | `?after=0&max=65536` | `{after,next,eof,data}`; `next` is the byte offset to continue from |
| DELETE | `/v1/shell/{id}` | — | `{ok:true}` |

## Unversioned routes (the web UI's surface)

These predate `/v1` and still work. They authenticate with the same bearer
token, and the page itself is served without one.

| Method | Path | Notes |
| --- | --- | --- |
| GET | `/` , `/index.html`, `/s/{id}` | the single-page app (only with `--web`) |
| GET | `/health` | `{ok,name,version,token}` |
| GET | `/openapi.json` | the original OpenAPI 3.1 document |
| GET | `/events` | SSE; `?session=` filters; frames are `event:` + `data:` |
| GET/POST | `/session`, `/session/{id}` | list, create, show with its event path |
| GET | `/session/{id}/tree` | the event tree as text |
| POST | `/session/{id}/prompt` | start a turn; `{text,model,effort,fast,wait,steer,images,files}` |
| POST | `/session/{id}/cancel` | cancel the running turn |
| POST | `/session/{id}/rewind` | `{event_id,files,force}`: move the head and restore files |
| POST | `/session/{id}/fork` | `{event_id?,title?}`: copy the history into a new session; `201 {id}` |
| POST | `/session/{id}/move` | `{cwd}`: repoint the session and its children; `{moved}` |
| GET | `/session/{id}/children` | sub-agent sessions |
| GET | `/session/{id}/checkpoint` | export |
| POST | `/checkpoint` | import |
| GET/POST/DELETE | `/project` | list, add, remove project directories |
| GET | `/fs` | list a directory (`?path=&files=1`) |
| POST | `/upload` | save an attachment (`?name=`), at most 32 MB |
| GET | `/models`, `/commands` | catalogs |
| GET | `/permission` | open approvals |
| POST | `/permission/{id}` | answer one |
| GET | `/question` | open questions |
| POST | `/question/{id}` | answer or dismiss one |

## Prompt inbox (server-side queue)

Sending to a busy session queues the prompt instead of refusing it.

| Method | Path | Request | Response |
| --- | --- | --- | --- |
| POST | `/v1/sessions/{id}/prompts` | as above, plus `wait` | when a turn runs: `202 {session_id, queued:true, prompt_id}` for queue delivery, or `200 {session_id, steered:true, pending:true, prompt_id}` for steer delivery; `409` only with `"wait":true` |
| GET | `/v1/sessions/{id}/inbox` | — | `{inbox:[{prompt_id, text, model, effort, delivery}]}` |
| PATCH | `/v1/sessions/{id}/inbox/{prompt_id}` | `{delivery:"steer" | "queue"}` | changes the delivery mode. `steer` while busy answers `200 {session_id, prompt_id, delivery:"steer", pending:true}`; `steer` while idle wakes a turn and answers `202` with the prompt reply; `queue` answers `200`; `404` when the row already started |
| DELETE | `/v1/sessions/{id}/inbox/{prompt_id}` | — | `{ok:true}`; `404` when it already started |

The prompt body may carry `delivery: "steer" | "queue"` and an `id`. The id
makes a retried request idempotent while the row is still pending: the inbox
keeps one row per client id. The older boolean `steer` still works.

The web client uses the legacy-token mirrors `GET /session/{id}/inbox`,
`PATCH /session/{id}/inbox/{prompt_id}` and
`DELETE /session/{id}/inbox/{prompt_id}`. They answer the same JSON and take
the `serve.json` token, like the other `/session` routes.

The inbox is a SQLite row, so a pending prompt survives a daemon restart. On
start the daemon starts one turn per session with pending rows. It is listed
until the turn promotes a steer, a turn end takes one queued prompt, a client
changes its delivery, or a client deletes it.

One queued prompt starts at each normal turn end. A user stop resumes pending
steers only; queued prompts stay parked until a client steers one. Every inbox
change emits an `inbox` event on `/events` and `inbox.updated` on `/v1/events`.

Verified: a busy steer answered `200` with `pending:true` and showed in the
inbox as `delivery:"steer"`; the next step promoted it to a `steer` event. A
queued row was flipped `queue -> steer -> queue -> steer` with `PATCH`; it ran
at the next boundary. A normal turn end started one queued prompt. After a stop
the queue stayed parked, and `PATCH {delivery:"steer"}` woke it.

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
| the same while idle | `202` with the prompt reply: the row is taken and a turn starts |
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

## Watch a file

`GET /v1/fs/watch?path=&cwd=` is Server-Sent Events: `watch.ready` first, then
`{"type":"fs.changed","path":…,"at_ns":…,"size":…,"exists":…}` when the file's
mtime or size changes, with `:hb` every 15 s. A path outside the workspace root
answers `403`.

## Permission rules

Saved rules refine the permission mode. A rule is `tool` or `tool(spec)`; see
the table below for the shapes.

| Method | Path | Request | Response |
| --- | --- | --- | --- |
| GET | `/v1/permissions/rules` | — | `{rules:[{effect, rule, tool, spec, trusted}]}` |
| POST | `/v1/permissions/rules` | `{effect, rule, scope?, cwd?}` | `201 {effect, rule, scope, saved_to}`; `400` on a bad request |
| DELETE | `/v1/permissions/rules` | `{effect, rule, scope?, cwd?}` | `{removed, live, saved_to}`; `404` when neither the set nor the file held it |

`effect` is `allow`, `ask` or `deny`. `scope` is `user` or `project`; with no
scope, a `cwd` makes it a project rule and no `cwd` makes it a user rule. A
project rule needs an absolute `cwd` (a directory), and its path patterns are
stored relative and resolved against it, so the rule survives a moved checkout.
A user rule goes to `config.json`, a project rule to that directory's entry in
`projects.json`.

A new rule applies to the next tool call, and the next daemon start loads it
from the file. No restart is needed: the set the kernel consults is edited in
place. Duplicate adds change nothing and answer `201`. Deny beats ask beats
allow beats the mode, and no rule loosens read-only mode.

Verified end to end: with `deny bash(echo *)` saved, a turn's bash call returned
`permission denied: denied by permission rule bash(echo *)`; after `DELETE` the
same session ran the command and got `hi-deny-test`, exit 0. A rule added over
HTTP was listed again after a daemon restart.

## Not implemented

PTY and terminal attach, and MCP management over HTTP.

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
