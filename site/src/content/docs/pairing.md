---
title: Pairing and remote access
summary: The tunnel, pair codes, and revoking a device.
order: 5
---

Pairing connects a phone or another machine to a daemon. The daemon keeps the
session. The other device gets a token, not the secret.

## Start the daemon with the tunnel

```sh
oi serve --web --tunnel
oi serve --daemon --tunnel
```

`--tunnel` loads the tunnel identity from `tunnel/` inside the data directory and
claims a public route. The daemon prints the URL:

```text
oi tunnel: public URL https://<route>.<tunnel-host>
```

The bridge and the TLS terminator live in the binary. There is no sidecar and no
port forwarding. If the identity is missing, the daemon says
`no usable identity ... pair links stay local` and the links stay on the local
network.

## Pair

```sh
oi pair
oi pair --port 8090
```

`oi pair` starts the daemon when it is not running, mints a one-use code, and
prints:

- One local link: `http://127.0.0.1:4173/auth/connect/<code>`.
- One link per public URL: `https://<route>.<tunnel-host>/auth/connect/<code>`.
- A QR code of the payload, when a public URL exists.

```
  Open one of these links to connect. Each works once and expires in 5 minutes.

  http://127.0.0.1:4173/auth/connect/<code>
  https://<route>.<tunnel-host>/auth/connect/<code>

  Scan this with the oi app:
  <QR code>
```

A pair code lives for 300 seconds. It works once. oi keeps at most 1000
outstanding codes.

## The QR payload

The QR code carries one JSON object:

```json
{"code":"<code>","urls":["https://<route>.<tunnel-host>"],"name":"<machine>"}
```

- `code` is the one-use pair code.
- `urls` holds the addresses a phone can reach. Loopback addresses are left out,
  because a phone cannot use them.
- `name` is `COMPUTERNAME` on Windows, else `HOSTNAME`, else `oi`.

The app reads the payload and opens `<url>/auth/connect/<code>` on the first URL
it can reach.

## Redeem a code

`GET /auth/connect/{code}` finishes the handshake.

| Client | Result |
| --- | --- |
| Browser navigation (`Accept: text/html`) | `302` to `/` and a `oi_session_<port>` cookie. |
| JSON client | `200 {"token":"<session token>"}`. |
| Used or expired code | `401`, `pairing link expired or already used`. |

The session token is an HMAC token signed by the daemon secret. Pairing records
it with a device name: the first product in the User-Agent. The default name is
`device`.

## Why the route, not the bare hostname

The public URL is `https://<route>.<tunnel-host>`, not
`https://<tunnel-host>`.

The tunnel hostname shows up in certificate transparency logs, so anyone can
list it. The route is derived from the tunnel token by hashing it, and it stays
the same across restarts. Without the token the route cannot be guessed. Claiming
the route instead of the host keeps a public daemon out of easy reach.

The route is one lowercase DNS label. The daemon refuses a name with a scheme, a
path, a port, or an empty label, and refuses a mixed-case label.

The identity files stay under `<data>/tunnel/`:

| File | Contents |
| --- | --- |
| `tunnel.json` | `id`, `hostname`, `certificateExpiry`. |
| `token` | The tunnel token, prefixed `rly_`. |
| `certificate.pem` | The leaf certificate. |
| `chain.pem` | The intermediates. |
| `private-key.pem` | The private key, PKCS#8 P-256. |

The private key never leaves the machine. The hosted service sees only a
certificate signing request.

## Devices and revocation

List the paired devices:

```sh
oi tokens
```

Each row shows the token id, the date, the device name, and `active` or
`revoked`. The same list is `GET /v1/tokens`:

```json
{"tokens":[{"id":"tk_1a2b3c4d5e6f","name":"iPhone","created_ns":1765000000000000000,"revoked_ns":0}]}
```

`revoked_ns` is 0 while the token works. Revoke one:

```sh
oi tokens revoke tk_1a2b3c4d5e6f
```

Or over HTTP:

```sh
curl -s -u "oi:$(cat ~/.local/share/oi/secret)" -X DELETE \
  http://127.0.0.1:4173/v1/tokens/tk_1a2b3c4d5e6f
```

The reply is `{"ok":true}`. An unknown or already revoked id answers `404`.

Revoking does not rotate the server secret, so other devices keep working. The
secret itself is not in this list. A revoked token fails on every form it can be
presented in: Bearer, Basic, `auth_token`, and the browser cookie.

## Turn the tunnel off

```sh
oi service set tunnel off
```

The setting is saved in `service.json`. A running daemon restarts with the
matching flags. `oi service set tunnel on` turns it back on.
