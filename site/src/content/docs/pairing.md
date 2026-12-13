---
title: Pairing and remote access
summary: The tunnel, pair codes, and revoking a device.
order: 6
---

Pairing connects a phone or another machine to the daemon with a token, not the
secret.

## Pair

```powershell
oi pair
oi pair --port 8090
```

`oi pair` starts the daemon when needed, mints a one-use code, and prints a local
link, one link per public URL, and a QR code.

```text
  Open one of these links to connect. Each works once and expires in 5 minutes.

  http://127.0.0.1:4173/auth/connect/<code>
  https://<route>.<tunnel-host>/auth/connect/<code>

  Scan this with your phone camera:
  <QR code>
```

The Android app is not released yet. Scan the QR code with the phone camera, or
paste the link into the phone browser. It opens the web UI in that browser.

A code lives for 300 seconds and works once. oi keeps at most 1000 outstanding
codes.

## Redeem a code

`GET /auth/connect/{code}` finishes the handshake.

| Client | Result |
| --- | --- |
| Browser (`Accept: text/html`) | `302` to `/` and an `oi_session_<port>` cookie. |
| JSON client | `200 {"token":"<session token>"}`. |
| Used or expired code | `401`, `pairing link expired or already used`. |

The session token is an HMAC token signed by the daemon secret. The browser and
HTTP client forms are on the [HTTP API](/oi/docs/api/#authentication) page.

## The QR payload

```json
{"code":"<code>","urls":["https://<route>.<tunnel-host>"],"name":"<machine>"}
```

| Field | Contents |
| --- | --- |
| `code` | The one-use pair code. |
| `urls` | Addresses a phone can reach. Loopback addresses are left out. |
| `name` | `COMPUTERNAME`, else `HOSTNAME`, else `oi`. |

The app opens `<url>/auth/connect/<code>` on the first URL it can reach.

## Remote access

This build attaches to a relay but cannot create the identity it needs.
`--tunnel` loads `<data>\tunnel\` and claims a public route only when that folder
already holds a full identity, and no command here provisions one. On a fresh
machine the daemon stays local.

```powershell
oi serve --web --tunnel
oi serve --daemon --web --tunnel
```

When an identity exists the daemon prints:

```text
oi tunnel: public URL https://<route>.<tunnel-host>
```

The bridge and the TLS terminator live in the binary. There is no sidecar and no
port forwarding. The public URL is `https://<route>.<tunnel-host>`, not
`https://<tunnel-host>`: the host name appears in certificate transparency logs,
the route is derived from the tunnel token, and the route cannot be guessed
without the token.

For remote access without an identity, run the daemon on a VPN address and keep
the secret. The recipe is under
[Remote access](/oi/docs/web/#remote-access) on the Web UI page.

| File in `tunnel\` | Contents |
| --- | --- |
| `tunnel.json` | `id`, `hostname`, `certificateExpiry`. |
| `token` | The tunnel token, prefixed `rly_`. |
| `certificate.pem` | The leaf certificate. |
| `chain.pem` | The intermediates. |
| `private-key.pem` | The private key, PKCS#8 P-256. |

The private key never leaves the machine. The hosted service sees only a
certificate signing request. If the identity is missing, the daemon says
`no usable identity ... pair links stay local`.

## Devices and revocation

```powershell
oi tokens
```

Each row shows the token id, the date, the device name, and `active` or
`revoked`. The same list is `GET /v1/tokens`:

```json
{"tokens":[{"id":"tk_1a2b3c4d5e6f","name":"iPhone","created_ns":1765000000000000000,"revoked_ns":0}]}
```

`revoked_ns` is 0 while the token works. Revoke one:

```powershell
oi tokens revoke tk_1a2b3c4d5e6f
```

Or over HTTP:

```powershell
$secret = Get-Content "$env:USERPROFILE\.local\share\oi\secret"
curl.exe -s -u "oi:$secret" -X DELETE http://127.0.0.1:4173/v1/tokens/tk_1a2b3c4d5e6f
```

The reply is `{"ok":true}`. An unknown or already revoked id answers `404`.
Revoking does not rotate the secret, so other devices keep working. A revoked
token fails on every form.

## Configure the tunnel

```powershell
oi service set tunnel off
oi service set tunnel on
```

The setting is saved in `service.json`. A running daemon restarts with the
matching flags.
