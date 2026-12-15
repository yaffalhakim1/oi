# Windows update flow

Status: implemented in 0.6.16. The launcher design is the shipped flow.

## What fails today

`oi update` runs from `%LOCALAPPDATA%\Programs\oi\oi.exe`. Windows refuses to
rename or delete an executable while any process runs it. Three processes can
hold it:

| Holder | Holds the file | Ended by |
| --- | --- | --- |
| the updater itself | while `oi update` runs | exiting |
| `oi supervise` (the supervisor) | until it exits | the service stop |
| `oi serve` (the daemon) | until it exits | the service stop |

The 0.6.12 updater tries to rename the file from the process that runs it, so it
always fails with `FileBusy`, even with the daemon stopped.

0.6.15 adds a helper: the updater writes `oi.exe.new`, starts a copy of itself as
`oi __swap`, and exits. The copy stops the service, swaps, and starts the
service again. This worked on a test copy on port 4499 (0.6.13 to 0.6.14).

It does not work on the installed file. The swap ran twice and the version
stayed 0.6.12. The exact holder is not known yet, because the helper prints
nothing. Two candidates:

1. The stop is not ordered. The supervisor is killed, then the child, but the
   child may still hold the image when the rename loop starts, and the loop
   gives up after 10 seconds.
2. Another process holds the file: a second TUI, or the supervisor that
   `service restart` started again between the stop and the rename.

## How other tools do it

| Tool | Method |
| --- | --- |
| Chrome, VS Code | versioned app folders; a small stable updater swaps the pointer, never the running file |
| scoop | versioned folders plus a `current` junction and shims |
| rustup | one small proxy binary; versioned toolchains behind it |
| Deno, Bun | download to a temp file, then a helper swaps after the process exits |

The common rule: the file users run is not the file the update replaces.

## Recommended design: stable launcher, versioned binaries

The installed `oi.exe` becomes a small launcher that never changes during an
update. Real builds live in `versions\` and a pointer file names the current
one.

```
%LOCALAPPDATA%\Programs\oi\
  oi.exe              launcher (about 60 lines, changes rarely)
  current.txt         "0.6.16"
  versions\
    oi-0.6.16.exe
    oi-0.6.15.exe
```

```mermaid
sequenceDiagram
  participant U as user
  participant L as oi.exe (launcher)
  participant A as oi-0.6.16.exe
  participant S as supervisor
  U->>L: oi update
  L->>A: spawn with same args
  A->>A: download versions\oi-0.6.16.exe, verify sha256
  A->>A: write current.txt (temp + rename)
  A->>S: service restart
  S->>L: spawn oi.exe serve
  L->>A: newest file from current.txt
```

Launcher rules:

- Read `current.txt` next to itself. If it is missing or names a missing file,
  use the highest `versions\oi-*.exe`.
- Spawn that file with the same arguments and environment, wait for it, and exit
  with the same code.
- The launcher is never the file an update writes, so it is never busy during
  an update.

Update rules:

1. Download to `versions\oi-<version>.exe.part`, verify the SHA-256 from
   `checksums.txt`, then rename to `versions\oi-<version>.exe`.
2. Write `current.txt` through a temp file and a rename, so a crash leaves
   either the old or the new pointer.
3. Restart the service when it runs. The supervisor spawns the launcher instead
   of its own image, so the new child resolves `current.txt` and runs the new
   version. The supervisor itself may keep the old file; it holds no session
   state and is replaced by the next `oi service restart`.
4. Delete old `versions\oi-*.exe` files at startup, except the current file and
   the file this process runs. A busy file is skipped and retried next time.
5. Print one line: `oi 0.6.16 is installed; running sessions keep 0.6.15 until
   they restart`.

Supervisor change:

- `src/cli/supervise.zig` builds its child argv from its own path. Change it to
  spawn the launcher beside `current.txt` when one exists, else its own path.
  This keeps a running supervisor able to start a new version.

Installer change:

- `scripts/install.ps1` installs the launcher as `oi.exe`, the build as
  `versions\oi-<version>.exe`, and writes `current.txt`.
- The release workflow adds two launcher assets, `oi-launcher-windows-x64.exe`
  and `oi-launcher-windows-arm64.exe`, and their checksums.

Migration:

- 0.6.12 cannot update itself. One manual step installs 0.6.15 or later. After
  that, the new layout makes every later update ordinary.

## Cost and risks

| Risk | Mitigation |
| --- | --- |
| A new build target for the launcher | about 60 lines of Zig, no dependencies |
| Antivirus flags a small unsigned stub | sign the release, or keep the stub stable so it changes rarely |
| Old version files pile up | startup cleanup, one retry per run, skip busy files |
| A user runs a version file directly | it still works; only `current.txt` decides the default |
| The installer and workflow change | one PR, tested with a local install into a temp directory |

## Alternative: ordered stop, then one swap

Keep the single file, make the shutdown deterministic:

1. Add `oi service prepare-update`. The supervisor stops its child, removes its
   lock file, and exits. The child exits too.
2. The updater waits until both pids are gone, then renames `oi.exe` aside,
   renames `oi.exe.new` into place, and starts the supervisor.
3. Write a journal before each step so the next start can finish or undo a
   half-done swap.

This is smaller, but it still fails when any other oi process holds the file,
and it needs journal recovery. The launcher design removes that class of
failure instead of recovering from it.

## Immediate unblock

Run these three commands in PowerShell. The copy needs the service stopped, or
Windows keeps the file busy.

```powershell
oi service stop
Copy-Item "Y:\Learn\Zig\oi\.bootstrap\oi-0.6.15.exe" "$env:LOCALAPPDATA\Programs\oi\oi.exe" -Force
oi service start
```

If the copy fails, `Get-Process oi | Select-Object Id,Path` names the holder.
Close it and repeat the copy.

## What shipped

- `src/launcher.zig`: the stable launcher.
- `src/cli/update_versions.zig`: the layout, the version file, the pointer and
  cleanup.
- `src/cli/update.zig`: picks the versioned flow when the layout exists, and
  keeps the single-file helper for old installs.
- `src/cli/supervise.zig`: starts the launcher, so a new child reads
  `current.txt`.
- `scripts/install.ps1` and `.github/workflows/release.yml`: install and publish
  the launcher.

Checked on a local layout on port 4500: a launcher ran 0.6.16, `oi update`
against a local release server wrote 0.6.17 and flipped the pointer, a service
restart ran 0.6.17, and the next start removed the 0.6.16 file. No `FileBusy`.
