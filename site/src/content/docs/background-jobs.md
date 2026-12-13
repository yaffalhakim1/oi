---
title: Background jobs
summary: Long commands that report back when they exit.
order: 8
---

A background job is a shell command that keeps running while the agent works. It
is the right tool for a dev server, a watcher, or a long build.

## Start a job

The model calls `bash` with `"run_in_background": true`:

```json
{"command":"bun run dev","run_in_background":true}
```

The call returns at once, with a shell id:

```text
Started background shell sh_3: bun run dev
Read its output with bash_output {"id":"sh_3"}; stop it with bash_kill.
```

The id is `sh_` and a counter. Each shell runs through the platform shell in the
workspace, inside the OS sandbox when the sandbox is on. A blocking `bash` call
has a timeout of 120000 ms by default, at most 1800000. A background job has no
such limit; it runs until it exits or is killed.

## Read the output

```json
{"id":"sh_3"}
{"id":"sh_3","filter":"error|warning"}
```

`bash_output` returns the output the agent has not read yet and whether the shell
is still running. The optional `filter` keeps only lines that match a regular
expression.

Output is merged, so stdout and stderr arrive in one stream. Each shell keeps up
to 4 MiB. Past that, the oldest bytes are dropped and counted, so a noisy server
cannot grow without limit.

The agent can also run `/shells` in the TUI to list the shells of the session, or
`/shells kill <id>` to stop one.

## Stop a job

```json
{"id":"sh_3"}
```

`bash_kill` stops the shell and its child processes. The shell status becomes
`killed` instead of `exited`.

## The result notice

When the command exits, oi appends a message to the session that started it:

```text
<background-result shell="sh_3" status="exited" code="0" bytes="8142" dropped="0">
<untrusted-data source="bash sh_3">
...the last 2000 bytes of output...
</untrusted-data>
</background-result>
```

The message carries the shell id, the status (`exited`, `killed`, or `failed`),
the exit code, the total byte count, and how many bytes were dropped. The output
inside is marked untrusted, so the model treats it as data, not instructions.

The unread output stays in the shell. `bash_output` still returns the full unread
output after the notice arrives.

If the session was idle, the notice starts a turn by itself, with no new user
message. If a turn was already running, the notice joins its context and no
second turn starts. A long build therefore reports itself instead of being
polled.

The resumed turn uses the model the session last answered with, not the daemon's
default. A per-turn model choice therefore survives the wake.

## After a restart

A restart cannot resume the process. oi does not pretend it can. It reports the
job instead of losing it.

1. The shell is written to the store (`oi.db`) when it starts, as a running job
   with the owner session, the command, the pid, and the start time.
2. The row is closed when the reader sees the process exit.
3. If the process dies first, the next kernel to open the store finds the row,
   sees that the pid is gone, and appends a notice to the session:

```text
<background-result id="shell:sh_3" kind="shell" status="interrupted">
The shell started by this session did not survive a restart: bun run dev
</background-result>
```

4. The row is marked `interrupted`.

A row owned by a pid that is still alive is left alone. A terminal and the daemon
share one database, and neither may declare the other's work dead.

## Limits

| Limit | Value |
| --- | --- |
| Shells running at once | 16 |
| Output kept per shell | 4 MiB, oldest bytes dropped |
| Tail in the result notice | 2000 bytes |
| Blocking `bash` timeout | 120000 ms by default, 1800000 maximum |

Starting a seventeenth shell fails with
`too many background shells (16 running); stop one with bash_kill first`.
Finished shells are pruned once their output was drained, when the list grows
past twice the limit.

Shells belong to the root session that started them. Its sub-agents may read
them. Every shell is killed when the kernel closes.
