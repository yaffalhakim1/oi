# oi Android client: plan

A native Kotlin client for oi, in Jetpack Compose with Material 3. Same model
as opencode mobile: pair once, race the addresses, hold the stream, drive the
inbox. No push relay.

Status: the Android client in `android/` is a copy of the OpenCode Mobile UI adapted to oi `/v1` endpoints. It builds a debug APK with the copied session list, chat, composer, pickers, attachments, queue/steer flow, themes and settings screens.

The source of truth for the wire protocol is `docs/mobile-client-contract.md`
and `src/serve.zig`. The tested web client in `web-next/src/oi/` and
`web-next/src/composer`, `web-next/src/overlays`, `web-next/src/shell` shows the
behavior this client copies. `docs/api.md` lists every route.

OpenUI rendering references:

- <https://www.openui.com/docs/surfaces/jetpack-compose>
- <https://github.com/thesysdev/openui/tree/main/packages/libraries/intelligent-ui-kotlin>

## Goals

- Pair from the terminal in one step and stay paired.
- Show sessions, transcripts and turns live, on a phone.
- Send, steer and queue prompts, and manage the queue.
- Answer approvals and questions from the phone.
- Recover on its own when the phone is frozen, the network changes, or the
  daemon restarts.
- Feel like a first-class app.
- Render assistant messages that contain OpenUI Lang with OpenUI Compose and
  the Intelligent UI library, behind a build flag, with markdown fallback.

Non-goals for the first release: a push relay, iOS, Play release. The APK is
sideloaded. Desktop-only workspace operations are out of scope. See the
Endpoint coverage section.

## UI decision

Material 3 is the UI system for all app chrome: screens, navigation, composer,
bottom sheets and pickers. OpenUI Compose plus Intelligent UI renders only
assistant messages that contain OpenUI Lang. It sits behind a build flag and
falls back to markdown.

The reason is the toolchain. OpenUI Compose 1.3.0 is on Maven Central. Its docs
test it with Gradle 9.8.2, Kotlin and Compose compiler 2.4.21, AGP 9.5.3, KSP
2.3.14, Compose 1.12.1 or 1.13.1, compileSdk 37, minSdk 26 and JDK 17 or newer.
The old plan versions (Gradle 8.7, Kotlin 1.9.24, AGP 8.5.2, Compose BOM
2024.06.00, compileSdk 34) do not fit OpenUI 1.3.0. This machine has Android
platforms 34 and 36 only. Platform 37 is not installed.

The build plan follows from that:

1. Build the Material 3 client first, on a toolchain that works on this machine.
2. Keep OpenUI behind a build flag, off by default.
3. Turn the flag on only after three conditions hold. The toolchain is upgraded
   to the OpenUI 1.3.0 versions. The Zig backend emits OpenUI Lang. The Zig
   backend marks the messages that contain it and generates the OpenUI system
   prompt from the exported spec.

`openui-intelligent-ui` is not on a remote Maven repository yet. A build that
turns the flag on must include it with Gradle `includeBuild`, or publish it to a
local repository first.

## Tooling found on this machine

- JDK 17 (`C:\Program Files\Microsoft\jdk-17.0.14.7-hotspot`).
- Android SDK at `Y:\android-sdk`, platforms 34 and 36, build-tools 35 and 36.
- `adb` works. No device is attached right now.
- The Android project carries a Gradle 8.14.6 wrapper under `android/`.
- Android SDK 36 is installed. The debug build uses compileSdk 36 and targetSdk 36.
- Network access works for Maven and the Gradle distribution.

Stack for the Material 3 client: Kotlin 2.2.21, AGP 8.13.2, Compose BOM
2026.06.01, Material 3, OkHttp 5.4 with `okhttp-sse`, kotlinx.serialization and
DataStore, minSdk 26. The OpenUI toolchain versions stay out of the default
build until the upgrade in the UI decision section is done.

## Visual direction

"Looks good" means a calm, dense, dark interface that behaves like a messaging
app, not a debug console. All chrome uses Material 3.

- **Theme.** A Material 3 color scheme built from oi tokens, in light and dark.
  Follow the system dark mode.
- **Type.** Use Inter with a clear type scale and sensible sizes.
- **OpenUI surfaces.** When the flag is on, generated surfaces come from the
  Intelligent UI library, which uses Compose runtime, ui and foundation only,
  not Material. Its `IntelligentUITheme` carries colors, typography, radii and
  spacing. Map the app scheme into `IntelligentTheme.Light` and
  `IntelligentTheme.Dark` so surfaces follow the app and the system dark mode.
