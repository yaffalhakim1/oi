---
title: Getting started
summary: Install the binary, add a provider, and run your first turn.
order: 1
---

## Requirements

- Zig 0.17.1.
- Bun, for the web client.
- A C compiler.

SQLite and quickjs-ng are vendored, so Zig compiles them.

## Build from source

```sh
git clone https://github.com/yaffalhakim1/oi
cd oi
bun install --cwd web
bun run --cwd web build
zig build -Doptimize=ReleaseFast
```

The web build writes `web/dist/index.html.gz`. `zig build` embeds that file when
it exists. Without it, the binary serves a page that says how to build the web UI,
so Zig alone still builds oi.

The binary lands in `zig-out/bin/oi`. Put it on your PATH. On Windows:

```powershell
copy zig-out\bin\oi.exe "$env:LOCALAPPDATA\Programs\oi\oi.exe"
```

## First run

Run `oi` in a project directory. The terminal UI opens with an empty session.

```sh
cd ~/src/app
oi
```

Type `/provider`, pick a provider, and paste its API key. oi stores the key in
your OS keychain. On a machine without a keychain it writes the key to a private
file and tells you so.

With a ChatGPT or Grok subscription, use `oi login` instead:

```sh
oi login codex      # or: oi login grok
oi login codex --device   # on a remote or headless machine
```

`--device` prints a URL and a one-time code to enter on another device.

## Choose a model

The default model is `anthropic/claude-opus-5-5`. Models are named
`provider/model`.

```
/model                      pick a model from a list
/model openai/gpt-6.2-sol   set one directly
oi -m codex/gpt-6.2-sol     set one for a single run
```

`/effort` and `--effort` set the reasoning effort. oi clamps the level to the
levels the model supports. A model change and an effort change each draw a
divider in the transcript.

## The daemon

When you run `oi` interactively, oi starts a background daemon unless the service
is disabled. The UI prints the address as a dim line:

```text
[daemon http://127.0.0.1:4173/]
```

The daemon keeps serving after the terminal closes. Start it without the UI:

```sh
oi serve --daemon
```

Check it:

```sh
oi service status
```

`status` prints the URL when the daemon answers, or `stopped`, then one settings
line:

```text
port 4173 · web on · tunnel on · disabled no
```

## One shot runs

```sh
oi -p "fix the failing test"
oi --prompt-file prompt.txt --output-format json
```

The answer goes to stdout and activity goes to stderr. See the
[CLI page](/oi/docs/cli/) for every flag and output shape.

## Check the setup

```sh
oi doctor
```

`doctor` reports the store, shell, sandbox, permission mode, model, endpoint,
credential source, catalog, logins, and loaded skills.

## Next

- [CLI](/oi/docs/cli/): commands, flags, and one shot prompts.
- [TUI](/oi/docs/tui/): keys and slash commands.
- [Configuration](/oi/docs/configuration/): every file and environment variable.
