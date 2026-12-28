<img src="assets/icon.svg" width="64" height="64" alt="oi">

# oi (fork)

A coding agent in one native binary. The binary talks to any model, runs tools,
checks risky actions, and keeps a history of the workspace that you can rewind.

This repository is a fork of [egoist/oi](https://github.com/egoist/oi) by
[egoist](https://github.com/egoist). He built the kernel, the terminal UI, the
tool set, and the care for detail that make the project pleasant to use. Credit
for the original design and almost all of the code base belongs to him. This
fork adds remote access, a web client, an Android client, and a wider API. It
keeps his name on the work.

## What this fork adds

- HTTP API at `/v1`. The [API document](docs/api.md) lists every route. The API
  covers sessions, turns, approvals, files, VCS, worktrees, background shells,
  models, agents, skills, commands, a resumable event stream, and pair codes.
- Native tunnel. `oi serve --tunnel` prints a public HTTPS URL for the same
  daemon. The bridge and the TLS terminator live in the binary, so you need no
  sidecar and no port forwarding. The daemon claims a route derived from its
  tunnel token, so the public name does not show up in certificate logs under a
  guessable host. Each `oi pair` link has its own code. The command prints a QR
  Code that carries the public link's `{code, urls, name}` for a phone to scan.
- Web client. The client is embedded in the binary and served by `--web`. It has
  a prompt queue, Mermaid diagrams, dark and light themes, an agent picker, and
  a composer that treats Enter as a newline on phones.
- Android client in `android/`. The app is native Compose with sessions, live
  transcripts, attachments, queue and steer, approvals, and questions. The
  release workflow publishes `oi-android.apk` when Android files change since the
  previous tag. See [android/README.md](android/README.md).
- Session operations. You can run a turn as an agent profile, fork a session at
  any event, and move a session and its children to another directory.
- Server inbox. A prompt sent to a busy session queues and starts on its own
  when the turn ends. `fs/watch` streams file changes as SSE.
- Background jobs that come back. `bash` with `run_in_background` returns at
  once with a shell id. When the command exits, oi appends a
  `<background-result>` message with the tail of its output and continues the
  turn. A long build reports itself instead of waiting for a poll. `bash_output`
  returns the full unread output, and `bash_kill` stops the job. A restart cannot
  resume the process, but the next start reports the job as interrupted instead
  of losing it.
- Devices that you can revoke. Pairing records each token with a device name.
  `GET /v1/tokens` lists the devices. `DELETE /v1/tokens/{id}` or
  `oi tokens revoke <id>` cuts one device off without rotating the secret.
- Permission rules over HTTP and from the CLI. A rule goes to `config.json` or
  to the project's `projects.json` entry, and it is active at once. A denial
  names the rule.
- Honest transcripts. A model or effort change draws a divider, and an edited
  `AGENTS.md` produces an "Instructions updated" notice. The prompt carries the
  current date, not the first date of the session.
- Renderer work. The renderer draws strikethrough, links, autolinks, task
  boxes, and Mermaid diagrams as text. A `flowchart` or `graph` block becomes
  boxes with arrowheads and branch labels. A `sequenceDiagram` block becomes
  lifelines with message arrows. A diagram of any other type becomes a titled
  box that holds its source. A diagram too wide for the transcript gets a
  narrower layout, then a vertical chain, then that source box. The fixture
  command (`oi render --all`, `oi render --fixture mermaid`) renders every
  construct without a model.
- Terminal additions. `oi sessions` groups conversations by project and day.
  `/sessions` switches sessions from the terminal UI. `/rules` edits allow, ask,
  and deny rules. `/fork` and `/move` work without leaving the UI.

## Install

Windows, PowerShell:

```powershell
irm https://raw.githubusercontent.com/yaffalhakim1/oi/main/scripts/install.ps1 | iex
```

The script downloads the newest release for your CPU, checks its checksum, and
puts `oi.exe` in `%LOCALAPPDATA%\Programs\oi`. The script needs a published
release. If no release is out yet, build from source below.

Android: download `oi-android.apk` from the
[latest release](https://github.com/yaffalhakim1/oi/releases/latest) and pair
the app with `oi pair`. The release page carries a new APK only when a tag
changes Android files.

## Build

You need Zig 0.17.1 and Bun for the web client. The C sources (SQLite,
quickjs-ng, the QR encoder) compile with the clang that ships in Zig, so you do
not need a separate C compiler. The Android client needs JDK 17 and Android SDK
platform 36. See [android/README.md](android/README.md).

```sh
bun install --cwd web-next
bun run --cwd web-next build   # emit web-next/dist/index.html.gz
zig build -Doptimize=ReleaseFast
```

The binary lands in `zig-out/bin/oi.exe`. This fork targets Windows. The build
can cross-compile for Linux and macOS, but those binaries are untested. Put the
binary on your PATH:

```powershell
copy zig-out\bin\oi.exe "$env:LOCALAPPDATA\Programs\oi\oi.exe"
```

If you want the original project instead of this fork, use
[egoist/oi](https://github.com/egoist/oi). This fork has its own releases and
update channel, and none of them point at his.

## Use

```sh
oi                              # terminal UI; /provider adds an API key
oi login codex                  # or a ChatGPT or Grok subscription
oi -p "fix the failing test"    # one shot, answer on stdout
oi serve --web --tunnel         # background daemon plus a public URL
oi pair                         # QR Code and links, local and public
oi service status               # is the background daemon up, and with which settings
oi service set tunnel off       # saved setting; a running daemon restarts with it
oi service autostart on         # Windows: start the daemon at login
```

`oi` leaves a daemon running after the terminal closes. The daemon writes
`serve.json` next to the database. oi trusts a pid only when its port answers
`/health`, so a stale record does not point at a dead process. `oi service
start` reads the saved settings (port, web, tunnel). A setting change restarts
the running child when its flags differ. `oi service set disabled true`
stops the automatic start from `oi` and `oi pair`. `oi service autostart on` adds
a Windows `HKCU` Run entry that runs `oi service start` at login. Other systems
use their own session manager.

Inside the terminal UI:

```text
/sessions            recent sessions, grouped by project and day
/rename <title>      rename this session
/archive [session]   archive a session; /sessions archived lists them
/delete [session] --yes   delete a session and its sub-agents
/agent explore       run prompts under a profile
/fork                copy this session into a new one
/move <dir>          move this session and its children
/rules add deny bash(rm -rf *)
/git status          working tree summary, diff and branches
/project add <dir>   add a project directory
/checkpoint export <file>   save this session as a checkpoint
/tokens              list paired devices, or revoke one
```

From a script:

```sh
oi sessions
oi rules add allow "edit(src/**)" --project "$PWD"
oi fork <session> --at <event> --title "what if"
oi render --all --plain            # renderer check, no model
```

## Checks

```sh
zig build test                     # kernel and CLI unit tests
zig build e2e -Doptimize=fast      # end to end suite (Linux: bash, curl, python3)
python3 tools/tui_smoke.py <oi> commands   # drives the TUI on a pty (Unix)
cd android && ./gradlew :app:testDebugUnitTest   # Android unit tests
```

On Windows the kernel suite passes 289 of 296. The other 6 tests skip because
they need POSIX paths or symlink privileges. CI runs the same suite natively on
Windows, and the end-to-end suite on Linux.

## Docs

- Live site: https://yaffalhakim1.github.io/oi/
- [docs/api.md](docs/api.md): every HTTP route, request, and response
- [docs/development.md](docs/development.md): builds, tests, the Android app, and releases
- [docs/architecture.md](docs/architecture.md): the kernel, clients, and sandbox planes
- [android/README.md](android/README.md): Android build, pairing, and limits
- [SECURITY.md](SECURITY.md): the threat model, what is enforced, and what is not
- [RELEASING.md](RELEASING.md): the release loop, the tag rules, and what to check

## License

MIT, the same license as upstream. The original copyright notice stays:

```text
Copyright (c) 2026 egoist
```

Changes in this fork are under the same terms.