- **Shape and space.** 8 dp grid. Cards and sheets 24 dp, fields 16 dp, chips
  12 dp. Message bubbles 20 dp with one corner tightened toward the speaker.
  A single hairline separates the composer from the timeline.
- **Motion.** Material motion: 200 ms emphasized decelerate for entering
  sheets, 150 ms for the queue tray, no bounce. Haptics on send and on the
  first error. Reduce Motion from the system disables the slide and keeps
  fades.
- **Screens.** Edge to edge, with a translucent top bar that shows the session
  title and a connection dot. The home screen is the session list. A bottom
  sheet holds the queue, opened from a chip above the composer.
- **States.** Every list has an empty state with one action. The connection
  banner has three states: live, reconnecting, offline, each with its own
  color and a single retry action. Errors are inline rows, not toasts, except
  the token-revoked case, which opens the pair screen.

## Screens

1. **Pair.** Accept three inputs: the QR JSON, a pasted pairing link, and a
   manual base URL with a token. The QR payload is
   `{"code": "...", "urls": [...], "name": "..."}`. The link form is
   `{url}/auth/connect/{code}`. Show the computer name when the payload has one.
   Redeem with `GET /auth/connect/{code}` and no `Accept: text/html` header.
   Send a User-Agent of `oi-android/<version>`. The daemon records the first
   line of the User-Agent, cut to 40 bytes, or `device` when the header is
   absent. Redeem at every
   listed non-loopback address and keep the first answer. Skip loopback entries.
   Save the token and the returned `urls`. A `401` returns to this screen. The
   Android network security configuration must allow cleartext HTTP for a LAN
   URL. The
   token lasts 400 days.
2. **Sessions and sidebar.** A permanent sidebar appears on wide screens and a
   modal drawer appears on phones. It holds a New chat button, a search field,
   session rows grouped by `cwd`, and a connection status footer. Load pages
   with `GET /v1/sessions?limit=200` and pass each `next_cursor` as `cursor`
   until it is `null`. Filter by title or `cwd` locally. Show a busy dot for
   `busy`, a waiting dot when the session has an open approval, and a title
   that updates from `session.updated`. New chat starts in the open session's
   `cwd` when one is open, else in the daemon default. Rename with
   `PATCH /v1/sessions/{id}`. Delete with `DELETE /v1/sessions/{id}` after a
   confirm. Delete also removes child sessions.
3. **Session.** Load the transcript from
   `GET /v1/sessions/{id}/messages`, not from `/v1/sessions/{id}`. The detail
   route returns metadata only. Load the newest page with `tail=1` and `limit`,
   then load older pages with `before_seq=prev_seq` until `prev_seq` is `null`,
   or page forward with `after_seq` and `limit`. Messages stay in time order.
   Model the timeline on the web-next item union:
   - user messages, with a switch note when model, effort or fast changed
   - pending steer bubbles at the end of the timeline, muted and marked Pending
   - assistant text and reasoning
   - tool cards with running, completed, failed and interrupted states
   - system messages and notes, including compaction, instructions and failed
     turns
   - report messages from background sub-agent `agent_report` events, with the
     child metadata and report text
   - sub-agent chips from `children`, and the child transcript
   - background job chips, backed by `jobs`
   The top bar shows the title, the `cwd` and the git branch from
   `GET /v1/branch?path=`. Show a model picker, agent picker, effort picker and
   fast toggle from `GET /v1/models` and `GET /v1/agents`. Clamp the chosen
   effort to the nearest lower level the model accepts. Offer slash commands
   from `GET /v1/commands` and send the chosen command as prompt text. Attach up
   to 8 images, each at most 5 MB, as base64. Send other files inline through
   the prompt `files` field, at most 32 MB each and 32 MB for the whole body.
   Show a stop button while a turn runs. Show approval and question cards above
   the composer. Show a queue strip above the composer when queued rows exist.
   Show a floating jump to latest action when scrolled up. When a turn runs,
   the composer shows a Steer or Queue choice for the next prompt.
4. **Queue strip.** Rows come from `GET /v1/sessions/{id}/inbox`, oldest first.
   Each row shows the text and a Steer or Send action, Edit and Remove. Steer or
   Send uses `PATCH` with `{"delivery":"steer"}` when the session is busy, and
   starts a turn when it is idle. Edit runs `DELETE` on the row and puts its
   text back in the composer. Remove runs `DELETE`. Treat `404` as success and
   drop the row. Pending steers do not appear in this strip. They render as
   Pending bubbles in the timeline with an action to move them back to the
   queue.
