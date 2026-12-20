---
title: Web UI
summary: The browser client, the session list, and the composer.
order: 4
---

The binary carries a browser client and serves it from the same daemon that
answers the API. The client shows the live transcript, approvals, questions,
artifacts, sub-agent chips, and the prompt queue. It has dark and light
themes. On a phone, Enter inserts a newline and the send button sends.

## Access

`oi` starts the daemon, and the daemon serves the UI by default on port 4173.
A supervisor process restarts the daemon when it exits or stops answering, so
a phone connection recovers on its own. Check the address:

```powershell
oi service status
```

```text
http://127.0.0.1:4173
port 4173 · web on · tunnel on · disabled no
```

`oi` also prints the address when it starts the daemon, in a dim line above
the terminal UI:

```text
[daemon http://127.0.0.1:4173/ · web UI: oi pair]
```

Open the address with the secret as the token:

```text
http://127.0.0.1:4173/#token=<secret>
```

The secret is in the data folder:

```powershell
Get-Content "$env:USERPROFILE\.local\share\oi\secret"
```

The page reads the token from the address fragment, then removes the fragment
from the address bar. The token goes to the server once in a `POST
/auth/session` call. The server answers with an HttpOnly session cookie, and
the browser never stores the raw token again. The cookie lasts 400 days.

| Setting | Default | Effect |
| --- | --- | --- |
| `port` | 4173 | The HTTP port. |
| `web` | on | Serve the browser client. |
| `tunnel` | on | Attach the tunnel when `<data>\tunnel\` holds an identity. |
| `disabled` | no | Let `oi` and `oi pair` start the daemon. |

## Pair a device

```powershell
oi pair
```

The command starts the daemon when needed. It mints one code per link and
prints one local link, one link per public address, and a QR code. Each link
has its own code. Opening a link in a browser sets a session cookie and loads
the UI. Each code works for 5 minutes. Opening the local link leaves the
remote code unused. See [Pairing and remote access](/oi/docs/pairing/) for the
QR payload, the code lifetime, and the routes.

Inside the terminal UI, `/pair` prints the links and the QR code without
leaving the session. It uses the daemon that is already running, so start one
with `oi service start` first if `/pair` reports that none runs. `/pair` uses
one shared code for its links. Run `oi pair` in a shell when you need one code
per link.

The Android app uses the same pairing step. Scan the QR code with the phone
camera, or open the link on the phone. The [Android client](/oi/docs/android/)
page covers the app.

## Remote access

`--tunnel` attaches to a relay only when `<data>\tunnel\` already holds an
identity. No command in this build creates an identity. On a fresh machine the
daemon stays local, which is why the settings can say `tunnel on` and still
show no public URL.

For remote access today, use a VPN or a tunnel that you already trust:

```powershell
oi service stop
oi serve --daemon --web --host 0.0.0.0 --allow-host <machine>.<tailnet>.ts.net
```

Open `http://<vpn-address>:4173/#token=<secret>` on the phone, or run `oi pair`
for a link and a QR code that already contain the address. The secret is
always required off loopback. `--host 0.0.0.0` keeps loopback working, so
health checks still find the daemon. Pass `--allow-host` for a DNS name. IP
literals are accepted without it. Cloudflare Tunnel works the same way.

