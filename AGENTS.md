# Working in this repository

oi is a coding agent harness: one native binary containing a terminal UI, an HTTP
daemon, a web client, a tunnel and a self updater. The kernel is Zig. The web
client is the OpenUI React app in `web-next/`, the old SolidJS client stays in
`web/` for reference, the Android client is Kotlin and Compose in `android/`, and
the documentation site is Astro.

Read this before changing code. It says where things live, how to check a change,
and which model to test with.

## Layout

| Path | What it is |
| --- | --- |
| `src/` | the kernel: store, turn loop, tools, gate, serve |
| `src/cli/` | terminal UI, key decoder, slash commands, pickers |
| `web-next/` | the OpenUI React client embedded into the binary |
| `web/` | the old SolidJS client, kept for reference only |
| `android/` | the Android client: OpenCode Mobile Compose UI adapted to oi `/v1` |
| `site/` | the Astro landing page and docs |
| `docs/` | API, architecture, development, contracts and reference docs |
| `scripts/` | the Windows installer and helper scripts |
| `.github/workflows/` | `release.yml`, `android.yml` and `pages.yml` |
| `tests/e2e.sh` | end-to-end suite, bash, Linux |
| `tools/tui_smoke.py` | drives the full-screen UI on a pty |
| `RELEASING.md` | the release loop, tag rules and checks before publishing |

## Build

Zig 0.17.1 is required. Bun builds the web client. JDK 17 and Android SDK
platform 36 build the Android client.

```powershell
bun install --cwd web-next
bun run --cwd web-next build   # writes web-next/dist/index.html.gz
zig build -Doptimize=ReleaseFast
```

The binary lands in `zig-out/bin/oi.exe`. `zig build` alone needs only Zig: a
missing web build falls back to a page that says how to build it.

Build Android from `android/`:

```powershell
cd android
./gradlew :app:assembleDebug :app:testDebugUnitTest
./gradlew :app:assembleRelease -PoiVersion=0.6.26
```

Set `sdk.dir` in `android/local.properties` or set `ANDROID_HOME`. A local
release build without `OI_ANDROID_KEYSTORE` uses the debug key. The release
workflow signs with the repository secrets. See `android/README.md` for the app
layout and limits.

## Check a change

Run all of these before calling a change done. The first two are required; the
third is required for anything that touches tools, prompts or the terminal.

```powershell
zig build
zig build test
zig build e2e -Doptimize=fast       # Linux or WSL: bash, curl, python3
```

If you change `android/`, also run:

```powershell
cd android
./gradlew :app:assembleDebug :app:testDebugUnitTest
```

Build the release APK when you change signing, shrinking, dependencies or
release files. The GitHub `android` workflow runs only for `android/` changes
and changes to `.github/workflows/android.yml`. Server, web, site and docs
changes do not start it. Do not add Android checks to unrelated workflows.

The pty scenes are the only honest check for the terminal UI:

```powershell
python3 tools/tui_smoke.py ./zig-out/bin/oi commands
python3 tools/tui_smoke.py ./zig-out/bin/oi thinking
python3 tools/tui_smoke.py ./zig-out/bin/oi tools
```

Build the Linux binary for those, since the pty needs a Unix host:

```powershell
zig build -Dtarget=x86_64-linux-gnu -Doptimize=fast --cache-dir .zig-cache-linux --prefix zig-out-linux
```

Two traps worth knowing. WSL has no `sqlite3` binary, so the e2e suite needs a
shim on `PATH` or a Linux host that has it. And a daemon started by a test on
port 4173 stays alive and, under WSL, shows up on the Windows host through
`wslrelay.exe`, which makes the real daemon unreachable without any error. Set
`OI_NO_DAEMON=1` for test runs; `tests/e2e.sh` and the pty harness both do. If
`oi pair` answers 401, a different oi daemon (another data folder, or a WSL one)
is on the port: `oi serve` binds the port exclusively, and `oi pair`, `/pair`
and `oi tokens` check that the daemon accepts the token in `serve.json`. Find
the other listener with `netstat -ano | findstr :4173`, stop it, then run
`oi service restart`.

The GitHub e2e suite occasionally fails timing or MCP startup tests on a loaded
runner. Rerun the failed job once before changing code. Do not dismiss a failure
that repeats.

## Which model to test with

Use `kenari/deepseek-v4-1-flash` for anything that needs a live model or an
agent profile. The mock provider never needs one: `OI_MOCK_SCRIPT` points at a
JSONL file and `OI_MOCK_RECORD` collects the requests, which is how the tests
run offline.

```powershell
$env:OI_MODEL = "kenari/deepseek-v4-1-flash"
python3 tools/tui_smoke.py ./zig-out-linux/bin/oi queue
```

For a real session, the same ref is what `~/.config/oi/config.json` holds in
`model`, and it is the model a sub-agent inherits unless its profile overrides it.

## Conventions

- Write prose in plain English: short sentences, active voice, no em dashes.
- Keep a source file under 400 lines and a function under 60. Split by
  responsibility, not by line count.
- Comments say why, never what.
- Diagrams are Mermaid in a fenced block. Never ASCII art.
- Every shell command gets a timeout. The `bash` tool takes `timeout_ms`.
- Prefer end-to-end tests over unit tests; write the test that would have caught
  the bug.
- Keep documentation current. Remove a plan or review document when the shipped
  code or the reference guide replaces it.

## Shipping

`RELEASING.md` holds the loop: branch from fresh main, pull request, checks,
squash merge, tag, publish the draft by hand. A pull request runs one `check`
job and, when it touches Android, the `android` workflow. Tags run the full
pipeline and the draft release.

The release pipeline builds `oi-android.apk` only when the tag changes Android
files since the previous tag. A server, web or docs tag skips the Android job
and ships no new APK. The APK uses the tag without the leading `v` as its
version, signs with the repository secrets `ANDROID_KEYSTORE_BASE64`,
`ANDROID_KEYSTORE_PASSWORD`, `ANDROID_KEY_ALIAS` and `ANDROID_KEY_PASSWORD`, and
is attached to the draft release. Keep the main release keystore backed up; a
changed key stops future APKs from updating installed copies.

Two facts about this fork. GitHub disables workflows on forks on its own
schedule; when a pull request shows no checks, run the suite locally and say so
in the pull request. And docs, site or any `.md` change skips the pipeline
entirely, so commit those straight to main.

## Safety

`SECURITY.md` states the model: what is enforced, what is not, and the honest
gaps. On Windows there is no OS sandbox, so the permission gate is the only
barrier. Treat a daemon token like an SSH key. Never put a secret in a prompt,
an issue, or a screenshot. Never commit the Android release keystore or its
passwords, and do not print those values in logs.
