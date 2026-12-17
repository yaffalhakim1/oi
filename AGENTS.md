# Working in this repository

oi is a coding agent harness: one native binary containing a terminal UI, an HTTP
daemon, a web client, a tunnel and a self updater. The kernel is Zig, the web
client is Solid, and the documentation site is Astro.

Read this before changing code. It says where things live, how to check a change,
and which model to test with.

## Layout

| Path | What it is |
| --- | --- |
| `src/` | the kernel: store, turn loop, tools, gate, serve |
| `src/cli/` | terminal UI, key decoder, slash commands, pickers |
| `web-next/` | the OpenUI React client embedded into the binary |
| `web/` | the old SolidJS client, kept for reference |
| `site/` | the Astro landing page and docs |
| `tests/e2e.sh` | end-to-end suite, bash, Linux |
| `tools/tui_smoke.py` | drives the full-screen UI on a pty |
| `docs/` | API, subagents, prompts, permissions, release notes |

## Build

Zig 0.17.1 is required. Bun builds the web client.

```powershell
bun install --cwd web-next
bun run --cwd web-next build   # writes web-next/dist/index.html.gz
zig build -Doptimize=ReleaseFast
```

The binary lands in `zig-out/bin/oi.exe`. `zig build` alone needs only Zig: a
missing web build falls back to a page that says how to build it.

## Check a change

Run all of these before calling a change done. The first two are required; the
third is required for anything that touches tools, prompts or the terminal.

```powershell
zig build
zig build test
zig build e2e -Doptimize=fast       # Linux or WSL: bash, curl, python3
```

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
`OI_NO_DAEMON=1` for test runs; the pty harness already does.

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

## Shipping

`RELEASING.md` holds the loop: branch from fresh main, pull request, checks,
squash merge, tag, publish the draft by hand. A pull request runs one `check`
job; tags run the full pipeline and the release.

Two facts about this fork. GitHub disables workflows on forks on its own
schedule; when a pull request shows no checks, run the suite locally and say so
in the pull request. And docs, site or any `.md` change skips the pipeline
entirely, so commit those straight to main.

## Safety

`SECURITY.md` states the model: what is enforced, what is not, and the honest
gaps. On Windows there is no OS sandbox, so the permission gate is the only
barrier. Treat a daemon token like an SSH key. Never put a secret in a prompt,
an issue, or a screenshot.
