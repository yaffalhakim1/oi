//! OpenTunnel client for `oi`: one public HTTPS URL for a loopback daemon.
//!
//! The tunnel is a blind TLS bridge. The hosted service routes a public TCP
//! connection to us by SNI; we terminate TLS locally with our own certificate
//! and proxy the decrypted bytes to 127.0.0.1. The service never sees plaintext
//! and never holds our key.
//!
//! Layering, from the bottom up:
//!
//! - `frames`: the bridge wire format (control JSON, connection-multiplexed
//!   binary frames),
//! - `identity`: the on-disk tunnel identity (token, hostname, cert, chain, key),
//! - `ws`: the RFC 6455 client the bridge runs over,
//! - `tls`: the local TLS terminator (a vendored C library, since Zig's
//!   standard library ships a TLS client only).

pub const frames = @import("frames.zig");
pub const identity = @import("identity.zig");
pub const ws = @import("ws.zig");
pub const tls = @import("tls.zig");
pub const client = @import("client.zig");
pub const run = @import("run.zig");

test {
    _ = @import("frames.zig");
    _ = @import("identity.zig");
    _ = @import("ws.zig");
    _ = @import("tls.zig");
}
