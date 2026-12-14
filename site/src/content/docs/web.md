---
title: Web UI
summary: The browser client, pairing, and the tunnel.
order: 4
---

The binary carries a browser client and serves it from the same daemon that
answers the API: steering a running turn, a prompt queue, Mermaid diagrams, dark
and light themes, an agent picker, sub-agent chips, and a composer that treats
Enter as a newline on phones.

## Access

`oi` starts the daemon, and the daemon serves the UI by default on port 4173.
The daemon is supervised: `oi pair`, `oi service start` and `oi` start
`oi supervise`, which restarts the daemon when it exits or stops answering, so
a phone connection recovers on its own. Check the address:

```powershell
oi service status
```

```text
http://127.0.0.1:4173
port 4173 · web on · tunnel on · disabled no
```

`oi` also prints the address when it starts the daemon, in a dim line above the
terminal UI:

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

The fragment stays in the browser, so the token never reaches the server or a
Referer header. The daemon also records it in `serve.json`, next to `oi.db`.

| Setting | Default | Effect |
| --- | --- | --- |
| `port` | 4173 | The HTTP port. |
| `web` | on | Serve the browser client. |
| `tunnel` | on | Attach the tunnel. |
| `disabled` | no | Let `oi` and `oi pair` start the daemon. |

## Pair a device

```powershell
oi pair
```

The command prints one local link, one public link per tunnel URL, and a QR code.
Each link has its own code. Opening the link in a browser signs it in with a
cookie and loads the UI. Each code works for 5 minutes, and
opening one link leaves the other codes unused. See
[Pairing](/oi/docs/pairing/) for the QR payload, the code lifetime, and the
routes.

Inside the terminal UI, `/pair` prints the links and QR code without leaving the
session. It uses the daemon that is already running, so start one with
`oi service start` first if `/pair` reports none. `/pair` still prints one code
for all of its links; run `oi pair` in a shell when you need one code per link.

The Android app is not released yet. Scan the QR code with the phone camera, or
open the link on the phone. Both load the web UI in the phone browser.

## Remote access

`--tunnel` attaches to a relay only when `<data>\tunnel\` already holds an
identity, and this build has no command that creates one. On a fresh machine the
daemon stays local, which is why the settings can say `tunnel on` and still show
no public URL.

For remote access today, use a VPN or a tunnel you already trust:

```powershell
oi service stop
oi serve --daemon --web --host 0.0.0.0 --allow-host <machine>.<tailnet>.ts.net
```

Open `http://<vpn-address>:4173/#token=<secret>` on the phone, or run `oi pair`
for a link and a QR code that already contain the address. The secret is always
required off loopback. `--host 0.0.0.0` keeps loopback working, so health checks
still find the daemon. Pass `--allow-host` for a DNS name; IP literals are
accepted without it. Cloudflare Tunnel works the same way.