5. **Approvals and questions.** Read `GET /v1/permissions` and
   `GET /v1/questions` on connect and on resume. A live `notice` frame carries
   `tool_id`, `tool_name` and `raw`. Parse `raw` as JSON. A notice with
   `tool_name: "question"` is a question request. Any other notice with a
   `tool_id` is a permission request. A poll on each notice is optional. The
   permission summary is `text` without
   the `permission <id>: ` prefix and the trailing ` (POST /permission/<id> ...)`
   hint. Show `command` and `diff`, and show the Always button only when
   `rules` is not empty. Answer with `POST /v1/permissions/{id}/reply` and
   `POST /v1/questions/{id}/reply`. A question card shows one fieldset per
   question, options, a free-form answer and a dismiss field with an optional
   message. Treat `404` as success. Clear the cards for a root session at turn
   end.
6. **Session actions.** Fork with `POST /v1/sessions/{id}/fork`. Compact with
   `POST /v1/sessions/{id}/compact`. Interrupt with
   `POST /v1/sessions/{id}/interrupt`. Export a checkpoint with
   `GET /v1/sessions/{id}/checkpoint`. List children with
   `GET /v1/sessions/{id}/children` and open a child as a session. List jobs
   with `GET /v1/sessions/{id}/jobs` and read shell output with
   `GET /v1/shell/{id}/output`. List paired devices with `GET /v1/tokens` and
   revoke one with `DELETE /v1/tokens/{id}`. Revoking the client's own token
   returns the app to the pair screen.

Rewind, projects, upload and checkpoint import exist only on legacy routes. A
native client needs Bearer auth on them, because Basic fails on legacy routes.
Prefer new `/v1` routes over using the legacy surface. No legacy route is
required for a complete first release.

## Architecture

The UI, theme and screen structure come from OpenCode Mobile. The data layer is
adapted to oi, so the copied composables stay unchanged.

- `android/app/src/main/java/dev/oi/android/data/remote/OpenCodeApi.kt`: the
  `/v1` calls. It keeps the OpenCode Mobile method names.
- `data/remote/OiMapping.kt`: maps oi sessions, messages, catalogs, inbox rows,
  permissions and questions into the UI models.
- `data/remote/EventStream.kt`: subscribes to `/v1/events` and translates the
  oi frames into the events the copied view models already handle.
- `data/chat/MessageMapper.kt`: maps oi `role` and `parts` messages into the
  timeline rows.
- `data/chat/ImageSource.kt`: reads server images through `/v1/fs/read`.
- `core/net/HttpClientFactory.kt`: Basic auth with user `oi` and the server or
  paired-device token. `data/settings/ConnectionStore.kt` stores it encrypted.
- `ui/AppRoot.kt`: Connect, Sessions, Chat and Settings routes. The copied UI
  uses one activity and a small route stack.
- `ui/connect`: pairing link or QR scan, plus manual URL and token.
- `ui/sessions`: session list, grouping, filters, pinning, project picker and
  live feed.
- `ui/chat`: chat timeline, markdown, composer, pickers, attachments, queue,
  approvals, questions, the session event stream and `ChatPoller`, which
  reconciles newest messages and busy state while the chat is visible.
- `ui/settings` and `ui/theme`: theme choice, palette, disconnect and the copied
  visual system.

### State shape

`SessionsUiState` holds the session pages, projects, running ids, grouping,
filter, query, pins, cursor and connection flag. `ChatUiState` holds the
timeline, composer (draft, attachments, catalog, selection, queued prompts and
delivery), blocking cards, mentions, error and connection flag.

### Protocol rules

- `GET /auth/connect/{code}` redeems the code. Then `GET /v1/info` returns
  `server_id` and the address list.
- Send `Authorization: Basic base64("oi:" + token)` on every `/v1` request,
  including the stream. `GET /v1/health` and `GET /v1/info` need auth too.
- Sessions: `GET /v1/sessions?cwd=&limit=&cursor=`, `POST /v1/sessions` with
  `cwd`, `PATCH /v1/sessions/{id}` with `title`, `DELETE /v1/sessions/{id}`.
  Pass `next_cursor` as `cursor` for older pages. Stop when `next_cursor` is
  `null`.
