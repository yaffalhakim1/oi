# Getting started

## Install

On Windows, install the newest release with PowerShell:

```powershell
irm https://raw.githubusercontent.com/yaffalhakim1/oi/main/scripts/install.ps1 | iex
```

The script downloads the newest Windows build. It makes sure that the checksum matches, and installs the launcher in `%LOCALAPPDATA%\Programs\oi`.

To build from source, clone the repository and run:

```sh
git clone https://github.com/yaffalhakim1/oi
cd oi
bun install --cwd web-next
bun run --cwd web-next build
zig build -Doptimize=ReleaseFast
```

The binary lands in `zig-out/bin/oi.exe` on Windows or `zig-out/bin/oi` on Linux and macOS. Zig 0.17.1 and Bun are required.

## Android client

The Android client is in [`android/`](../android/README.md). Download `oi-android.apk` from the [latest release](https://github.com/yaffalhakim1/oi/releases/latest). Install it on a phone with Android 8.0 (API 26) or later. To pair a phone, run `oi pair` on the computer. Scan the QR code, or enter the server URL and token in the app.

A release that changes only the server or the web client has no new APK. Use the newest release that carries `oi-android.apk`.

## First run

Run `oi`. Type `/provider`, pick a provider, and paste its API key. The key goes to the OS keychain (the system credential store), or to a private file on a machine without one. If a provider API key environment variable is set, oi uses it too. See [Providers](providers.md).

If you have a ChatGPT or Grok subscription, run `oi login codex` or `oi login grok`. Then pick a `codex/` or `grok/` model.

The default model is `anthropic/claude-opus-5-5`. Switch with `/model` or `-m provider/model`.

## Usage

```sh
oi                              # interactive terminal UI
oi -c                           # continue the latest session in this directory
oi --no-save                    # ephemeral session (in-memory only, nothing saved to disk)
oi -p "fix the failing test"    # one-shot: answer on stdout, activity on stderr
oi --prompt-file prompt.txt     # one-shot: read the prompt from a file (or - for stdin)
oi doctor                       # check sandbox, model and credentials
```

In the UI:

- `/` opens the command menu. `/help` lists every command and key.
- `@` attaches a file or folder. Ctrl+V pastes an image.
- Shift+Tab cycles the permission mode. Approval prompts take one key: `y` allow, `a` always allow, `n` deny.
- Esc twice cancels the running turn. Ctrl+D exits.
- Alt+Enter or Ctrl+J inserts a newline.
- Terminals that support OSC 7501 (a terminal status report) show the oi state: working, waiting on an approval, done, or failed. The report has one entry per sub-agent. If a terminal sets `OSC7577_TOKEN`, it can reopen the session after a restart (OSC 7577). Quitting with Ctrl+D tells the terminal not to reopen the session. The `--no-save` flag suppresses terminal resume reporting.

oi adds `AGENTS.md` from the workspace and from `~/.config/oi/` to the system prompt.

## Scripting

The `oi -p` command and the `oi --prompt-file <path>` command accept `--output-format text|json|stream-json`. With `--prompt-file`, the value `-` reads the prompt from stdin. The `json` format prints one result object when the turn ends. The `stream-json` format prints one object per line for each update, then the result.

The `--image FILE` flag sends images with the prompt. The `--no-save` flag runs without saving session or prompt history to disk. The `-y` flag turns on auto mode. The `--yolo` flag approves every call without review.

## Next

- [Configuration](configuration.md) and [Permissions](permissions.md)
- [Prompts, commands and skills](prompts.md)
- [Rewind](rewind.md): `oi log`, `oi rewind`, checkpoints
- [MCP](mcp.md) and [Integrations](integrations.md): `oi rpc`, `oi serve`
- [Android client](../android/README.md) and [mobile client contract](mobile-client-contract.md)
