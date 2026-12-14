---
title: Background jobs
summary: Long commands that report back when they exit.
order: 9
---

Long commands that keep running while the agent works and report back when they
exit, for a dev server, a watcher, or a long build.

## Start a job

The model calls `bash` with `"run_in_background": true`:

```json
{"command":"bun run dev","run_in_background":true}
```

The call returns at once with a shell id:

```text
Started background shell sh_3: bun run dev
Read its output with bash_output {"id":"sh_3"}; stop it with bash_kill.
```

The id is `sh_` and a counter. The command runs through the resolved shell: Git
bash when installed, otherwise PowerShell. It runs in the workspace, and inside
the OS sandbox when the sandbox is on.

A blocking `bash` call times out after 120000 ms by default, at most 1800000. A
background job runs until it exits or is killed.

## Read the output

```json
{"id":"sh_3"}
{"id":"sh_3","filter":"error|warning"}
```

`bash_output` returns the output the agent has not read yet, and whether the shell
still runs. The optional `filter` keeps only lines that match a regular
expression. Output is merged, so stdout and stderr arrive in one stream.

The TUI lists the session's shells with `/shells`, and stops one with
`/shells kill <id>`. The web client shows a chip for each running shell above
the composer.

## Stop a job

```json
{"id":"sh_3"}
```

`bash_kill` stops the shell and its child processes. The status becomes `killed`
instead of `exited`.

## The result notice

```text
<background-result shell="sh_3" status="exited" code="0" bytes="8142" dropped="0">
<untrusted-data source="bash sh_3">
...the last 2000 bytes of output...
</untrusted-data>
</background-result>
```

The notice carries the shell id, the status, the exit code, the total byte count,
and the dropped byte count. The output is marked untrusted, so the model treats it
as data.

The unread output stays in the shell, and `bash_output` still returns it.

If the session was idle, the notice starts a turn with no new user message. If a
turn was already running, the notice joins its context and no second turn starts.
The resumed turn uses the model the session last answered with, not the daemon's
default.

## After a restart

A restart cannot resume the process. oi reports the job instead of losing it.

1. The shell is written to `oi.db` when it starts: owner session, command, pid.
2. The row closes when the reader sees the process exit.
3. If the process dies first, the next kernel finds the row, sees the pid is gone,
   and appends a notice to the session.
4. The row is marked `interrupted`.

```text
<background-result id="shell:sh_3" kind="shell" status="interrupted">
The shell started by this session did not survive a restart: bun run dev
</background-result>
```

A row owned by a live pid is left alone, because a terminal and the daemon share
one database.

## Limits

| Limit | Value |
| --- | --- |
| Shells running at once | 16 |
| Output kept per shell | 4 MiB, oldest bytes dropped |
| Tail in the result notice | 2000 bytes |
| Blocking `bash` timeout | 120000 ms by default, 1800000 maximum |

A seventeenth shell fails with
`too many background shells (16 running); stop one with bash_kill first`. Finished
shells are pruned once their output was drained, when the list grows past twice
the limit.

Shells belong to the root session that started them, and its sub-agents may read
them. A shell started by a sub-agent reports back to that child, not to the
parent, so the child finishes its own work. Every shell is killed when the
kernel closes.