The identity layout, and what attaching does when an identity exists, is on the
[Pairing and remote access](/oi/docs/pairing/#remote-access) page.

## Configure

```powershell
oi service set port 8090
oi service set web off
oi service set tunnel off
oi service start
```

A change restarts a running daemon when its flags differ. If the daemon
is stopped, `oi service start` applies the saved settings.

`oi service set web off` serves the API only. `oi service set tunnel off` keeps
the UI and the API on the local machine.

## Standalone

`oi serve --web --tunnel` runs the same daemon in the foreground, with the
flags on the command line instead of the service settings.

```powershell
oi serve --web --tunnel
```

```text
oi serve: http://127.0.0.1:4173  (token <secret>, also in <data>\serve.json)
  OpenAPI: GET /openapi.json · stream: GET /events · prompt: POST /session/{id}/prompt
  API:     http://127.0.0.1:4173/v1  (Basic user "oi", password in <data>/secret)
  web UI:  http://127.0.0.1:4173/#token=<secret>
```

Add `--port N` for another port, or `--host` to listen on the network. A bare
`--host` uses `0.0.0.0`. A concrete `--host <ip>` also keeps serving loopback,
so the local bookmark keeps working. Listening beyond loopback needs the token,
and plain HTTP shows the token to the network. Prefer the tunnel or a private
network.

## Authentication

The browser gets a session cookie from a pair link or from the `#token=`
fragment. Other HTTP clients send the secret: Basic with user `oi`, Bearer, or
`?auth_token=`. The [HTTP API](/oi/docs/api/) page lists all four forms, the
error shape, and the limits.

```powershell
$secret = Get-Content "$env:USERPROFILE\.local\share\oi\secret"
curl.exe -s -u "oi:$secret" http://127.0.0.1:4173/v1/info
```

A device token can be revoked without rotating the secret. See
[Pairing and remote access](/oi/docs/pairing/#devices-and-revocation).

## Sidebar and sessions

The sidebar lists sessions, grouped by project folder. `New Chat` opens the
home page to start a session in the chosen project. `Find session` opens a
dialog that lists recent sessions, newest first.

Each row in the finder shows the session title, its folder, and its age, such
as `now`, `5m`, `2d`, or a date. A session with no title reads `Untitled`.
Type to filter by title or folder. `Up` and `Down` move, `Enter` opens the
choice, and `Escape` closes the dialog.

The sidebar marks the open session, and the dialog marks it `Current`. A
session with a running turn shows a busy dot. A session that waits for an
approval shows a waiting dot. The sidebar footer shows the version and a live
status dot: `Live` or `Reconnecting`.

## The header

The header stays at the top of the screen while the transcript scrolls. It
shows the session title, its folder, the current git branch, and four buttons:
`Artifacts`, `Reload session`, `Export checkpoint`, and `Copy session id`.

`Artifacts` opens the artifact panel for the session. `Reload session` reads
the transcript from the server again. `Export checkpoint` downloads a
checkpoint file. `Copy session id` copies the id to the clipboard.

## Settings

The gear button in the sidebar footer opens the `Settings` dialog. The dialog
has two preferences:

- The theme, `Light` or `Dark`.
- `Show token usage`, which shows the token and cost line under each turn.

The preferences are saved in this browser and stay after a refresh. `Done`
closes the dialog.

## Composer

The composer holds the message field and its actions. The picker row below the
field selects the agent profile, the model, the effort, and fast mode for the
session. What a send does depends on whether a turn is running.

| Key | Idle | A turn runs |
| --- | --- | --- |
| `Enter` | Sends the prompt and starts a turn. | Steers that turn. The model reads the text at its next step. |
| `Ctrl+Enter` (or `Cmd+Enter`) | Sends the prompt. | Queues the text for the next turn. |
| `Shift+Enter` | Inserts a newline. | Inserts a newline. |

A steer appears at the end of the transcript as a muted bubble marked
`Pending`. The mark goes away when the next step starts. If the turn ends
before it reads the text, the server starts the text as the next turn. A
pending steer has `Queue` and `Remove` actions.

A queued prompt waits in a panel above the composer. The queue lives on the
server, so a reload keeps it, and the daemon starts the oldest prompt by itself
when a turn ends. Stopping a turn counts: the next queued prompt starts when
the cancelled turn ends. Each row has three actions.

| Action | What it does |
| --- | --- |
| `Steer` or `Send` | Removes the row from the queue and steers the running turn. When no turn runs, it starts one. |
| `Edit` | Removes the row from the queue and puts its text back into the composer. |
| The close button | Removes the row from the queue. The text is not sent. |

The composer has two attach buttons: one for images and one for other files.
`Upload a file` stores the file on the oi machine and inserts an `@path`
mention. You can also paste an image, drop files on the composer, or type `@`
to mention a file or folder. Type `/` to open the command list.

On a phone, `Enter` inserts a newline and the send button sends. The send
button steers the turn while one runs, and a stop button cancels the turn.

## Turn foot

Each finished turn ends with a foot line. The foot names the model beside the
token usage: input tokens, output tokens, and the cost in dollars. The model is
the name from the catalog, or its id when the catalog has no name. When the
token usage preference is off, the foot keeps the model name and the stop
reason.

## Approvals and questions

When a tool call needs approval, a card sits above the composer. The card
shows the tool, the summary, and either a file diff or the command. Press `Allow` to run the call once. Press `Reject` to stop it. Press
`Always allow` to save a project rule when a reusable rule fits the call. A sub-agent approval shows
the agent name on the card.

When the model calls the `question` tool, a card sits above the composer with
one field per question. Pick an option or type an answer, then send it. You can
also dismiss the question with an optional message for the model.

## Artifacts

The `artifact` tool creates reviewable results: plans, walkthroughs, diffs,
diagrams, images, HTML, and text. The header's `Artifacts` button opens the
artifact panel. The panel lists the session's artifacts, and the viewer shows
the current version with a version selector, comments, and review actions.

A plan or walkthrough waits as `pending_review` when the tool sets
`review: true`. Press `Approve and continue` to tell the session to go on, or
`Request changes` to add a note and send the request back. You can select lines
in a diff or text artifact to leave a comment. An unsubmitted comment can be
deleted before you send a review.

Render HTML and SVG artifacts only in a sandboxed frame. The client renders
them that way itself.

## Sub-agents

A session with running sub-agents shows one chip per child above the composer.
The chip shows the profile name and the state, such as `explore` and
`running`.

| State | Meaning |
| --- | --- |
| `running` | The child is working now. |
| `completed` | The child finished its work. |
| `cancelled` | The child stopped before it finished. |
| `error` | The child failed. |

Click a chip to open the child's own transcript. When more than three children
run, the last chip shows `+N`, where N is the number of hidden chips. Click it
to show them all, or click `−` to hide them again. A finished child stays in
the transcript as its report.

## Background jobs

A running background shell shows a chip above the composer with the shell id,
the command, the state, and the age. The chip follows the job list from the
server. `/shells` in the terminal UI, and the `bash_output` and `bash_kill`
tools, show and stop the same jobs. See
[Background jobs](/oi/docs/background-jobs/).
