# Getting started

## Install

On Windows, install the newest release with PowerShell:

```powershell
irm https://raw.githubusercontent.com/yaffalhakim1/oi/main/scripts/install.ps1 | iex
```

The script downloads the newest Windows build, checks its checksum, and installs the launcher in `%LOCALAPPDATA%\Programs\oi`.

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

The Android client is in [`android/`](../android/README.md). Download `oi-android.apk` from the [latest release](https://github.com/yaffalhakim1/oi/releases/latest) and install it on a phone with Android 8.0 (API 26) or later. Run `oi pair` on the computer and scan the QR code, or enter the server URL and token in the app. The release page has no new APK when a release only changes the server or web client. Use the newest release that carries `oi-android.apk`.

## First run

Run `oi`, type `/provider`, pick a provider and paste its API key. The key is stored in your OS keychain, or in a private file on a machine without one. Provider API key environment variables work too; see [Providers](providers.md).

With a ChatGPT or Grok subscription, run `oi login codex` or `oi login grok` instead, then pick a `codex/` or `grok/` model.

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
- Terminals that support it show oi's state (OSC 7501): working, waiting on an approval, done or failed, with one entry per sub-agent. A terminal that sets `OSC7577_TOKEN` can also reopen the session after it restarts (OSC 7577). Quitting with Ctrl+D tells it not to, and `--no-save` suppresses terminal resume reporting.

`AGENTS.md` in the workspace (and in `~/.config/oi/`) is added to the system prompt.

## Scripting

`oi -p` (or `oi --prompt-file <path>`, with `-` to read from stdin) takes `--output-format text|json|stream-json`. `json` prints one result object when the turn ends; `stream-json` prints one object per line for each update, then the result. `--image FILE` sends images with the prompt, `--no-save` runs without saving session or prompt history to disk, `-y` turns on auto mode, and `--yolo` approves every call without review.

## Next

- [Configuration](configuration.md) and [Permissions](permissions.md)
- [Prompts, commands and skills](prompts.md)
- [Rewind](rewind.md): `oi log`, `oi rewind`, checkpoints
- [MCP](mcp.md) and [Integrations](integrations.md): `oi rpc`, `oi serve`
- [Android client](../android/README.md) and [mobile client contract](mobile-client-contract.md)