The identity layout, and what attaching does when an identity exists, is on the
[Pairing](/oi/docs/pairing/#remote-access) page.

## Configure

```powershell
oi service set port 8090
oi service set web off
oi service set tunnel off
oi service start
```

A change restarts a running daemon when its flags would differ. If the daemon is
stopped, `oi service start` applies the saved settings.

`oi service set web off` serves the API only. `oi service set tunnel off` keeps
the UI and the API on the local machine.

## Standalone

`oi serve --web --tunnel` runs the same daemon in the foreground, with the flags
on the command line instead of the service settings.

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
`--host` uses `0.0.0.0`; a concrete `--host <ip>` also keeps serving loopback, so
the local bookmark keeps working. Listening beyond loopback needs the token, and
plain HTTP shows it to the network. Prefer the tunnel or a private network.

## Authentication

The browser gets a cookie from a pair link. Other HTTP clients send the secret:
Basic with user `oi`, Bearer, or `?auth_token=`. The
[HTTP API](/oi/docs/api/) page lists all four forms, the error shape, and the
limits.

```powershell
$secret = Get-Content "$env:USERPROFILE\.local\share\oi\secret"
curl.exe -s -u "oi:$secret" http://127.0.0.1:4173/v1/info
```

A device token can be revoked without rotating the secret. See
[Pairing](/oi/docs/pairing/#devices-and-revocation).

## New session

The sidebar has two buttons above the project list. `New session` opens the home
page to start a session. `Find session` opens a dialog that lists recent sessions,
newest first.

Each row shows the session title, its folder, and its age, such as `now`, `5m`,
`2d`, or a date. A session with no title reads `Untitled`. Type to filter by
title or folder. `Up` and `Down` move, `Enter` opens the choice, and `Escape`
closes the dialog.

Choosing a session expands its project group in the sidebar, scrolls the row into
view, and opens the session. The sidebar marks the open session, and the dialog
marks it `Current`.

## The header

The session header has no border. It stays at the top of the screen while the
transcript scrolls. It holds the session title, its folder, the theme toggle, and
a menu with `Settings`, `Export checkpoint`, and `Reload`.

The header starts clear. When the transcript scrolls under it, it turns
translucent and blurs what is behind it. A browser with no blur support gets an
opaque header instead, so the title stays readable.

## Settings

`Settings` in the header menu opens a dialog with one preference. It sets
whether the token line under each turn is shown, and it starts on. The checkbox
`Show token usage` is saved in this browser under `oi.show-token-usage`. The
choice stays after a refresh and follows a change made in another tab. `Done`
closes the dialog.

## Composer

The composer holds the message field and its actions. What a send does depends
on whether a turn is running.

| Key | Idle | A turn runs |
| --- | --- | --- |
| `Enter` | Sends the prompt and starts a turn. | Steers that turn. The model reads the text at its next step. |
| `Ctrl+Enter` (or `Cmd+Enter`) | Sends the prompt. | Queues the text for the next turn. |
| `Shift+Enter` | Inserts a newline. | Inserts a newline. |

A steer appears at the end of the transcript as a muted bubble marked
`Pending`. The mark goes away when the next step starts. If the turn ends
before it reads the text, the server starts the text as the next turn.

A queued prompt waits in a panel above the composer. The queue lives on the
server, so a reload keeps it, and the daemon starts the oldest prompt by itself
when a turn ends. Stopping a turn counts: the next queued prompt starts when
the cancelled turn ends. Each row has three actions.

| Action | What it does |
| --- | --- |
| `Send` | Removes the row from the queue and steers the running turn. When no turn runs, it starts one. |
| `Edit` | Removes the row from the queue and puts its text back into the composer. |
| The close icon | Removes the row from the queue. The text is not sent. |

On a phone, `Enter` inserts a newline and the send button sends. The queue panel
works the same way.

## Turn foot

Each finished turn ends with a foot line. The foot names the model beside the
token usage: input tokens, output tokens, and the cost in dollars. The model is
the name from the catalog, or its id when the catalog has no name. When the
token usage preference is off, the foot keeps the model name and the stop
reason.

## Sub-agents

A session that starts sub-agents shows one chip per child at the top left of the
composer. The chip shows the status mark and the profile name, such as `explore`
or `general`. The mark gives the state:

| Mark | State | Meaning |
| --- | --- | --- |
| Filled dot | `completed` | The child finished its work. |
| Hollow circle | `cancelled` | The child stopped before it finished. |
| Diamond | `error` | The child failed. |
| Pulsing dot | `running` | The child is working now. |

The chips follow the event stream, so a running child changes state without a
page reload. A finished child stays in the group for the session and keeps its
report. A child started in the background stays `running` until its report
arrives, even after the parent's call has returned.

Click a chip to read its task and its report. `Read transcript` opens the
child's own session. When more than three children ran, the last chip shows
`+N`, where N is the number of hidden chips. Click it to show them all, or the
`-` chip to hide them again.

Each chip is a button. Press Enter to open it, and Escape to close the panel. A
screen reader reads the profile, the state and the task.
