# Android client

This app is a native Compose client for oi. The UI is copied from OpenCode
Mobile and adapted to use oi `/v1` endpoints. The look and interaction stay the
same, while sessions, prompts, attachments and live events come from oi.

## Build

Requirements: JDK 17 and the Android SDK with platform 36.

`android/local.properties` must point to the SDK:

```properties
sdk.dir=Y\:\\android-sdk
```

Build the debug APK and run the unit tests:

```bash
cd android
./gradlew :app:assembleDebug :app:testDebugUnitTest
```

The APK lands at:

```text
android/app/build/outputs/apk/debug/app-debug.apk
```

Build a release APK with a version from the tag:

```bash
cd android
./gradlew :app:assembleRelease -PoiVersion=0.6.26
```

The release APK is `android/app/build/outputs/apk/release/app-release.apk`. The
release workflow publishes it as `oi-android.apk` when Android files changed
since the previous tag. With no signing key environment variables, a local
release build uses the debug key. The workflow decodes the release keystore from
GitHub secrets and signs with that key. The debug APK is for local tests.

## Pair

Use the installed oi daemon or a dev daemon on another port. Do not use port
4173 for a dev daemon while the installed daemon is running.

```powershell
oi pair
```

Paste the `Another device` link into the app, or scan the QR code. Manual entry
takes the server URL and the token from `~/.local/share/oi/secret`.

## What is adapted

- `data/remote/OpenCodeApi.kt` calls `/v1/info`, `/v1/sessions`,
  `/v1/sessions/{id}/messages`, `/v1/sessions/{id}/prompts`,
  `/v1/sessions/{id}/inbox`, `/v1/sessions/{id}/children`,
  `/v1/sessions/{id}/jobs`, `/v1/permissions`, `/v1/questions`, `/v1/models`,
  `/v1/agents`, `/v1/commands`, `/v1/skills` and `/v1/fs/*`.
- `data/remote/OiMapping.kt` maps oi replies to the models that the copied UI
  reads.
- `data/remote/EventStream.kt` subscribes to `/v1/events` and maps live frames
  (`part.delta`, `tool.started`, `tool.completed`, `session.busy`,
  `session.updated`, `inbox.updated`, `subagent.activity`, `notice`) into the UI
  events. It remembers the id of the last durable frame and sends it as `after`
  and as `Last-Event-ID` on reconnect, so the server replays the missed log.
  A durable `compaction.completed` frame asks the chat to refresh its
  transcript. The stream also maps durable `artifact.updated` frames and
  artifact notices to one refresh signal. That event adds one artifact card to
  the chat timeline, per artifact id, and a tap on the card opens the artifact
  detail.
- `core/net/StreamRunner.kt` runs one stream loop. It reconnects with backoff
  (500 ms doubling up to 15 s, with jitter), watches for silence, and stops on a
  `401`. The first 15 seconds stay under 2 seconds per retry. A connect deadline
  of 4.5 seconds restarts a stream that never opens. A 45 second silence
  watchdog restarts a stream that goes quiet. When the phone has no network, a
  retry waits for one. A network change or any answer from the server ends the
  wait early. The `stream.overflow` sentinel reconnects at once from the last
  durable cursor. The `stream.expired` sentinel reloads the history. A `401` is
  final, so the app returns to the pair screen. The first open after a start
  also counts as a reconnect, so a sync is retried when the stream answers.
- `ui/StreamHub.kt` keeps one stream per server and session. Only the visible
  screen holds a stream. The stream stays open for 30 seconds after the app
  goes to the background, and then stops.
- `core/net/ConnectionWatcher.kt` decides which banner the user sees. A gap
  under 2 seconds shows nothing. After that the banner says Reconnecting...
  and has no button. After 12 seconds with two failures, or 4 seconds with no
  network, the banner says Could not connect and offers Try again.
- `core/net/NetworkPath.kt` watches the phone network with
  `ConnectivityManager`. `core/net/ServerContact.kt` records every answer from
  the server, so a waiting retry can try again at once.
- `data/chat/ChatSync.kt` runs newest-history fetches one at a time. A request
  during a fetch joins it and queues one follow-up. Every page folds into the
  state that is current when it lands, so an old answer cannot overwrite a
  newer timeline.
- `data/chat/TranscriptCache.kt` saves the newest message page of each session
  on disk, so a reopened chat shows its rows at once instead of a spinner. The
  cache keeps at most 16 entries, 4 MiB and 14 days.
  `data/chat/TranscriptCacheWriter.kt` writes pages one at a time on IO, at most
  every 500 ms, and flushes when the screen pauses.
- `data/sessions/SessionSnapshotStore.kt` saves the session list, so a reopened
  list shows rows before the network answers.
- `data/settings/StreamCursorStore.kt` stores one resume cursor per session in
  `SharedPreferences`, so a reconnect after an app restart replays only the
  missed events. The `EventStream` class drops duplicate ids.
- `ui/chat/ChatViewModel.kt` reads the `agent` and `model` of the session, and
  `ui/chat/ChatSelectionController.kt` sends each change to
  `POST /v1/sessions/{id}/model` and `POST /v1/sessions/{id}/agent`. A later
  prompt on the session then uses that selection, and other clients see it
  too.
