# Security

oi runs a coding agent on your own machine. It reads and writes files, runs
commands, and answers HTTP on a loopback port. This file states what that costs
you, what protects you, and where the protection stops.

This fork supports Windows. Linux and macOS compile but are not tested. Treat
them as unsupported for anything that matters to you.

## Threat model

oi assumes one user on one machine. It is not a multi-tenant service. Do not
run one daemon for several people.

The model is sometimes wrong and sometimes steerable. Text from the web, from a
file, from an MCP server, or from a tool result can push it toward an action
that you did not choose. Prompt injection is the normal case, not the exotic
one.

A token is a full-power credential. A holder of the secret or of a paired device
token can read and write your whole workspace, run commands, and start turns.
Treat the token like an SSH key, not like a session cookie.

## Layers

| Layer | Stops | Weak spot |
| --- | --- | --- |
| Permission gate | tool calls before they run, by rule and mode | in auto mode it is a model's judgement |
| OS sandbox | shell children, filesystem and network | Linux only, and off by default |
| Exposure controls | who reaches the API, and with what credential | a token is not scoped |

## What is enforced

oi refuses both reads and writes of credential stores in every permission mode,
including yolo. The list is `.ssh`, `.aws`, `.gnupg`, `.config/gh`, `.docker`,
`.kube`, `.password-store`, and `.local/share/keyrings`.

oi protects its own configuration the same way. A repository therefore cannot
approve its own hooks by shipping a configuration file. The end-to-end suite
checks that case.

Sub-agents get narrowed write roots. A sub-agent cannot leave its directory
because its parent can.

oi redacts tool output at the gate before the output can re-enter the model. A
checkpoint export applies redaction again, so a session file does not carry a
key that was printed into a tool result. oi also frames tool output as untrusted
data. The frame gives the model a reason to treat the output as text, not as
orders.

oi applies saved rules in this order: deny, ask, allow. In auto mode a reviewer
model judges the call. If the reviewer fails or answers unreadably, it blocks
nothing by itself. After three blocks in a row or twenty in a session, oi hands
the next call to you.

The sandbox has three settings. `off` runs hooks, shell and stdio MCP children
without a sandbox. `on` uses the OS sandbox when the kernel has one and warns
when it does not. `require` refuses to run shell or MCP children without a
sandbox. On Linux the sandbox is Landlock, with filesystem and network limits
from ABI v4.

HTTP exposure needs the secret on loopback too, not only on the network. The web
page loads without auth. Every API call answers 401 without the secret or a
session token. The token arrives in the URL fragment, so it never reaches the
server in a request or a Referer header. The page exchanges that token for an
HttpOnly session cookie with `SameSite=Lax` (and `Secure` over the tunnel). The
page also removes any old localStorage token. `X-Frame-Options: DENY` and a
`frame-ancestors` policy refuse frames. Origin checks refuse cross-origin
requests. The page sends a strict CSP with hashes for its inline scripts.
Mermaid diagrams render inside a sandboxed iframe with an opaque origin. API
responses send `Cache-Control: no-store`.

Pair codes expire in 300 seconds. At most 1000 codes are outstanding, and a code
accepts at most 8 redemptions. New `links[].code` values are bound to the host
of their link. The top-level `code` stays unbound for the QR payload and older
clients. A browser that already holds a valid session cookie is redirected
without spending a use. `POST /v1/pair` requires the server secret, not a paired
device token. Device tokens are HMAC tokens, recorded by hash, named per device,
and revocable with `oi tokens revoke <id>` without rotating the secret.

The tunnel claims a route derived from the tunnel token, not the bare tunnel
host name. The public name therefore does not appear in certificate transparency
logs under a guessable host. The apex host is refused.

oi stores artifacts as SQLite metadata plus content-addressed files. The content
endpoint always answers `application/octet-stream` with `nosniff` and an
attachment disposition, so a browser never runs artifact HTML or SVG from the
API. The web client renders HTML only in a sandboxed blob iframe with a strict
CSP. The Android client renders HTML in a WebView with network, file and content
access blocked (SVG runs as an image with JavaScript disabled). The artifact
tool imports a path only after the read permission gate and the credential store
checks. Artifact bodies are capped at 16 MiB. Each kind has a content limit, and
blob reads are capped at 10 MiB. Blob paths accept only 64 hex hash characters.

Background jobs do not resume after a restart. A restart reports a job as
interrupted. It does not run a command that you did not ask for again.

## What is not protected

Windows has no OS sandbox here. Off Linux, `sandbox.zig` reports "none
(unsupported OS)", and the default is `off`. On Windows the only barrier between
the model and your files is the permission gate. `bash` runs with your full
rights, including network access. A proven design for a Windows sandbox is
written down in [docs/windows-sandbox.md](docs/windows-sandbox.md), but it is not
integrated yet.

Auto mode is judgement, not proof. The reviewer reads intent and can be wrong,
including when an attacker wrote the content that it judges.

A token has no scope. oi cannot limit one token to reading. Revoking a device is
per device and all or nothing.

There is no rate limit or lockout on the auth surface. The secret is 128 bits,
so guessing is not the practical risk. A stolen token is. A browser cookie lives
400 days.

The web page is served without auth on loopback. Any local process can load it.
The API still needs the secret. The page therefore leaks the app and its
version, not your data.

Hooks, plugins and MCP servers run with the authority of the kernel. Project
hooks need approval, but an approved hook is unconfined on Windows. Plugins run
in the in-process JS engine. An MCP server is a separate process with your
rights, and its output is a prompt-injection channel.

Rules are in-process policy, not a kernel boundary. Deny rules, write roots,
read-only mode and the credential list all depend on the path handling of oi. A
normalization bug, `..`, a symlink, or a Windows `\\?\` path is a bypass. The
Windows path handling has not been fuzzed.

Redaction covers known secret shapes. A key format that oi does not know passes
through. Anything that the model writes into a file or a commit is outside
redaction.

## Running it more carefully

On Linux, where a sandbox exists:

```json
{ "sandbox": "require" }
```

On Windows that setting refuses to run shell and MCP children. Choose the mode
instead:

```json
{ "permission_mode": "ask" }
```

Review what is exposed:

```powershell
oi service status          # port, web, tunnel
oi service set tunnel off  # no public route
oi service set web off     # API only
oi tokens                  # paired devices; revoke what you do not use
```

Keep provider keys in the keychain with `oi secret set`, not in a shell profile.
Never put the API secret in a prompt, an issue, or a screenshot.

Run untrusted repositories in a separate OS user account or a virtual machine.
On Windows there is no sandbox to fall back on.

## Reporting

Open a private advisory at
<https://github.com/yaffalhakim1/oi/security/advisories/new>. Do not open a
public issue for a vulnerability.

Include the output of `oi --version`, your platform, and the smallest
reproduction that you have. A path that bypasses a deny rule, an auth bypass, a
tunnel exposure, or a secret that reaches a log are all in scope. There is no
bounty. This fork is maintained in spare time.

## Not a vulnerability

- The agent did something you approved, in any mode.
- The agent did something in `yolo` mode. That is the point of that mode.
- An attacker who already has your account, your token, or your keyboard.
- A model answering badly in a way that does not cross a permission boundary.

This file describes the code at the commit that you are reading. It is a
description, not a guarantee. The authoritative behaviour lives in
`src/gate.zig`, `src/sandbox.zig`, `src/serve.zig`, `src/api/auth.zig` and
`src/api/tokens.zig`.
