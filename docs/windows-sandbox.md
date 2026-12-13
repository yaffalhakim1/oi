# A Windows sandbox for shell children

Status: **not implemented.** The mechanism below is proven on this machine, so
the remaining work is integration, not research. Until it lands, `sandbox: on`
does nothing on Windows and the permission gate is the only barrier.

## What was tried, and what it did

A non-elevated process created a restricted token with two flags and spawned a
child with it:

1. `OpenProcessToken` for the current process, asking for assign-primary,
   duplicate and query.
2. `AllocateAndInitializeSid` for `S-1-5-12`, the built-in RESTRICTED code SID.
3. `CreateRestrictedToken` with `DISABLE_MAX_PRIVILEGE | WRITE_RESTRICTED`,
   passing that SID in the restricting list.
4. `CreateProcessAsUserW` with the new token.

`WRITE_RESTRICTED` is the useful half. It does not cut reads. It makes every
write access check fail unless the object grants access to one of the restricting
SIDs, so the child can read what you can read and write only where you say.

Measured, on Windows 11, from a normal user account, no UAC prompt:

| Action | Result |
| --- | --- |
| `CreateRestrictedToken` | succeeded |
| `CreateProcessAsUserW` | succeeded |
| `cmd /c echo hi > in.txt` in the granted folder | exit 0, file written |
| `cmd /c type in.txt` | exit 0, contents printed |
| `cmd /c echo hi > C:\Windows\Temp\out.txt` | exit 1, "Access is denied" |
| `cmd /c echo hi > %USERPROFILE%\out.txt` | exit 1, "Access is denied" |
| `icacls <folder> /grant *S-1-5-12:(OI)(CI)M` | succeeded |
| `icacls <folder> /remove *S-1-5-12` | succeeded |

So the shape is: grant the restricted SID on the folders the turn may write,
spawn every shell and stdio MCP child with the restricted token, and drop the
grant when the turn ends.

## What it covers, and what it does not

Covers: writes outside the granted folders, including a shell redirection, a
`git clone`, a package manager, or any child of a child. The kernel enforces it,
so a confused agent cannot talk its way past it.

Does not cover: reads. A restricted child can read anything your account can
read, including `.ssh`, unless the filesystem ACLs already deny it. The gate's
credential-store denial stays in place and stays important.

Does not cover: network. Blocking egress per process needs Windows Filtering
Platform and an elevated helper, or a firewall rule installed once with admin.
That is a separate piece of work, and `sandbox.zig` should keep saying "fs
only" on Windows until it exists.

Does not cover: `%TEMP%`. A child that cannot write temp breaks most toolchains,
so the temp directory has to be granted too. That means writes anywhere under
`%TEMP%` are allowed, which is narrower than your profile but not narrow.

The SID is shared: any process on the machine holding the same restricted SID
can write to the granted folders. That is acceptable for a single-user machine
and it is why the grant is removed when the turn ends.

## Integration plan

1. `sandbox.zig`: report `windows` as available when the token call succeeds,
   and describe it as "restricted token (fs write only)".
2. `wrap()`: on Windows, re-exec `oi __sandbox <policy> -- <cmd>` the way the
   Linux path already does, so one code path handles both platforms.
3. `sandbox.main`: on Windows, create the token, `CreateProcessAsUserW` the
   command with `STARTF_USESTDHANDLES` pointing at the helper's inherited
   handles, wait, and return the child's exit code.
4. ACL lifecycle: grant `S-1-5-12:(OI)(CI)M` on the workspace and on a
   per-session temp folder before the first spawned child, and remove it when
   the session closes. Run `icacls` through `std.process.Child`, so the ACL code
   stays readable and auditable.
5. Tests: extend `tests/e2e.sh` with a Windows leg that proves a write inside
   the workspace succeeds and a write to `%USERPROFILE%` fails, the same shape as
   the Landlock assertions.
6. Docs: `SECURITY.md`, `site/src/content/docs/permission-rules.md`, and the
   sandbox line in `oi doctor`.

Until step 4 lands, do not advertise `sandbox: on` as containment on Windows.
