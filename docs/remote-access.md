# Remote access

Status: local only. The daemon, pairing, the web client, and the tunnel bridge all work. What is missing is the step that creates a tunnel identity. A fresh machine has no public address and no command that produces one.

The current decision is to not build it. Use a mesh VPN or a tunnel you already trust. The reasons and the reopen conditions are below.

## What works

- `oi` starts the daemon on `127.0.0.1:4173` and serves the web client.
- `oi pair` mints one link per address and a QR code. The daemon issues one code per link, and each code is bound to the host of its link. A code lives for 300 seconds and accepts up to 8 redemptions. The daemon keeps up to 1000 outstanding codes at once. The top-level `code` in the pairing reply is unbound and serves the QR payload, so a device can try every listed address. A browser link sets an HttpOnly session cookie.
- The daemon is supervised. `oi pair`, `oi service start` and `oi` start `oi supervise`. The supervisor runs the daemon and starts it again when it exits or stops answering. `supervisor.json` in the data folder names the supervisor. `oi service stop` stops both processes.
- `oi serve --tunnel` attaches to the relay and prints `https://<route>.<tunnel-host>` when `<data>\tunnel\` holds an identity. The bridge, the TLS terminator and the route derivation live in `src/tunnel/`. It needs no sidecar and no port forwarding.

`ensureDaemon` passes `--tunnel` only when `<data>\tunnel\tunnel.json` exists. A machine without an identity starts a local daemon and stays silent about the tunnel. That is the missing piece in one sentence.

## What is missing

`src/tunnel/identity.zig` reads an identity that another machine created:

```text
<data>/tunnel/tunnel.json    {"id","hostname","certificateExpiry"}
<data>/tunnel/token          "rly_" + 32 bytes base64url
<data>/tunnel/certificate.pem
<data>/tunnel/chain.pem
<data>/tunnel/private-key.pem
```

The private key never leaves the machine because the relay issues the certificate from a CSR (certificate signing request) at provisioning time. Provisioning needs three things this tree does not have. They are the relay's HTTP API, a P-256 key and CSR generator, and a poll loop for certificate issuance.

OpenCode does not implement this either. `packages/cli/src/services/remote-tunnel.ts` calls `client.tunnel.ensure()` from `@opentunnel/client`. It then attaches with `client.tunnel.connect({ routes })`. OpenTunnel owns the API, the ACME issuance and the identity storage. OpenCode supplies a route name and a consent prompt.

Shelling out to the `opentunnel` CLI is not a shortcut on Windows. The releases carry Linux and macOS binaries only. The npm package is a launcher for the Rust binary. The TypeScript SDK needs Node or Bun at runtime, and oi exists to avoid that dependency.

## What to do instead

Use Tailscale on the PC and the phone. It is a mesh VPN (a private network between devices). The phone reaches the daemon without a public host. Another party does not see plaintext.

```powershell
oi service stop
oi serve --daemon --web --host 0.0.0.0 --allow-host <machine>.<tailnet>.ts.net
```

Then open `http://<tailscale-ip>:4173/#token=<secret>` on the phone. You can also run `oi pair` to get a link and a QR code that already contain the address. Note these points:

- The daemon always requires the secret off loopback. Copy it from `%USERPROFILE%\.local\share\oi\secret`. You can also pair, and pairing sets a cookie.
- `--host 0.0.0.0` keeps loopback working. Health checks and the terminal UI still find the daemon. Binding a single Tailscale address breaks that.
- Pass `--allow-host` with the MagicDNS name. The daemon accepts IP literal hosts, such as the `100.x.y.z` address, without that flag.
- Run `oi service stop` first, because the managed daemon also uses port 4173. `oi service set disabled true` stops `oi` from starting that managed daemon again.

Cloudflare Tunnel has the same shape if you want a public host name. Install `cloudflared`, point it at `127.0.0.1:4173`, and pass the tunnel host with `--allow-host`. The Host header check then accepts it.

## What can reopen this

- Remote access becomes a requirement for someone other than the maintainer.
- A Windows build of the OpenTunnel CLI ships. `oi tunnel login` is then a thin wrapper over `opentunnel route add`.
- A relay we control exists, so the API and the certificate flow are ours.

Until one of those is true, the honest position is the one on the site. oi is local by default. Remote access goes through a VPN or a tunnel you already trust.
