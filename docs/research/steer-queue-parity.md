# Steer and queue: opencode and oi

Research done on 2026-12-15. opencode was read from a shallow clone of
`sst/opencode` main (two clones: `e90882f2` for the server, `158d88c` for the
clients). oi was read from this repository at `886fc2b`. No code changed.

## opencode

### The server owns one inbox per session

Pending input is a row in the SQLite table `session_inbox`
(`packages/core/src/session/sql.ts:132-147`). Each row has a `delivery` field
with two values, `steer` and `queue` (`packages/schema/src/session-inbox.ts:11-14`).
The default is `steer` in the schema, the prompt path and the core
(`session.ts:181`, `prompt.ts:52`).

A prompt that arrives mid-turn is stored, never injected into a model stream.
The turn loop looks at the inbox only at a step boundary, before the next model
call (`packages/core/src/session/runner/index.ts:42-45`). Promotion deletes the
inbox row and inserts a real message row in one transaction, and publishes
`session.inbox.delivered` (`inbox.ts:377-389`).

The planner decides what is reachable (`inbox.ts:522-535`):

- `steer` items are promoted before the next model call of the running turn,
  all reachable steers at once.
- `queue` items are promoted only at the idle boundary, exactly one per turn.

Admission is idempotent by message id (`session.ts:169-209`,
`inbox.ts:193-226`). A prompt returns to the client as soon as the row is
committed; the work happens later, so a disconnect cannot lose it.

The queue survives a server restart. `wake_on_restart` marks rows that should
resume work (`inbox.ts:35-47`). In-flight ownership is the only in-memory
state: a `Map<sessionID, Execution>` in the coordinator
(`run-coordinator.ts:74`). There is no owner field on a prompt and no
per-client state.

### Wire protocol

- `POST /api/session/:id/prompt` with `{id?, text, files?, delivery?, resume?}`.
  Returns `{data: SessionInbox.User}` (`protocol/src/groups/session.ts:383-414`).
- `GET /api/session/:id/inbox` lists pending items (`session.ts:664-676`).
- `DELETE .../inbox/:inboxID` cancels one (`session.ts:678-688`).
- `PATCH .../inbox/:inboxID` with `{delivery}` flips steer and queue
  (`session.ts:691-702`).
- `POST .../interrupt?resume=true|false` stops the turn (`session.ts:802-822`).
- `GET /api/event` is the SSE stream (`protocol/src/groups/event.ts:69`).

Events: `session.inbox.enqueued`, `delivered`, `cancelled`,
`delivery.changed`, `session.execution.*`, `session.status`
(`packages/schema/src/session-event.ts:213-273`,
`session-status-event.ts:34-52`).

Abort with `resume=true` re-reads the inbox and resumes only steers and
controls. Queued prompts stay parked (`execution.ts:200-217`). A prompt whose
execution ended without delivery becomes `stranded` in the client.

### Clients

The TUI is TypeScript on SolidJS and OpenTUI. Return steers
(`keybind.ts:214`, `prompt/index.tsx:1265`). Leader+Return queues, with leader
`ctrl+x` (`keybind.ts:34,202`). Escape twice interrupts, the first Escape arms a
five second window (`prompt/index.tsx:597-620`). Queued rows come from the
server inbox, not from a local list (`routes/session/index.tsx:253-260`). A dock
shows `N queued` and opens a manager: Enter steers the row, Ctrl+D deletes,
Ctrl+U takes it back into the composer (`index.tsx:888-941`,
`index.tsx:1705-1710`). A pending steer is drawn with a pending border and a
menu with "Move to queue" and "Delete" (`index.tsx:2772-2825`).

The browser UI is the Rust Rune app compiled to WASM
(`packages/desktop/apps/web/src/lib.rs`). Mod+Enter queues, Enter steers by
default, Alt+Enter queues at the front, Ctrl+Enter steers in place
(`crates/opencode-ui/src/keymap/mod.rs:272-274`). A tray above the composer
holds queued prompts, supports drag to reorder, edit in the composer and
rewrite chains (`features/inbox/src/queue/view/mod.rs:182`,
`features/inbox/src/lib.rs:3-4`). The busy Enter key follows a setting, and an
empty composer steers the first queued row on the alternate key
(`composer/touch.rs:77-78`, `session/inbox/send.rs:13-16`).

Both clients keep a local mirror and reconcile it with the server: optimistic
admission with a client-minted id (`client/src/solid/data.ts:2066-2075`),
inbox events applied in order (`data.ts:1064-1091`), and a full refetch when
the stream reconnects (`routes/session/rows.ts:126-138`).

### Flow

```mermaid
sequenceDiagram
  participant U as User
  participant C as Client
  participant S as Server
  participant DB as SQLite
  participant L as Turn loop
  U->>C: types while busy, presses Enter
  C->>C: optimistic row, muted Pending
  C->>S: POST prompt {delivery: steer}
  S->>DB: insert inbox row (steer)
  S-->>C: 200, enqueued event
  L->>DB: step boundary, promote steer
  L-->>S: message row, delivered event
  S-->>C: transcript row, Pending clears
```

