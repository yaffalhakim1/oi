---
title: Getting started
summary: Install oi, connect a provider, and run a first turn.
order: 1
---

oi is a coding agent in one binary. It runs in a terminal, edits code on your
machine, and talks to the model you choose.

This page installs oi on Windows, connects a provider, and runs a first turn.
The [Android client](/oi/docs/android/) pairs with the same daemon.

## Install

Run this command in PowerShell:

```powershell
irm https://raw.githubusercontent.com/yaffalhakim1/oi/main/scripts/install.ps1 | iex
```

The script downloads the latest release for your CPU. It checks the SHA-256
checksum of each file, writes the launcher `oi.exe` to
`%LOCALAPPDATA%\Programs\oi`, and adds that folder to your user PATH. The real
binary for each version lives in the `versions` folder beside the launcher.

Open a new terminal and make sure that the command works:

```powershell
oi --version
```

| Variable | Effect | Default |
| --- | --- | --- |
| `OI_VERSION` | Install a pinned release, such as `0.7.5`. | Latest release |
| `OI_INSTALL_DIR` | Folder for `oi.exe`. | `%LOCALAPPDATA%\Programs\oi` |

The install script needs a published release. If the release has no Windows
asset, the download fails. Build from source instead.

Install Git for Windows to let the agent's `bash` tool run bash. Without Git
for Windows, the `bash` tool uses PowerShell.

## Build from source

On Windows, you need Zig 0.17.1 and Bun.

```powershell
bun install --cwd web-next
bun run --cwd web-next build
zig build -Doptimize=ReleaseFast
```

The web build writes `web-next/dist/index.html.gz`. The `zig build` step
embeds that file in the binary. If the file is missing, the binary serves a
page that says how to build the web UI.

The binary lands at `zig-out\bin\oi.exe`. Copy it to the install folder:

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

3. Connect a provider. Type `/provider`, pick a provider, and paste its API
   key. The key goes to your OS keychain. For a subscription, run
   `oi login codex` or `oi login grok` instead.

4. Choose a model. The default model is `anthropic/claude-opus-5-5`.

   ```text
   /model
   ```

5. Type a prompt and press Enter. Type `/help` to list every command and key.

`oi` prints the daemon address in a dim line above the terminal UI:

```text
[daemon http://127.0.0.1:4173/ · web UI: oi pair]
```

Type `/pair` in the terminal UI to get a browser link and a QR code for the
web UI.

## The daemon

`oi` starts a background daemon and leaves it running after the terminal
closes. The daemon serves the web UI and the HTTP API. A supervisor process
restarts the daemon when it exits or stops answering.

Check the daemon:

```powershell
oi service status
```

```text
http://127.0.0.1:4173
port 4173 · web on · tunnel on · disabled no
```

Start the daemon without the terminal UI:

```powershell
oi serve --daemon
```

Stop automatic starts:

```powershell
oi service set disabled true
```

The [Pairing and remote access](/oi/docs/pairing/) page describes the tunnel
and its limits.

## One shot runs

```powershell
oi -p "fix the failing test"
```

The answer goes to stdout and activity goes to stderr. The
[CLI page](/oi/docs/cli/) lists the flags and the output formats.

## Check the setup

```powershell
oi doctor
```

`oi doctor` reports the store, the shell, the sandbox, the model, the
credential source, the model catalog, the logins, and the loaded skills.

## Next

- [CLI](/oi/docs/cli/): commands and flags.
- [Terminal UI](/oi/docs/tui/): keys and slash commands.
- [Web UI](/oi/docs/web/): the browser client.
- [Android client](/oi/docs/android/): the phone app.
- [Configuration](/oi/docs/configuration/): files, keys, and environment
  variables.
