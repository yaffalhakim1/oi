# Mobile client contract

What a native oi client needs from the daemon. The model follows opencode
mobile, minus the push relay. oi is the server and the only credential holder;
the client pairs once, then keeps a long-lived event stream.

## Pairing

`oi pair` prints one link per live address and a QR code. The QR payload is:

```json
{"code": "…", "urls": ["https://…", "http://192.168.1.5:4173"], "name": "…"}
```

`urls` holds every address the daemon advertises at that moment: the tunnel
once it is attached, the machine's network addresses, and the loopback address
only for a client on the same machine. Loopback entries are not useful to a
phone and may be skipped. `name` is optional.

Each listed address answers the same code. A client may redeem at all of them
at once and keep the first answer. A code lives for five minutes and is not
bound to one address. A client should not treat it as single use; the daemon
does not.

## Redeem

```http
GET /auth/connect/{code}
```

The route is unauthenticated; the code is the credential. A browser navigation
gets a cookie and a redirect. Any other request gets JSON:

```json
{"token": "…", "device_name": "…", "urls": ["…"]}
```

- `token` is a session token. It lasts 400 days and can be revoked per device.
- `device_name` is what the daemon recorded for this request.
- `urls` is the address list at redeem time, so the client can save alternates
  without a second call.

A used or expired code answers `401`.

## Auth

Send `Authorization: Basic base64("oi:" + token)` with every request, including
the event stream. A bearer token works the same way. The web UI uses a cookie.

The daemon answers `401` for a missing or revoked token. If the daemon has no
secret configured it refuses to serve rather than allowing anonymous access.

## Identity and the address race

```http
GET /v1/info
```

```json
{"name": "oi", "server_id": "…", "version": "0.6.9", "pid": 123, "port": 4173,
 "urls": ["…"], "capabilities": ["…"], "tunnel": "https://…"}
```

`server_id` is stable across restarts and addresses: it is derived from the
daemon secret, never reveals it, and changes only when the secret changes. A
client uses it to prove that two addresses are the same daemon.

The race, as opencode mobile does it:

1. Try every saved address at once with a short timeout.
2. Keep the first answer whose `server_id` matches the one saved.
3. Remember the winner for this network, but keep every address.
4. Race again when the network changes, when the app returns from a long
   background, when the user asks, or after two timeouts on a live network.
5. Never replace the saved `server_id` with one from a different daemon.

A probe must not accept a redirect, a foreign `server_id`, or a non-200 answer.

## Event stream

```http
GET /v1/events?session={id}&after={cursor}
Accept: text/event-stream
```

The stream replays the durable log after `after`, then follows live. A frame is
one `data: {json}` line. The daemon sends `: keepalive` every 15 seconds.
`stream.ready` carries a `stream_id` and the cursor to resume from. A client
reconnects with the last cursor it applied, and treats a missing cursor as "read
the session again".

## Prompts, steering and the queue

```http
POST /v1/sessions/{id}/prompts
```

```json
{"text": "…", "id": "client-message-id", "delivery": "steer", "images": [], "files": []}
```

`id` makes the request idempotent: a retry with the same id does not queue or
run the prompt twice. `delivery` is `steer` (use the running turn at its next
step) or `queue` (wait for the turn to end). The older boolean `steer` still
works. A busy session answers `202` with `{queued: true, prompt_id}` for a
queued prompt, or `{steered: true}` for a steer.

```http
GET    /v1/sessions/{id}/inbox
PATCH  /v1/sessions/{id}/inbox/{prompt_id}   {"delivery": "steer"}
DELETE /v1/sessions/{id}/inbox/{prompt_id}
```

`GET` returns `{inbox: [{prompt_id, text, model, effort, delivery}]}`.
`PATCH` runs a queued prompt now: the daemon deletes the row and steers or
starts a turn. `DELETE` cancels it. Both answer `404` when the row already
started; a client treats that as success.

## Background behaviour without a relay

There is no push in this contract. A client in the foreground holds the event
stream. In the background the operating system may freeze the app and close the
socket. When it resumes:

1. Re-run the address race if the network changed.
2. Reconnect the stream with the last cursor.
3. If the stream cannot resume, reload the open session and its inbox.

A completion that happens while the app is asleep is visible on the next
resume, not as a notification. That is the cost of leaving the relay out.

## Errors

Errors use the existing shape:

```json
{"error": {"code": "unauthorized", "message": "…"}}
```

`401` means the token is missing, expired or revoked. `404` means the session,
prompt or inbox row does not exist. `409` means a turn is already running and
the caller asked to wait. `400` means the body is malformed, including an
unknown `delivery`.

## Testing the engine

The contract can be checked without a client:

- Pair: `POST /v1/pair`, decode the JSON, redeem at the tunnel address, call
  `/v1/info` with the returned token and compare `server_id` across the LAN and
  tunnel addresses.
- Auth: Basic with user `oi`, bearer, a revoked token, and no token.
- Stream: connect with `after`, kill the daemon, restart it, reconnect with the
  same cursor, and check that no event is lost or repeated.
- Queue: send a prompt while a turn runs, list the inbox, PATCH it, DELETE it,
  and restart the daemon to prove the row survives.
