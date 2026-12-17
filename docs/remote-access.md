# Remote access

Status: **local only.** The daemon, pairing, the web client, and the tunnel
bridge all work. What is missing is the step that creates a tunnel identity, so
a fresh machine has no public address and no command that produces one.

Decision for now: do not build it. Use a mesh VPN or a tunnel you already trust.
The reasoning and the reopen conditions are below.

## What works

- `oi` starts the daemon on `127.0.0.1:4173` and serves the web client.
- `oi pair` mints one link per address and a QR code. Each link works for 5 minutes, is bound to its address, and sets an HttpOnly session cookie.
- The daemon is supervised. `oi pair`, `oi service start` and `oi` start `oi supervise`, which runs the daemon and starts it again when it exits or stops answering. `supervisor.json` in the data folder names it, and `oi service stop` stops both.
- `oi serve --tunnel` attaches to the relay and prints
  `https://<route>.<tunnel-host>` when `<data>\tunnel\` holds an identity.
- The bridge, the TLS terminator and the route derivation live in
  `src/tunnel/`. No sidecar, no port forwarding.

`ensureDaemon` passes `--tunnel` only when `<data>\tunnel\tunnel.json` exists, so
a machine without an identity starts a local daemon and says nothing about the
tunnel. That is the missing piece in one sentence.

## What is missing

`src/tunnel/identity.zig` reads an identity that was created elsewhere:

```text
<data>/tunnel/tunnel.json    {"id","hostname","certificateExpiry"}
<data>/tunnel/token          "rly_" + 32 bytes base64url
<data>/tunnel/certificate.pem
<data>/tunnel/chain.pem
<data>/tunnel/private-key.pem
```

The private key never leaves the machine because the relay issues the
certificate from a CSR at provisioning time. So provisioning needs three things
this tree does not have: the relay's HTTP API, a P-256 key and CSR generator,
and a poll loop for certificate issuance.

OpenCode does not implement this either. `packages/cli/src/services/remote-tunnel.ts`
calls `client.tunnel.ensure()` from `@opentunnel/client`, then attaches with
`client.tunnel.connect({ routes })`. OpenTunnel owns the API, the ACME issuance
and the identity storage. OpenCode supplies a route name and a consent prompt.

Shelling out to the `opentunnel` CLI is not a shortcut on Windows: the releases
carry Linux and macOS binaries only, and the npm package is a launcher for the
Rust binary. The TypeScript SDK would need Node or Bun at runtime, which is the
dependency oi exists to avoid.

## What to do instead

Tailscale, on the PC and the phone. It is a mesh VPN, so the phone reaches the
daemon without a public host and without another party seeing plaintext.

```powershell
oi service stop
oi serve --daemon --web --host 0.0.0.0 --allow-host <machine>.<tailnet>.ts.net
```

Then open `http://<tailscale-ip>:4173/#token=<secret>` on the phone, or run
`oi pair` to get a link and a QR code that already contain the address. Notes:

- The secret is always required off loopback. Copy it from
  `%USERPROFILE%\.local\share\oi\secret`, or pair, which sets a cookie.
- `--host 0.0.0.0` keeps loopback working, so health checks and the terminal UI
  still find the daemon. Binding a single Tailscale address breaks that.
- Pass `--allow-host` with the MagicDNS name. IP literal hosts, such as the
  `100.x.y.z` address, are accepted without it.
- `oi service stop` first, because the managed daemon also uses port 4173.
  `oi service set disabled true` stops `oi` from starting that daemon again.

Cloudflare Tunnel is the same shape if you want a public host name: install
`cloudflared`, point it at `127.0.0.1:4173`, and pass the tunnel host with
`--allow-host` so the Host header check accepts it.

## What would reopen this

- Remote access becomes a requirement for someone other than the maintainer.
- A Windows build of the OpenTunnel CLI ships, which would make `oi tunnel login`
  a thin wrapper over `opentunnel route add`.
- A relay we control exists, so the API and the certificate flow are ours.

Until one of those is true, the honest position is the one on the site: local by
default, remote through a VPN or a tunnel you already trust.
