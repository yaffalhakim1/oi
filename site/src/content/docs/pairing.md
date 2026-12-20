---
title: Pairing and remote access
summary: The tunnel, pair codes, and revoking a device.
order: 6
---

Pairing connects a phone or another machine to the daemon with a token, not the
secret. Each pair code works once and expires.

## Pair

```powershell
oi pair
oi pair --port 8090
```

`oi pair` starts the daemon when needed. It mints one code per link, then
prints a local link, one link per public address, and a QR code.

```text
  One code per link. Each link works for 5 minutes, on any device.

  This machine (open this link here):
    http://127.0.0.1:4173/auth/connect/<local-code>

  Another device (open on the phone, or scan the QR):
    https://<route>.<tunnel-host>/auth/connect/<remote-code>

  The QR carries https://<route>.<tunnel-host>/auth/connect/<remote-code>

  Scan it with the phone camera:
  <QR code>
```

Each printed link carries its own code. The server binds that code to the host
of its link. Opening the local link on this machine leaves the remote code
unused. Opening the remote link first leaves the local code unused.

The QR code carries the shared top-level code, not a link-bound code. The
server accepts that code on any address in the payload, so a phone can try each
listed address with the same code.

The Android app uses the same pairing step. Scan the QR code with the phone
camera, or paste the link into the phone browser. See the
[Android client](/oi/docs/android/) page.

A code lives for 300 seconds. Every code in one `oi pair` run expires at the
same second. A code accepts at most 8 redemptions. A browser that already holds
a valid session cookie is redirected without spending a use. oi keeps at most
1000 outstanding codes.

## Redeem a code

`GET /auth/connect/{code}` finishes the handshake.

| Client | Result |
| --- | --- |
| Browser (`Accept: text/html`) | `302` to `/` and an `oi_session_<port>` cookie |
| JSON client | `200 {"token":"<session token>","device_name":"...","urls":[...]}` |
| Used, expired, or wrong-host code | `401`, `pairing link expired or already used` |

The session token is a signed token that lasts 400 days. The browser and HTTP
client forms are on the [HTTP API](/oi/docs/api/#authentication) page.

## The QR payload

```json
{"code":"<shared-code>","urls":["https://<route>.<tunnel-host>"],"name":"<machine>"}
```

| Field | Contents |
| --- | --- |
| `code` | The shared code. It works on every listed address. |
| `urls` | Addresses a phone can reach. Loopback addresses are left out. |
| `name` | `COMPUTERNAME`, else `HOSTNAME`, else `oi`. |

The app opens `<url>/auth/connect/<code>` on the first URL it can reach. When
several public URLs exist, the payload lists all of them.

## Pair again

`oi pair` adds codes. It never rotates the daemon secret, replaces the daemon,
or revokes a device. A browser cookie and a paired phone token keep working
after any number of `oi pair` runs. Revocation stays explicit, with
`oi tokens revoke <id>`.

## Remote access

This build attaches to a relay but cannot create the identity that the relay
needs. `--tunnel` loads `<data>\tunnel\` and claims a public route only when
that folder already holds a full identity. No command in this build provisions
one. On a fresh machine the daemon stays local.

```powershell
oi serve --web --tunnel
oi serve --daemon --web --tunnel
```

When an identity exists, the daemon prints:

```text
oi tunnel: public URL https://<route>.<tunnel-host>
```

The bridge and the TLS terminator live in the binary. There is no sidecar and
no port forwarding. The public URL is `https://<route>.<tunnel-host>`, not
`https://<tunnel-host>`. The host name appears in certificate transparency
logs. The route is derived from the tunnel token, and the route cannot be
guessed without the token.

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
token fails in every form.

## Configure the tunnel

```powershell
oi service set tunnel off
oi service set tunnel on
```

The setting is saved in `service.json`. A running daemon restarts with the
matching flags.
