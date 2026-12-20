---
title: Background jobs
summary: Long commands that report back when they exit.
order: 10
---

A background job is a long command that keeps running while the agent works.
When the command exits, oi reports the result to the session. Use a background
job for a dev server, a watcher, or a long build.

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
bash when it is installed, otherwise PowerShell. The command runs in the
workspace, and inside the OS sandbox when the sandbox is on.

A blocking `bash` call times out after 120000 ms by default, and at most
1800000 ms. A background job runs until it exits or until something kills it.

## Read the output

```json
{"id":"sh_3"}
{"id":"sh_3","filter":"error|warning"}
```

`bash_output` returns the output that the agent has not read yet, and whether
the shell still runs. The optional `filter` keeps only the lines that match a
regular expression. Output is merged, so stdout and stderr arrive in one
stream.

The terminal UI lists the session shells with `/shells`, and stops one with
`/shells kill <id>`. The web client shows a chip for each running shell above
the composer. The HTTP API lists the jobs of a session at
`GET /v1/sessions/{id}/jobs`.

## Stop a job

```json
{"id":"sh_3"}
```

`bash_kill` stops the shell and its child processes. The status becomes
`killed` instead of `exited`.

## The result notice

```text
<background-result shell="sh_3" status="exited" code="0" bytes="8142" dropped="0">
<untrusted-data source="bash sh_3">
...the last 2000 bytes of output...
</untrusted-data>
</background-result>
```

The notice carries the shell id, the status, the exit code, the total byte
count, and the dropped byte count. The output is marked untrusted, so the model
treats it as data.

The unread output stays in the shell, and `bash_output` still returns it.

If the session was idle, the notice starts a turn with no new user message. If
a turn was already running, the notice joins its context and no second turn
starts. The resumed turn uses the model that the session last answered with,
not the daemon default.

## After a restart

A restart cannot resume a process. oi reports the job instead of losing it.

1. When the shell starts, oi writes it to `oi.db` with the owner session, the
   command, and the pid.
2. When the reader sees the process exit, the row closes.
3. If the process dies first, the next kernel finds the row, sees that the pid
   is gone, and appends a notice to the session.
4. The row is marked `interrupted`.

```text
<background-result id="shell:sh_3" kind="shell" status="interrupted">
The shell started by this session did not survive a restart: bun run dev
</background-result>
```

A row with a live pid is left alone, because a terminal and the daemon share
one database.

## Limits

| Limit | Value |
| --- | --- |
| Shells running at once | 16 |
| Output kept per shell | 4 MiB. The oldest bytes drop first. |
| Tail in the result notice | 2000 bytes |
| Blocking `bash` timeout | 120000 ms by default, 1800000 ms maximum |

A seventeenth shell fails with
`too many background shells (16 running); stop one with bash_kill first`.
Finished shells are pruned once their output is drained, when the list grows
past twice the limit.

Shells belong to the root session that started them. The sub-agents of that
session can read them. A shell started by a sub-agent reports back to that child, not to
the parent, so the child finishes its own work. Every shell is killed when the
kernel closes.