- Transcript: `GET /v1/sessions/{id}/messages?after_seq=&before_seq=&tail=&limit=`.
  `seq` is the event index in the branch. `after_seq=N` starts at event index
  N. Pass one more than the last `seq` for the next forward page. `tail=1`
  returns the newest messages. `before_seq=N` is an exclusive upper bound.
  A backward response adds `prev_seq`; pass it as `before_seq` for the next
  older page. Messages arrive in time order, oldest first. `limit` defaults to
  200 and clamps to 1 to 500. A bad `before_seq` answers `400`. On open, load
  the newest page, then walk older pages on demand and keep a bounded window
  in memory. Load newer messages with `after_seq` while live.
- Roles are `user`, `assistant`, `system` and `report`. A steer event becomes a
  user message. A compaction, an error event and an instructions event become a
  system message. An `agent_report` event becomes a report message with
  `agent`, `status`, `description`, `child` and `footer` when present, and a
  text part with the report. Part types are `text`, `reasoning`, `tool`,
  `image` and `file`. A `text` part can carry `"truncated": true` at 4 MiB. A
  `tool` part has `call_id`, `name`, `state`, `input` and `output`. `state` is
  `running`, `completed` or `failed`. An `image` or `file` part carries only
  `id` and `type`, with no URL and no data. The client cannot show attached
  bytes from the transcript.
- Prompts: `POST /v1/sessions/{id}/prompts` with `text`, `id`, `delivery:
  "steer" | "queue"`, `model`, `effort`, `fast`, `agent`, `images` and `files`.
  Do not use `wait: true`. `model`, `effort`, `fast` and `agent` apply when a
  turn starts. A steer that joins a running turn uses only text and images.
- Inbox: `GET /v1/sessions/{id}/inbox`, `PATCH
  /v1/sessions/{id}/inbox/{prompt_id}` with `{"delivery":"steer"|"queue"}`,
  `DELETE /v1/sessions/{id}/inbox/{prompt_id}`. Both `PATCH` and `DELETE` answer
  `404` when the row already started. Treat `404` as success.
- Realtime: `GET /v1/events?session={id}&after={cursor}&types=` with
  `Accept: text/event-stream`. Seed `after` with the session `head`. The daemon
  subscribes before it replays durable frames, so a live update during replay
  is queued, not lost. Store the durable frame `id` as the resume cursor and
  drop an id that was already applied. `stream.ready.cursor` only echoes the
  `after` value, or is empty. It is not the newest cursor. The daemon sends
  `:hb` every 15 seconds. Ignore comment lines. On the first stream open,
  refresh the permissions and questions. On a reconnect, also refresh the
  session list, the open transcript, the inbox and the jobs.

### Realtime frame types

| Type | Kind | Rule for the client |
| --- | --- | --- |
| `message.created` | durable | User, steer and context: `{id, role:"user", text}`. Assistant: `{id, role:"assistant", model, usage}` with no text. Reload the transcript, debounced to 400 ms. |
| `part.delta` | live | `{message_id, part:"text"\|"reasoning", text}`. `message_id` is an `m_...` id that does not match a transcript message id. Append to a live assistant item kept outside the transcript list. |
| `tool.started` | live | `{tool_id, name, input}`. `input` is a JSON string. Add a running tool item. |
| `tool.completed` | live and durable | `{tool_id, is_error, output}`. Apply the output and state. Reload the transcript, debounced to 400 ms. |
| `session.busy` | live | Start: `{busy:true}`. End: `{busy:false, stop_reason, usage:{input, output, cost_usd}}`. Use this instead of a `turn_end` type. At start, set running, refresh inbox and jobs. At end, clear the live assistant item, reload the transcript, refresh sessions, inbox and jobs, and remove approval and question cards for the root session. |
| `session.updated` | live | `{title}`. Replace the title in the list and the open session. Refresh the session list when the id is unknown. |
| `inbox.updated` | live | `{inbox:{op}}` under `data.inbox`. `op` is `added`, `changed`, `cancelled` or `delivered`. Reload the inbox for the first three. On `delivered` with `items`, remove those rows and append each item as a visible user message unless its event id is already in the transcript. On `delivered` without `items`, reload the inbox. The turn end reloads the transcript. |
| `notice` | live | `{text, tool_id, tool_name, is_error, parent_session_id, parent_tool_id, root_session_id, agent, depth, raw}`. Parse `raw` as JSON. A `tool_name` of `question` means a question request; any other non-empty `tool_id` means a permission request. Build the card from the frame. Poll permissions and questions on connect and resume to catch notices missed while disconnected. Add an inline note only when the text is not a permission or question prompt. |
| `error` | live | `{text, is_error}`. Add an inline error note. Do not treat it as a stream fault. |
| `subagent.activity` | live and durable | Live: `{agent, text, parent_session_id, tool_id, depth}`. Durable: `{id}` only. The shape is weak: it has no start, status or end field. Refresh the children list or reload the transcript. |
| `compaction.completed` | durable | `{id}`. Reload the transcript. |

