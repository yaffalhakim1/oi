# Android client

This app is a native Compose client for oi. The UI is copied from OpenCode
Mobile and adapted to use oi `/v1` endpoints, so the look and interaction stay
the same while sessions, prompts, attachments and live events come from oi.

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

The release APK is `android/app/build/outputs/apk/release/app-release.apk`.
The release workflow publishes it as `oi-android.apk` when Android files changed
since the previous tag. With no signing key environment variables, a local
release build uses the debug key. The workflow decodes the release keystore
from GitHub secrets and signs with that key. The debug APK is for local tests.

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
  `/v1/sessions/{id}/inbox`, `/v1/sessions/{id}/children`, `/v1/permissions`,
  `/v1/questions`, `/v1/models`, `/v1/agents`, `/v1/commands`, `/v1/skills`
  and `/v1/fs/*`.
- `data/remote/OiMapping.kt` maps oi replies to the models the copied UI reads.
- `data/remote/EventStream.kt` subscribes to `/v1/events` and maps live frames
  (`part.delta`, `tool.started`, `tool.completed`, `session.busy`,
  `session.updated`, `inbox.updated`, `subagent.activity`, `notice`) into the
  UI events. It remembers the id of the last durable frame and sends it as
  `after` on reconnect, so the server replays the missed log. Durable
  `compaction.completed` asks the chat to refresh its transcript. It also maps
  durable `artifact.updated` frames and artifact notices to one refresh signal. The same event adds one artifact card to the
  chat timeline, per artifact id, and tapping the card opens the artifact
  detail.
- `data/remote/ArtifactsApi.kt` calls `/v1/artifacts` for the list, detail,
  versions, raw content bytes, comments and reviews. The chat top bar opens the
  artifact list with a pending review count. The detail screen renders
  Markdown, diff lines, Mermaid diagrams, raster images, sandboxed SVG and
  sandboxed HTML, and supports line comments and review.
- `ui/artifacts/MermaidDiagram.kt` renders Mermaid source to SVG in a sandboxed
  WebView with the bundled `assets/mermaid.min.js`. Markdown `mermaid` code
  fences use the same renderer.
- `data/chat/MessageMapper.kt` maps oi `role` and `parts` messages into the
  timeline rows.
- `ui/chat/SubagentChips.kt` shows active child agents above the composer.
  Tapping a chip opens that child's transcript. The chat top bar shows the Oi
  mark, and the artifact shortcut is icon only with a pending badge.
- `ui/chat/ChatSendCoordinator.kt` shows the user's message immediately and
  clears the composer on send. A failed send removes the local row, restores
  the draft and files, and shows the error. A successful send is reconciled
  when the server transcript carries the user message.
- `data/chat/ImageSource.kt` reads server images through `/v1/fs/read`.
- `data/files/*` and `ui/files/*` turn file paths the agent writes into chips
  and a viewer. Inline code or a local link that names a known file type is
  tappable; video, audio, PDF, image and document files also get a card under
  the paragraph. Tapping opens the file viewer, which probes with `ETag` and
  `Last-Modified`, downloads in 8 MiB ranges, asks before a file over 100 MiB,
  and caches the copy under the app cache. Text and Markdown show in-app,
  images zoom, PDFs render page by page. Video, audio and documents have no
  in-app player: they offer Open in another app, Save and Share. User messages
  and the composer show file chips from message metadata, `@path` mentions and
  picker attachments.
- `ui/markdown/*` stops prefixing relative links with `https://`, so a local
  link opens the file viewer instead of a guessed web address.
- `ui/chat/ChatPoller.kt` polls the newest messages and busy flag while a chat
  is open. A silent tunnel or a dead SSE socket no longer leaves a turn stuck
  on loading. The chat and session list streams pause when the app goes to the
  background and refresh every server-owned state when it returns or reconnects.
- `core/net/HttpClientFactory.kt` authenticates with Basic user `oi` and the
  server or paired-device token. The stream has a 45 second read timeout, above
  the server's 15 second keepalive, so a dead connection reconnects.

## Limits

- Pairing needs the phone to reach the daemon. With USB, run
  `adb reverse tcp:4199 tcp:4199` and use the local pairing link.
- oi has no `/v1/projects` list. The project picker offers working directories
  seen in recent sessions.
- oi has no per-session agent or model switch route. The picker keeps the
  choice in the app and sends it with the next prompt.
- The client does not show job chips yet.
- HTML and SVG artifacts use a WebView with JavaScript enabled only for HTML, network loads blocked and file and content access disabled. Those renderers need a manual check on a device or emulator.
