# How opencode mobile reaches the computer

Research on `anomalyco/opencode-mobile`, branch `dev`, commit `acb37b6`
(2026-12-15). The clone was read and removed. No code changed.

The Android app is a native Kotlin and Jetpack Compose client. It talks straight
to the opencode server on the user's machine. No cloud sits in the data path.
The only cloud piece is the notification relay, and it never sees prompt or
session content.

## Pairing

`opencode pair` prints a QR code with a one-time code and a list of addresses.
The app's scanner hands the raw text to `OpenCodePairingLink.decode`, which
accepts four shapes (`android/server/src/main/kotlin/ai/opencode/server/OpenCodePairingLink.kt:1-35,95-110`):

- the JSON `{"code","urls","name"}`,
- the page `https://opencode.ai/pair#…`,
- the deep link `opencode-ios://pair?code=…&url=…`,
- one `…/auth/connect/<code>` URL.

The address list is the important part. It holds the loopback, LAN and tailnet
addresses the server reports. With `opencode pair --remote` it also holds a
public address that works from any network (`android/README.md:29`). The app
races the code at every reachable address at once. The first answer wins and
the rest are cancelled. The code is single use, so at most one redemption
succeeds (`LiveConnection.kt:44-73`).

`GET /auth/connect/<code>` is unauthenticated: the code is the credential. The
reply carries a token. The app stores the server as:

```
OpenCodeServer(url, username = "opencode", password = token, alternateURLs, preferredURLs)
```

(`OpenCodeServer.kt:26-58`). It then reads `/api/info`, which lists the
server's own URLs. The code's addresses stay preferred, the rest become
alternates, so a `--url` the user named wins whenever it answers
(`LiveConnection.kt:74-81`). Manual entry is the same record with a typed
username and password, plus optional proxy headers such as Cloudflare Access.

## Staying connected

Every request goes to the address that answered last, and all saved addresses
are kept. They are raced again when the network path changes, after a long
background, on Try Again, or after two timeouts on a live network
(`ServerLink.kt:40-60`). A probe is one `/api/info` with no redirects. A
redirect, a 401, or a different server does not count
(`LiveConnection.kt:28-36`).

The live channel is a long-lived SSE stream at `/api/event` with
`Accept: text/event-stream`, authorized with the same Basic credentials. A
frame is one `data: {json}` line, plus `: heartbeat` comments. There is no
WebSocket (`LiveEvents.kt:118-140`). Reconnect backs off from 1 s to 300 s,
with a fast window at 15 s. Normal requests retry 5 times inside 30 s. Sends
have no attempt cap inside a 300 s window (`NetworkRetry.kt:149-168`).

## The prompt contract

The app uses the V2 API:

- `POST /api/session/{id}/prompt` with a client-made message id, so a retry
  cannot make a second copy, and `delivery` of `steer` or `queue`
  (`LivePrompts.kt:24-63`).
- `PATCH /api/session/{id}/inbox/{id}` with `{delivery}`. An ambiguous answer
  is resolved by reading the inbox back.
- `DELETE /api/session/{id}/inbox/{id}`. An item that already started is
  success.
- A pending list in the inbox, with a `move` control item the app hides
  (`LivePrompts.kt:155-185`).

This matches the durable inbox oi shipped in 0.6.9. oi's paths live under
`/v1`, and oi accepts both Basic and bearer credentials, so a future oi client
can follow the same model.

## Push, the one cloud piece

The app registers with a Cloudflare Worker relay: `POST /v2/register` returns
a sealed callback URL. The app then pairs that URL with the server's
`mobile-notifications` plugin over ECDH P-256. The plugin attaches the callback
to the prompt as metadata. When a session finishes, the plugin posts an
AES-GCM sealed box to the relay. The relay sends an FCM data-only message at
high priority. The app decrypts it on the device. The relay is stateless, holds
no key, and rejects plaintext fields (`relay/README.md:1-50`,
`LiveConnection.kt:133-171`). Servers without the plugin answer 404 and the app
skips push.

There is no mDNS or other discovery. A client learns addresses only from the
pairing code and from `/api/info`.

## What oi already has

The engine side of this model is mostly in place:

- `/v1/pair` returns one code per address, the URL list and a name.
- `oi pair` encodes `{code, urls, name}` in the QR, the same payload shape.
- `GET /auth/connect/{code}` returns a token to non-browser clients.
- `/v1/info` lists the addresses, the version and the tunnel.
- `/v1/events` is SSE with a durable cursor, replay and a 15 s keepalive.
- Basic auth is accepted with user `oi` and the secret or a session token.
- The inbox is durable and carries `delivery` and a client id.

The gaps for a native oi client are addressed in
`docs/mobile-client-contract.md`: a stable server identity for the address
race, and the redeem reply carrying the device name and URL list.