- `ui/chat/ChatMenu.kt` holds the overflow menu of the chat top bar. It offers
  Rename, Move to folder, Compact, and Fork session.
- `ui/chat/JobChips.kt` shows the background shell jobs of the session above
  the composer. `ChatViewModel` reloads them with `GET /v1/sessions/{id}/jobs`
  on each refresh.
- `data/remote/ArtifactsApi.kt` calls `/v1/artifacts` for the list, detail,
  versions, raw content bytes, comments and reviews. The chat top bar opens the
  artifact list with a pending review count. The detail screen renders
  Markdown, diff lines, Mermaid diagrams, raster images, sandboxed SVG and
  sandboxed HTML. It supports line comments and review.
- `ui/theme/*` holds the palettes: OpenUI (the default), OpenCode, Midnight,
  Tide, Plum, Ember, Sand and Mono. OpenUI matches the web client: neutral grey
  surfaces and a blue accent. The launcher icon is the oi logo on a dark tile,
  with a monochrome layer for themed icons.
- `ui/artifacts/MermaidDiagram.kt` renders Mermaid source to SVG in a sandboxed
  WebView with the bundled `assets/mermaid.min.js`. Markdown `mermaid` code
  fences use the same renderer. A diagram taller than 420 dp scrolls inside the
  view, and a wide diagram scrolls sideways.
- `ui/components/Messages.kt` draws the token usage line under each assistant
  turn, and the Copy button below it. The Settings screen has a Show token
  usage switch that hides the line. The Copy button copies only the reply
  prose, without reasoning, tool input or tool output.
- `ui/chat/ChatViewModel.kt` shows the cached transcript at once, and the
  session list shows its saved snapshot at once. A chat reopen therefore does
  not show a full-screen spinner.
- `data/chat/MessageMapper.kt` maps oi `role` and `parts` messages into the
  timeline rows.
- `ui/chat/SubagentChips.kt` shows active child agents above the composer. A
  tap on a chip opens the transcript of that child. The chat top bar shows the
  Oi mark, and the artifact shortcut is icon only with a pending badge.
- `data/chat/ChatOutbox.kt` is a send outbox (a durable list of prompts that are
  not yet accepted by the server). `FileOutboxStore` saves it under the app
  files, and `MemoryOutboxStore` is the test fallback. A failed item survives a
  restart so the user can retry it or edit the text.
- `ui/chat/ChatSendCoordinator.kt` shows the user message immediately and clears
  the composer on send. A failed send removes the local row, restores the draft
  and files, and shows the error. The client sends an item from the outbox with
  the same client id on a retry, so the server drops a duplicate prompt. A
  successful send is reconciled when the server transcript carries the user
  message.
- `data/chat/ImageSource.kt` reads server images through `/v1/fs/read`.
- `data/files/*` and `ui/files/*` turn file paths that the agent writes into
  chips and a viewer. Inline code or a local link that names a known file type
  is tappable. Video, audio, PDF, image and document files also get a card
  under the paragraph. A tap opens the file viewer. The viewer probes with
  `ETag` and `Last-Modified`, downloads in 8 MiB ranges, asks before a file
  over 100 MiB, and caches the copy under the app cache. Text and Markdown show
  in-app and scroll when they are long, images zoom and pan, and PDFs render
  page by page. Video, audio and documents
  have no in-app player. They offer Open in another app, Save, and Share. User
  messages and the composer show file chips from message metadata, from `@path`
  mentions, and from picker attachments.
- `ui/markdown/*` stops prefixing relative links with `https://`, so a local
  link opens the file viewer instead of a guessed web address.
- `ui/chat/ChatPoller.kt` polls through the chat sync while a chat is open.
  The first poll runs at once, and a failure retries after 1, 2, 4, 8 seconds
  until one succeeds. A silent tunnel or a dead SSE socket therefore does not
  leave a turn on loading. The chat and session list streams stop 30 seconds
  after the app goes to the background. They refresh every state that the
  server owns when the app returns or reconnects. The session list refreshes
  quietly, with no spinner, when it has rows to show.
- `core/net/Retry.kt` retries a failed read up to three times with a short
  delay. It never retries a write, because a second prompt starts a second
  turn.
- `core/net/HttpClientFactory.kt` authenticates with Basic user `oi` and the
  server or paired-device token. The stream has a 45 second read timeout, above
  the server's 15 second keepalive, so a dead connection reconnects.

## Limits

- Pairing needs the phone to reach the daemon. With USB, run
  `adb reverse tcp:4199 tcp:4199` and use the local pairing link.
- oi has no `/v1/projects` list. The project picker offers working directories
  that the app sees in recent sessions.
- The chat overflow menu has no archive item. The API has
  `POST /v1/sessions/{id}/archive`, and the app does not call it yet.
- HTML and SVG artifacts use a WebView with JavaScript enabled only for HTML,
  network loads blocked, and file and content access disabled. Those renderers
  need a manual check on a device or emulator.
