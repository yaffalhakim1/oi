# Platforms and limitations

oi runs on Linux (x64, arm64), macOS (arm64) and Windows (x64, arm64). The Linux binaries are fully static and run on any distribution.

On Linux and macOS, the `bash` tool uses `OI_SHELL` if set. Otherwise it uses `bash` from `PATH` (or `/bin/bash`). If `bash` is not installed, it falls back to `sh` (from `PATH` or `/bin/sh`).

## Windows

- The full-screen UI needs Windows Terminal, or conhost on Windows 10 and later.
- oi stores keys in Credential Manager as `oi:<name>`.
- The `bash` tool uses Git for Windows' bash if installed (or `OI_SHELL`). Otherwise it uses PowerShell.
- Windows has no OS sandbox yet. `sandbox: "require"` refuses to run shell commands or MCP servers, and the `explore` agent has no shell.
- Configuration and data live in `%USERPROFILE%\.config\oi` and `%USERPROFILE%\.local\share\oi`.
- Ctrl+Z does not suspend.

## Android

The Android client is a separate app, not part of the Windows binary. It requires Android 8.0 (API 26) or later. Download `oi-android.apk` from the release page and pair it with `oi pair`. See [`android/README.md`](../android/README.md) for the build steps and limits.

## Limitations

- Network is all or nothing. There is no per-host allowlist.
- Rewind only tracks `write` and `edit`, not files changed by shell commands. It only restores files inside the write roots.
- Images are sent as-is, up to 5 MB and 8000×8000 pixels. Pasting from the clipboard on Linux needs `wl-paste` or `xclip`.
- MCP has no sampling, elicitation, or resource templates. `subscriptions/listen` is supported. Ctrl+C does not interrupt an MCP request in flight.
- Plugins can start sub-agents with `oi.agents.spawn`. Codemode cannot start sub-agents.
- ACP v2 is still a preview spec and can change.
- The Seatbelt sandbox on macOS does not run in CI yet.
- Subscriptions are ChatGPT and Grok only (see [Providers](providers.md)). `oi usage` does not report Grok plans yet, and the Codex browser sign-in needs port 1455 free.
- Bedrock, Vertex, Azure OpenAI, and Claude Pro/Max or Copilot subscriptions are not supported.