A live frame has no `id`. The daemon
sends no replay for a request without `session={id}`. The client opens a second
unfiltered live stream while the session list is visible, so list rows get
`session.busy` and `session.updated` for every session.

### Optimistic rows and the queue

Copy the tested web-next rules:

- Send when idle: add a local user row before the request, plus a switch note
  when model, effort or fast changed. Remove the local row when the request
  fails, and restore the draft. On `queued:true`, remove the local row and add a
  queued row. On `status:"running"`, keep the data and wait for the stream.
- Queue: send with `delivery:"queue"`. On `queued:true`, add a queued row. On
  `status:"running"`, set running.
- Steer while a turn runs: send text, images and `delivery:"steer"`. On
  `steered:true`, add a pending steer row. On `queued:true`, add a queued row.
  On `status:"running"`, set running.
- A `409` means another turn started first. Restore the draft and show an
  inline error.
- Do not retry a prompt that can have started a turn without a user action. The
  request `id` makes a retry idempotent only while the row is still pending.
- Pending steers render as muted Pending bubbles at the end of the transcript.
  Queued rows render in the queue chip and sheet. On `inbox.updated` with
  `op:"delivered"` and `items`, remove those rows and append each item as a
  visible steer user message.

### Lifecycle and resume

On `onStart` and `ON_RESUME`, after 3 seconds away:

1. Refresh permissions and questions.
2. Refresh the inbox and jobs of the open session.
3. Re-run the address race when the network changed.
4. Cancel the old stream and reconnect with the last durable cursor.
5. Reload the open session and the inbox when the stream cannot resume.
6. Refresh the session list.

The supervisor restarts a dead daemon. `server_id` is stable, so the token keeps
working. A completion that happens while the app is asleep is visible on the
next resume, not as a notification.

A tool call shows as interrupted when the session `busy` flag is false and the
tool part still has `state: "running"`. There is no engine marker for an
interrupted turn. This rule matches `fromHistory` in
`web-next/src/oi/timeline.ts`. A failed turn lands as a `system` message.

### Errors and limits

`/v1` uses two error shapes. The standard shape is
`{"error":{"code":"...","message":"..."}}`. Some command routes such as
prompts, rename, delete, interrupt, compact, fork and move also return
`{"error":"..."}`. Read both. For the string shape, use the string as the
message and pick a code from the HTTP status.

- `400`: bad body, unknown delivery, model or agent, or a bad effort.
- `401`: missing, expired or revoked token. Return to the pair screen.
- `404`: missing session, prompt, inbox row, permission or question. Treat
  `404` on an inbox row or a reply as already handled.
- `409`: a turn runs, the session is busy, nothing runs to stop, or there is
  nothing to compact. Treat `409` on interrupt as success and clear running.
- `500`: store or daemon failure.

Limits to design around: 500 sessions or messages per page, cursor paging in
both directions for messages, 8 images at 5 MB each, 32 MB per
file and 32 MB per request body, a 4 MiB text part truncation, and a 10 minute
question timeout.

## Endpoint coverage

All `/v1` route families from `src/serve.zig` `routeApi`. "Desktop-only" means
the phone client does not call the route in the first release. That is a scope
decision, not a missing route.

