---
title: Getting started
summary: Install the binary, add a provider, and run your first turn.
order: 1
---

Install oi on Windows, connect a provider, and run a first turn.

## Install

```powershell
irm https://raw.githubusercontent.com/yaffalhakim1/oi/main/scripts/install.ps1 | iex
```

The script downloads the latest release for your CPU, checks its SHA-256, writes
`oi.exe` to `%LOCALAPPDATA%\Programs\oi`, and adds that folder to your user PATH.
Open a new terminal and check it:

```powershell
oi --version
```

| Variable | Effect | Default |
| --- | --- | --- |
| `OI_VERSION` | Install a pinned release, such as `0.2.0`. | Latest release |
| `OI_INSTALL_DIR` | Folder for `oi.exe`. | `%LOCALAPPDATA%\Programs\oi` |

The install script needs a published release. If the latest release has no
Windows asset, the download fails; build from source instead.

Install Git for Windows so the agent's `bash` tool runs bash. Without it, the tool
uses PowerShell.

## Build from source on Windows

You need Zig 0.17.1 and Bun on Windows.

```powershell
bun install --cwd web-next
bun run --cwd web-next build
zig build -Doptimize=ReleaseFast
```

The web build writes `web-next/dist/index.html.gz`, which `zig build` embeds. Without
it, the binary serves a page that says how to build the web UI.

The binary lands at `zig-out\bin\oi.exe`. Put it on your PATH:

```powershell
copy zig-out\bin\oi.exe "$env:LOCALAPPDATA\Programs\oi\oi.exe"
```

## First run

1. Open a terminal in a project folder.

   ```powershell
   cd $env:USERPROFILE\src\app
   ```

2. Start oi.

   ```powershell
   oi
   ```

3. Connect a provider. Type `/provider`, pick one, and paste its API key.
   For a subscription, run `oi login codex` instead.

4. Choose a model. The default is `anthropic/claude-opus-5-5`.

   ```text
   /model
   ```

5. Type a prompt and press Enter. `/help` lists every command and key.

`oi` prints the daemon address as a dim line. The web UI is that address:

```text
[daemon http://127.0.0.1:4173/ · web UI: oi pair]
```

Type `/pair` inside the terminal UI to get a browser link and a QR code.

## The daemon

`oi` starts a background daemon and leaves it running after the terminal closes.
It serves the web UI and the API.

```powershell
oi service status
```

```text
http://127.0.0.1:4173
port 4173 · web on · tunnel on · disabled no
```

Start it without the UI:

```powershell
oi serve --daemon
```

Stop automatic starts:

```powershell
oi service set disabled true
```

## One shot runs

```powershell
oi -p "fix the failing test"
```

The answer goes to stdout and activity goes to stderr. See the
[CLI page](/oi/docs/cli/) for flags and output formats.

## Check the setup

```powershell
oi doctor
```

`doctor` reports the store, shell, sandbox, model, credential source, catalog, and
logins.

## Next

- [CLI](/oi/docs/cli/): commands and flags.
- [Web UI](/oi/docs/web/): the browser client and the tunnel.
- [Configuration](/oi/docs/configuration/): files and environment variables.
