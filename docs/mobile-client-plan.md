# oi Android client: plan

A native Kotlin client for oi, in Jetpack Compose with Material 3. Same model
as opencode mobile: pair once, race the addresses, hold the stream, drive the
inbox. No push relay.

Status: plan only. No code yet.

## Goals

- Pair from the terminal in one step and stay paired.
- Show sessions, transcripts and turns live, on a phone.
- Send, steer and queue prompts, and manage the queue.
- Recover on its own when the phone is frozen, the network changes, or the
  daemon restarts.
- Feel like a first-class app: Material 3, dark first, edge to edge.

Non-goals for the first release: a push relay, iOS, file attachments, voice,
sub-agent views, theming beyond Material 3 defaults, and a Play release. The
APK is sideloaded.

## Tooling found on this machine

- JDK 17 (`C:\Program Files\Microsoft\jdk-17.0.14.7-hotspot`).
- Android SDK at `Y:\android-sdk`, platforms 34 and 36, build-tools 35 and 36.
- `adb` works; no device is attached right now.
- Gradle is not installed. The project will carry its own wrapper (Gradle 8.7).
- Network access works for Maven and the Gradle distribution.

Proposed stack: AGP 8.5.2, Gradle 8.7, Kotlin 1.9.24, Compose BOM 2024.06.00,
Material 3, OkHttp 4.12, `org.json` from the platform (no serialization
dependency), minSdk 26, targetSdk and compileSdk 34.

## Visual direction

"Looks good" means a calm, dense, dark interface that behaves like a messaging
app, not a debug console.

- **Theme.** Material 3 with a custom dark scheme by default and a light scheme
  that follows the system. Dynamic color (wallpaper) on by default where the
  system has it. One accent: a warm green that reads as "alive" on the
  connection banner. Surfaces use tonal elevation, not shadows.
- **Type.** Material 3 type scale. Roboto Flex where available, with tabular
  figures for timestamps. Transcript body 15 sp, line height 1.45. Code and
  tool output in a monospace 13 sp.
- **Shape and space.** 8 dp grid. Cards and sheets 24 dp, fields 16 dp, chips
  12 dp. Message bubbles 20 dp with one corner tightened toward the speaker.
  A single hairline separates the composer from the timeline.
- **Motion.** Material motion: 200 ms emphasized decelerate for entering
  sheets, 150 ms for the queue tray, no bounce. Haptics on send and on the
  first error. Reduce Motion from the system disables the slide and keeps
  fades.
- **Screens.** Edge to edge, with a translucent top bar that shows the session
  title and a connection dot. The drawer is not used; the home screen is the
  session list. A bottom sheet holds the queue, opened from a chip above the
  composer.
- **States.** Every list has an empty state with one action. The connection
  banner has three states: live, reconnecting, offline, each with its own
  color and a single retry action. Errors are inline rows, not toasts, except
  the token-revoked case, which opens the pair screen.

## Screens

1. **Pair.** Paste a pairing link, or enter a URL and token by hand. Shows the
   server name and the address it will use before saving. The QR camera comes
   in a later milestone; paste covers every case because `oi pair` prints the
   links.
2. **Sessions.** The list from `/v1/sessions`, newest first, grouped by day,
   with a running indicator and a New session button. Pull to refresh.
3. **Session.** The transcript, newest at the bottom, with a floating "jump to
   latest" when scrolled up. Composer at the bottom: Enter sends, a steer
   toggle decides steer or queue, and a queue chip opens the tray.
4. **Queue sheet.** The rows from `/v1/sessions/{id}/inbox`, each with Send,
   Edit and Remove. Send uses PATCH; Edit returns the text to the composer.

## Architecture

Single activity, Compose, one `ViewModel` and a plain Kotlin repository.

- `Connection` (repository): owns the saved server record and the OkHttp
  client. Exposes `race`, `probe`, `stream`, and one method per endpoint.
- `AppModel` (ViewModel): exposes `StateFlow<UiState>` with the server, the
  session list, the open session, the inbox, the stream status and the banner.
- `Store`: the server record in `SharedPreferences`, token encrypted with the
  Android Keystore. Not a plain preference file.
- Coroutines on `Dispatchers.IO`; the stream is a cancellable coroutine loop.
- Compose collects one state object per screen; no navigation library, a
  sealed route in the state plus `BackHandler`.

The protocol client follows `docs/mobile-client-contract.md` exactly:

- `GET /auth/connect/{code}` for redeem, then `GET /v1/info` for `server_id`
  and the address list.
- Basic auth `oi:<token>` on every call.
- `GET /v1/sessions`, `GET /v1/sessions/{id}`, `POST /v1/sessions/{id}/prompts`
  with `id` and `delivery`, and the inbox GET, PATCH and DELETE.
- `GET /v1/events?session={id}&after={cursor}` with `text/event-stream`.

The first transcript cut renders from `GET /v1/sessions/{id}` and uses the
stream as a signal to reload after `message.created`, `turn_end` or
`tool.completed`, debounced to 400 ms. Rendering deltas directly is a later
optimisation; reloading is correct on every path, including a resume.

## Connection state machine

```
PAIRING -> IDLE -> RACING -> LIVE -> (RECONNECTING -> RACING) -> LIVE
                                     \\-> OFFLINE (no address answers)
                                     \\-> UNPAIRED (401 or a different server_id)
```

- **RACING.** Probe every saved address with `GET /v1/info`, 2 s timeout, all
  in parallel. The first answer with the saved `server_id` wins. No answer:
  OFFLINE, retry with 1, 2, 4, 8, 15, 30 s, then every 30 s.
- **LIVE.** The stream is open. A dropped stream returns to RACING.
- **Resume.** `onStart` and `ON_RESUME`, after 3 s away, cancel the old
  stream, race again, reconnect with the last cursor, and reload the session
  and the inbox. This mirrors the web fix shipped in 0.6.10.
- **Daemon death.** The supervisor restarts it; `server_id` is stable, so the
  token keeps working. A turn that died with the daemon shows as interrupted,
  which needs the engine marker planned in `docs/mobile-client-contract.md`.

## Milestones

1. **Skeleton.** Gradle project, Material 3 theme, one screen, builds an APK.
2. **Pair and race.** Paste a link, redeem, save, race, `/v1/info` check.
   Manual URL and token entry. Connection banner.
3. **Sessions.** List, open, transcript from the session detail, running flag.
4. **Send and queue.** Composer with steer and queue, inbox tray with Send,
   Edit, Remove, and the optimistic Pending row.
5. **Live.** The event stream, reload on frames, cursor, reconnect, resume,
   offline states.
6. **Polish.** Type, spacing, motion, haptics, empty states, error rows,
   screenshots, and a signed debug APK attached to a release.

Each milestone ends with a build and a phone check. No milestone ships an APK
that cannot pair and show a session.

## Testing

- Manual on the phone, against the laptop daemon over the tunnel and over the
  LAN: pair, send while idle, send while busy (steer), queue, kill the daemon,
  background the app for five minutes, switch Wi-Fi to mobile data.
- The engine gets a scripted test as part of the client work: redeem, info,
  stream cursor and inbox against a mock turn, so the client can be exercised
  without a model.

## Open decisions

- App name and package: `dev.oi.android` unless you want another.
- Whether milestone 1 should include the QR camera (adds CameraX or ML Kit;
  paste works without it).
- Whether the first APK is debug-signed only or also gets a release key.