| Family | Routes | Phone use |
| --- | --- | --- |
| Auth | `GET /auth/connect/{code}` | Redeem. |
| Service | `GET /v1/health`, `GET /v1/info`, `GET /v1/events` | Full. The legacy `GET /health` is not used. |
| Sessions | `GET/POST /v1/sessions`, `GET/PATCH/DELETE /v1/sessions/{id}` | Full, with cursor paging. |
| Transcript | `GET /v1/sessions/{id}/messages` | Full, forward and backward paging, including report messages. |
| Sub-agents | `GET /v1/sessions/{id}/children` | Full for child state, the child transcript and parent-side report messages. |
| Jobs | `GET /v1/sessions/{id}/jobs`, `GET /v1/shell/{id}`, `GET /v1/shell/{id}/output` | Full, read only. Shell start and kill are desktop-only. |
| Prompts | `POST /v1/sessions/{id}/prompts` | Full, without `wait`. |
| Inbox | `GET /v1/sessions/{id}/inbox`, `PATCH/DELETE /v1/sessions/{id}/inbox/{prompt_id}` | Full. |
| Turn controls | `POST .../interrupt`, `POST .../compact`, `POST .../fork`, `GET .../checkpoint` | Full. |
| Session move | `POST /v1/sessions/{id}/move` | Desktop-only. |
| Approvals | `GET /v1/permissions`, `POST /v1/permissions/{id}/reply` | Full. |
| Permission rules | `GET/POST/DELETE /v1/permissions/rules` | Desktop-only. Rules edit stays on desktop. |
| Questions | `GET /v1/questions`, `POST /v1/questions/{id}/reply` | Full. |
| Catalogs | `GET /v1/models`, `/v1/agents`, `/v1/commands`, `/v1/skills` | Full, read only. Skills are display only. |
| Branch | `GET /v1/branch?path=` | Full, read only. |
| Paired devices | `GET /v1/tokens`, `DELETE /v1/tokens/{id}` | Full. |
| Files | `GET /v1/fs/list`, `/v1/fs/find`, `/v1/fs/read`, `/v1/fs/watch` | Directory picker uses `list`. Find, read and watch are optional read tools, not required for the first release. |
| File write | `POST /v1/fs/write` | Desktop-only. |
| VCS | `GET /v1/vcs/status`, `/v1/vcs/diff`, `/v1/vcs/branches` | Not required for the first release. |
| VCS init | `POST /v1/vcs/init` | Desktop-only. |
| Worktrees | `GET/POST/DELETE /v1/worktrees` | Add and remove are desktop-only. Listing is optional. |
| Shell start and kill | `POST /v1/shell`, `DELETE /v1/shell/{id}`, `GET /v1/shell` | Desktop-only. |
| Pairing mint | `POST /v1/pair` | Never called by a client. It needs the server secret. |

Desktop-only operations summary: fs write, shell start and kill, worktree add
and remove, vcs init, session move, permission rules edit and checkpoint
import. The first six have `/v1` routes that this client leaves alone.
Checkpoint import has no `/v1` route.

Legacy-only routes: `POST /session/{id}/rewind`, `GET/POST/DELETE /project`,
`POST /upload?name=`, `POST /checkpoint`, `GET /session/{id}` and
`POST /session/{id}/cancel`. They need Bearer auth, because a native client does
not hold a browser cookie and legacy routes refuse Basic auth. The phone client
uses `/v1/sessions/{id}/messages` instead of `GET /session/{id}`, the prompt
`files` field instead of `POST /upload`, and `POST /v1/sessions/{id}/interrupt`
instead of `POST /session/{id}/cancel`. There is no `/v1/projects`. Group
sessions by `cwd`. Rewind and checkpoint import need new `/v1` routes if the
product later wants them on the phone.

## OpenUI Compose rendering (behind a build flag)

Two pieces render a message. The runtime comes from
`com.openui:openui-compose`, added by the `com.openui` Gradle plugin. The
component library is `com.openui:openui-intelligent-ui`, from
`packages/libraries/intelligent-ui-kotlin` in the OpenUI repository. It is not
on a remote repository yet, so use `includeBuild` until it is published. It
renders 50 components in six groups and 59 functions, under root `Col`. The
build generates a component handle per `@OpenUIComponent` plus one module
library object, such as `AppOpenUI`.

This work is gated. The flag stays off until the toolchain is upgraded to the
versions in the UI decision section and the Zig backend does three things: it
emits OpenUI Lang, it marks the messages that contain it, and it generates the
OpenUI system prompt from the exported spec. Until then, every assistant message
renders markdown.

- **Library.** Use `OpenUILibrary.IntelligentUI` directly, or extend it with
  our own components through `OpenUILibrary.IntelligentUI.extend(AppOpenUI)`.
  The library uses Compose runtime, ui and foundation only, not Material. Its
  theme is `IntelligentUITheme`. Without it the views follow the system light
  or dark mode. `IntelligentTheme.Light.copy(...)` and
  `IntelligentTheme.Dark.copy(...)` set colors, type, radii and spacing. Our
  own components read `IntelligentUITheme.colors`, `.typography`, `.radii` and
  `.spacing`.
- **Components.** Mark our own composables with `@OpenUIComponent`. Its
  parameters are the props, in order, and `modifier` is the reserved last
  parameter. The KDoc summary is the description the model reads. Use
  `@OpenUIName` when a name collides with Material, such as `Button`.
  `OpenUIChildren` accepts any component. A typed list accepts only that
  component. Every Intelligent UI component is public, for example `OIUButton`,
  and takes its generated handle, for example `OIUButtonComponent`.