```mermaid
sequenceDiagram
  participant U as User
  participant C as Client
  participant S as Server
  participant DB as SQLite
  participant L as Turn loop
  U->>C: presses leader+Enter
  C->>S: POST prompt {delivery: queue}
  S->>DB: insert inbox row (queue)
  S-->>C: enqueued event, row in tray
  L->>DB: turn ends, promote exactly one queue row
  S-->>C: delivered event, row enters transcript
  U->>C: Enter on the row steers it early
  C->>S: PATCH delivery steer
```

## oi

### Steer is a flag, queue is a body

`POST /v1/sessions/:id/prompt` carries `steer: true` (`src/serve.zig:666-668`).
The server calls `Kernel.steer`, which adds the text to the turn that is
running (`src/serve.zig:582-590`). The reply says `steered: true`, or
`steered: false` and `queued: true` when the turn ended first
(`src/serve.zig:592-599`).

Without the flag, a prompt for a running session is stored in an in-memory map
keyed by session (`src/serve.zig:99-100`). The stored body is the client JSON,
replayed through `exec` when the turn ends (`src/serve.zig:140-156`). One
queued prompt starts per turn end, from the kernel sink, including after a
stop (`src/serve.zig:157-187`). `DELETE /v1/sessions/:id/inbox/:qid` removes
one (`src/serve.zig:189-205`). `GET /v1/sessions/:id/inbox` lists them
(`src/serve.zig:2228-2240`).

Steer is not an inbox row. It is not stored, it is not listed, and it has no
delivery field. A queued prompt cannot be flipped to a steer without taking it
back.

### Clients

The web composer sends a steer on Enter while a turn runs and queues on
Ctrl+Enter (`web/src/components/composer.tsx:130-150`). A steered item is
inserted locally as a user item with `steer: true, pending: true`
(`web/src/state.ts:675-683`). The Pending mark clears when the server echo
arrives (`web/src/state.ts:468-490`). The queue list is read with
`refreshInbox`, on turn start and turn end (`web/src/state.ts:469,494`). Queued
rows offer Send, Edit and Remove (`web/src/components/composer.tsx:170-190`).

The TUI sends a steer on Enter and queues on Ctrl+Enter
(`src/cli/tui.zig:1595,1940-1941`). A steer is drawn as its own entry,
`↳ steer` (`src/cli/tui.zig:1096-1100`). The footer shows `N queued`
(`src/cli/tui.zig:2383`), and each queue action confirms with a hint
(`src/cli/tui.zig:1944-1975`). There is no queue manager dialog and no take
back key.

## The differences that matter

State. opencode keeps the inbox in SQLite, so it survives a restart, a crash
and a reconnect. oi keeps it in a `std.StringArrayHashMapUnmanaged` in the
server process, so a daemon restart (or the supervisor restarting it) drops
every queued prompt.

Delivery. opencode has one object with a mode, so the client can flip a row
between steer and queue, and the server decides the boundary from the mode. oi
has two paths: a steer flag that reaches into the running turn, and a queued
body that starts a new turn. A row cannot change mode without a round trip
through the composer.

Ordering. opencode stores an `enqueued_seq`, promotes all reachable steers at
once and one queue row per idle boundary. oi keeps insertion order and promotes
one prompt per turn end. Both preserve order, but oi has no barrier for
"compaction before prompt" and no sequence number.

Abort. opencode's interrupt re-reads the inbox, resumes steers and leaves
queued prompts parked. oi's stop drains the queue at turn end, so the next
queued prompt starts right after a stop. This is a deliberate difference, and
it changes what the user expects from the stop button.

Visibility. opencode publishes inbox events, so every client sees another
client's queued prompt and mode change live. oi has no inbox events; the web
refreshes the inbox on session events, so a prompt queued from the TUI appears
on the phone only after the next session event or a reload.

Management. opencode has take-back, delete, early steer, mode flip, drag
reorder and rewrite chains in its clients. oi has Send, Edit and Remove in the
web, and only a count in the TUI.

Idempotency. opencode admits a prompt by message id, so a retried request does
not duplicate. oi mints a queue id on the server and has no client id, so a
retried steer can duplicate.

Approval waits. Both deliver a steer only at a step boundary, so a steer waits
for a running tool and its approval. Neither interrupts a streaming tool.

## What parity would take, without designing it yet

One durable inbox per session with a delivery mode, instead of a steer flag
plus a memory queue. Inbox events on the existing stream. A client id on every
prompt for idempotency. Take-back, delete, early steer and mode flip in both
clients. A decision on what stop does to the queue. A decision on whether the
TUI gets the queue manager.

The cost is a schema change and a new event family. The benefit is a queue that
survives the supervisor restarting the daemon, and a phone that sees the same
queue as the terminal.
