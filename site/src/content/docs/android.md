---
title: Android client
summary: Pair the phone app, read live transcripts, and send prompts.
order: 9
---

The Android client is a native Compose app in `android/`. It connects to the oi daemon
through `/v1`. Sessions, prompts, attachments, approvals, and live events come
from the daemon that the terminal and the web UI also use.

## Install

1. Download `oi-android.apk` from the
   [latest release](https://github.com/yaffalhakim1/oi/releases/latest).
2. Install the APK on a phone with Android 8.0 (API 26) or later.
3. On the computer, run `oi pair`.
4. Scan the QR code with the app, or paste the `Another device` link.

The release workflow adds a new APK only when a tag changes Android files. If
the newest release has no `oi-android.apk`, use the newest release that has
one.

The phone must reach the daemon. For a USB connection, run
`adb reverse tcp:4199 tcp:4199` and use the local pairing link.

## Features

- Sessions list and a live transcript. The stream reconnects by itself when
  the connection drops.
- Send a prompt, steer a running turn, or queue a prompt for the next turn.
- A send outbox. A prompt that fails to send stays in the outbox with a retry
  action. You can edit or delete it before it goes.
- Approvals and questions from the session and its sub-agents.
- Sub-agent chips above the composer. Tap a chip to open the child transcript.
- Job chips for background shells that still run in the session.
- An overflow menu with rename, move, compact, fork, and archive actions.
- Session controls write the model and the agent choice to the server, so
  other clients see the same choice.
- File chips and a viewer for the files that the agent writes. Text and
  Markdown show in the app and scroll when they are long. Images zoom and pan,
  and PDFs render page by page. Video, audio, and documents open in another
  app, save, or share.
- Artifacts: a card in the timeline opens the artifact viewer. The viewer
  shows Markdown, diffs, Mermaid diagrams, images, and sandboxed SVG and HTML.
  You can add line comments and approve or request changes. A large Mermaid
  diagram scrolls inside its view.
- A Copy button under each reply. It copies only the reply prose.
- Settings has a Show token usage switch. It hides the token line under each
  reply.
- Eight palettes in Settings, with OpenUI as the default. OpenUI uses the same
  neutral grey and blue as the web client. The launcher icon is the oi logo.
- A poller that reads the newest messages while a chat is open. The stream
  stops 30 seconds after the app goes to the background and starts again when
  the app returns.

## Reconnect and sync

The stream sends the last durable event id as `Last-Event-ID` when it
reconnects. The server then replays the events that the app missed.

- A cursor is saved per session, and the cursor for the session list is saved
  too. A restart of the app resumes from the saved cursor.
- The stream handles the `stream.expired` sentinel by reloading the transcript
  and reconnecting from the newest head.
- The stream handles the `stream.overflow` sentinel by reconnecting from the
  last durable cursor.
- A 401 response stops the stream, and the app asks you to pair again.
- The client retries with a backoff and jitter. The first 15 seconds retry
  quickly. A connect deadline and a silence watchdog restart a stream that
  stops answering. A retry waits for the phone to get a network back.
- A gap under 2 seconds shows no banner. After that the banner says
  Reconnecting... and has no button. After 12 seconds with two failures, or
  4 seconds with no network, it says Could not connect and offers Try again.
- The app saves the newest transcript page of each session and the session
  list. A reopened chat or list shows its rows at once, then updates in place
  with no spinner.
- History fetches run one at a time. A newer answer always applies to the
  current screen, so a late answer cannot put an old state back. When the app
  returns, the chat refreshes again as soon as the stream connects.
- The chat poller starts at once. After a failure it retries after 1, 2, 4, 8
  seconds until one poll works.

## Limits

- The daemon has no `/v1/projects` list. The project picker offers the
  working folders from recent sessions.
- HTML and SVG artifacts use a WebView with JavaScript enabled only for HTML.
  Network loads are blocked, and file and content access is disabled.

## Build

The app needs JDK 17 and Android SDK platform 36. Set `sdk.dir` in
`android/local.properties`, or set `ANDROID_HOME`.

```bash
cd android
./gradlew :app:assembleDebug :app:testDebugUnitTest
./gradlew :app:assembleRelease -PoiVersion=0.7.5
```

The debug APK lands at `android/app/build/outputs/apk/debug/app-debug.apk`.
The release APK lands at
`android/app/build/outputs/apk/release/app-release.apk`. Without
`OI_ANDROID_KEYSTORE`, a local release build uses the debug key. The release
workflow signs with the repository secrets.

See
[`android/README.md`](https://github.com/yaffalhakim1/oi/blob/main/android/README.md)
for the source layout.