- **Spec and prompt.** Run `./gradlew :app:openuiExportSpec` to write the spec
  file named in the plugin block. The backend builds the OpenUI system prompt
  from that spec, not from upstream's JavaScript package. The Kotlin spec
  leaves out `YouTube` and `HtmlView`, which need a web view. Upstream
  `promptOptions` still fits if the backend drops the clause that names
  `HtmlView`. `SpecParityTest` in the library keeps the Kotlin spec equal to
  the upstream spec minus those two components. oi's backend is Zig, so it must
  port the `lang-core` `generateSystemPrompt` output or generate the prompt from
  the spec at build time.
- **One view per message.** Use one `OpenUIView` per OpenUI assistant message
  with `source = message.text`, `isStreaming = message.isStreaming`,
  `library = AppLibrary` (or `OpenUILibrary.IntelligentUI`),
  `state = rememberOpenUIState(message.savedState)`, `tools = AppTools`,
  `onAction`, `onError` and `onStateUpdate`. Key each message by its id in a
  `LazyColumn`. A message without a backend OpenUI mark renders markdown.
- **Actions.** Handle all three kinds. `ContinueConversation` sends
  `event.message` as the next user turn, with `event.context` and
  `event.formState` when present. A form's values live in `formState`, not in
  the message, so send them too. `OpenUrl` opens absolute http and https URLs
  through `LocalUriHandler`. The renderer does not open them itself. A custom
  action goes to the app handler.
- **Forms and state.** Fields take a `name`, optional rules and an
  `OpenUIBinding`, and use `rememberOpenUIField`. The submit button sends
  `formState`. `rememberOpenUIState(saved)` restores what the reader changed.
  `onStateUpdate` persists `state.toJson()` per message id so field values
  survive process death. View-only state saves with `rememberSaveable`.
- **Images.** Images need the `INTERNET` permission. The library loads http and
  https URLs with `java.net` by default, at most 4 MB in 5 s, decodes to at most
  2 megapixels, and accepts `data:` URIs. Provide
  `LocalIntelligentUIImageLoader` to load through our OkHttp client and its
  cache, headers and certificates.
- **Tools.** `AppTools` starts empty. Server tools remain in oi. Add app-side
  tools only for a surface that needs a local query or mutation. Pass handlers
  to `OpenUIView` as `tools`.
- **Errors.** `onError` reports message errors when the stream ends and when
  the list changes. Log them and show an inline row. A message that fails to
  parse falls back to markdown.
- **Differences to accept.** Math shows TeX source, not KaTeX. Inter is not
  bundled. The platform font stands in, with `FontFamily.Monospace` for code.
  Charts are the six upstream types, drawn on Compose Canvas. Popover, Select
  and DatePicker open Compose `Popup`s. Links open only http and https URLs.
- **Known runtime bug.** In kotlin-lang 1.3.0, content drawn for the first time
  after streaming ends can miss components. For example, a Popover that streamed
  in opens with its panel missing. The library guards its containers but not
  this case, and its `StreamingTest` holds an ignored reproduction. Avoid
  relying on that path, check for a runtime fix, and test a streamed Popover.

## Connection state machine

```mermaid
stateDiagram-v2
    [*] --> PAIRING
    PAIRING --> IDLE
    IDLE --> RACING
    RACING --> LIVE
    LIVE --> RECONNECTING
    RECONNECTING --> RACING
    RACING --> OFFLINE
    OFFLINE --> RACING
    LIVE --> UNPAIRED
    RECONNECTING --> UNPAIRED
    UNPAIRED --> PAIRING
```

- **RACING.** Probe every saved non-loopback address with `GET /v1/info`, 2 s
  timeout, all in parallel. Refuse redirects, non-200 answers and a foreign
  `server_id`. Keep the first answer that matches the saved `server_id`. Race
  again when the network changes, after a long background, on user request, or
  after two timeouts on a live network. Never replace the saved `server_id`.
  No answer: OFFLINE, retry with 1, 2, 4, 8, 15, 30 s, then every 30 s.
- **LIVE.** The stream is open. A dropped stream returns to RECONNECTING.
- **UNPAIRED.** Any `401` returns to the pair screen.

## Milestones

1. **Skeleton.** Gradle project on a toolchain that fits this machine, Material
   3 theme, one screen, builds an APK.
