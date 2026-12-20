# Rewind

Rewind moves a session back to an earlier point. It puts your files back to their state at that point. Your next prompt starts a new branch from there.

```sh
oi log                     # the session's event tree
oi rewind <event>          # rewind to an event (or /rewind in the UI)
oi rewind <event> --force  # also overwrite files you changed since
oi rewind <event> --no-files   # move the conversation only
```

- oi tracks every `write` and `edit` call. This includes calls from sub-agents and Codemode.
- oi does not track changes from shell commands.
- If you edit a file after oi writes it, oi leaves the file alone and reports it. If you pass `--force`, oi overwrites the file.
- When you rewind onto another branch, oi reapplies that branch's changes.

## Checkpoints

A checkpoint is a saved copy of a session.

```sh
oi checkpoint export <session> session.json
oi checkpoint import session.json
```

A checkpoint holds the session, its sub-agents and the file snapshots. oi leaves out snapshots that contain secrets.