2. **Pair and race.** QR JSON paste, pasted link, manual URL and token entry,
   redeem with the right User-Agent, save, race, `/v1/info` check, connection
   banner, cleartext LAN configuration.
3. **Sessions.** List with cursor paging, group by `cwd`, local filter,
   busy and waiting dots, New session with `cwd` picker, rename, delete, pull to
   refresh.
4. **Session transcript.** Load `/messages` with backward paging and
   `after_seq` for newer messages, render the web-next item types, report
   messages, system notes, tool cards, interrupted rule, jump to latest, header
   with cwd and branch, reload.
5. **Send and queue.** Composer with model, agent, effort and fast pickers,
   slash commands, images up to 8 at 5 MB, inline files, stop button, queue
   chip, queue sheet with Steer or Send, Edit and Remove, pending steer bubbles,
   optimistic user row and the `409` draft restore.
6. **Live.** v1 event stream with `stream.ready`, durable frame cursors, seeded
   `after` from `head`, `:hb` handling, all frame types, debounced reloads,
   delta live item, second unfiltered stream for the session list, cursor
   reconnect, resume steps, offline states.
7. **Approvals, questions and actions.** Approval and question cards above the
   composer, built from live notice detail with polling on connect and resume,
   and `404` as success. Sub-agent chips and children, report messages, job
   chips and shell output, fork, compact, interrupt, checkpoint export, tokens
   list and revoke.
8. **Polish.** Type, spacing, motion, haptics, empty states, error rows,
   screenshots, and a signed debug APK attached to a release.
9. **OpenUI surfaces (flagged).** Upgrade the toolchain, include the Intelligent
   UI library with `includeBuild`, export the spec, map
   `IntelligentUITheme` to the app scheme, wrap marked assistant messages in
   `OpenUIView`, add the image loader, persist state, handle actions and forms,
   and fall back to markdown on errors. Blocked until the toolchain is upgraded
   and the Zig backend emits OpenUI Lang, marks messages and generates the
   prompt from the exported spec.

Each milestone ends with a build and a phone check. No milestone ships an APK
that cannot pair and show a session.

## Testing

- Manual on the phone, against the laptop daemon over the tunnel and over the
  LAN: pair with a QR JSON and a pasted link, send while idle, send while busy
  (steer), queue, flip delivery in the queue sheet, answer an approval and a
  question, kill the daemon, background the app for five minutes, switch Wi-Fi
  to mobile data, revoke the device from another client.
- Contract tests against the daemon without a model, following the list in
  `docs/mobile-client-contract.md`: redeem, auth forms, session list and
  transcript pages with `cursor`, `after_seq`, `before_seq` and `tail`, report
  messages, stream frames and cursor replay, `stream.ready.cursor` equals
  `after`, live notice detail, inbox operations across a daemon restart,
  approval and question replies with a second reply returning `404`, and both
  error shapes.
- Client tests against a scripted mock: redeem, info, stream cursor and inbox
  over a mock turn, so the client can be exercised without a model.
- Transcript paging test: a session longer than one page loads the newest page
  with `tail=1`, walks older pages with `before_seq=prev_seq`, and reloads
  newer messages with `after_seq`. A running tool part with `busy:false` shows
  interrupted.
- OpenUI work, only after the flag is on: the exported spec is clean and matches
  the spec the backend prompt names, the unextended app spec matches
  `OpenUILibrary.IntelligentUI.specJson`, surfaces render in light and dark, an
  image loads through the OkHttp loader, a message streams and restores state
  after process death, a form action sends context and form state, a malformed
  message falls back to markdown, and a streamed Popover covers the known
  runtime bug.

## Open decisions

- App name and package: `dev.oi.android` unless you want another.
- Whether milestone 1 includes the QR camera (adds CameraX or ML Kit.
  Paste works without it).
- Whether the first APK is debug-signed only or also gets a release key.
- When to upgrade the toolchain to the OpenUI 1.3.0 versions, and which Gradle,
  AGP, Kotlin and Compose versions fit this machine before then.
- How the Zig backend builds the OpenUI prompt from the spec, and how it marks
  an OpenUI message.
- Where the exported spec lives, and where the client includes the Intelligent
  UI library from until it is published to Maven.
- Whether the first cut ships the full Intelligent UI spec or extends it with
  oi components such as a tool call card or a diff view.
- Whether rewind and checkpoint import get new `/v1` routes, or the phone
  client calls the legacy routes with Bearer auth.
- Whether the phone client lists permission rules and worktrees, or leaves them
  desktop-only as this plan states.
