//! The on-disk tunnel identity.
//!
//! Layout, shared with the official clients so an existing tunnel keeps its
//! public URL:
//!
//! ```text
//! <dir>/tunnel.json        {"id","hostname","certificateExpiry"}
//! <dir>/token              "rly_" + 32 bytes base64url
//! <dir>/certificate.pem    leaf
//! <dir>/chain.pem          intermediates
//! <dir>/private-key.pem    PKCS#8, P-256
//! ```
//!
//! The private key never leaves this machine: the hosted service only ever sees
//! a CSR at provisioning time, and renews from that stored CSR.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const json = @import("../json.zig");

/// Largest file this module reads. A PEM chain is a few KiB.
pub const max_file = 16 * 1024;

pub const Identity = struct {
    id: []const u8,
    hostname: []const u8,
    token: []const u8,
    certificate: []const u8,
    chain: []const u8,
    private_key: []const u8,
    /// ISO-8601 expiry as the API returned it, or "" when unknown.
    expiry: []const u8 = "",

    /// The leaf followed by its chain, which is what a TLS server presents.
    pub fn pemBundle(self: Identity, a: Allocator) ![]u8 {
        if (self.chain.len == 0) return a.dupe(u8, self.certificate);
        return std.mem.concat(a, u8, &.{ self.certificate, "\n", self.chain });
    }
};

pub const Error = error{ Missing, Corrupt, OutOfMemory };

/// Loads an identity from `dir`. A missing or empty file is `error.Missing`, a
/// file that exists but cannot be read is `error.Corrupt`: the caller must not
/// silently mint a new tunnel, because that would change the public URL.
pub fn load(a: Allocator, io: Io, dir: []const u8) Error!Identity {
    const meta = readFile(a, io, dir, "tunnel.json") orelse return error.Missing;
    const v = json.parseOrNull(a, meta) orelse return error.Corrupt;
    const hostname = json.str(v, "hostname");
    if (!validHostname(hostname)) return error.Corrupt;

    return .{
        .id = a.dupe(u8, json.str(v, "id")) catch return error.OutOfMemory,
        .hostname = a.dupe(u8, hostname) catch return error.OutOfMemory,
        .expiry = a.dupe(u8, json.str(v, "certificateExpiry")) catch return error.OutOfMemory,
        .token = readFile(a, io, dir, "token") orelse return error.Missing,
        .certificate = readFile(a, io, dir, "certificate.pem") orelse return error.Missing,
        .chain = readFile(a, io, dir, "chain.pem") orelse a.dupe(u8, "") catch return error.OutOfMemory,
        .private_key = readFile(a, io, dir, "private-key.pem") orelse return error.Missing,
    };
}

/// The public route this process claims on the tunnel hostname. It is derived
/// from the token, so it stays the same across restarts and cannot be guessed
/// without the token. Tunnel hostnames show up in certificate transparency
/// logs; a bare hostname is easy to find, a route on it is not.
pub fn routeForToken(a: Allocator, token: []const u8) Allocator.Error![]const u8 {
    var digest: [32]u8 = undefined;
    var h = std.crypto.hash.sha2.Sha256.init(.{});
    h.update("oi:route:");
    h.update(token);
    h.final(&digest);
    return a.dupe(u8, &std.fmt.bytesToHex(digest[0..5], .lower));
}

fn readFile(a: Allocator, io: Io, dir: []const u8, name: []const u8) ?[]const u8 {
    const path = std.fs.path.join(a, &.{ dir, name }) catch return null;
    var buf: [max_file]u8 = @splat(0);
    const f = Io.Dir.cwd().openFile(io, path, .{}) catch return null;
    defer f.close(io);
    const n = f.readPositionalAll(io, &buf, 0) catch return null;
    if (n == 0) return null;
    const text = std.mem.trim(u8, buf[0..n], " \t\r\n\x00");
    if (text.len == 0) return null;
    return a.dupe(u8, text) catch null;
}

/// `<id 12 base32>.opentunnel.xyz`, lowercased. Refuses anything with a scheme,
/// a path, or an empty label, so a corrupt file cannot redirect traffic.
pub fn validHostname(hostname: []const u8) bool {
    if (hostname.len < 4 or hostname.len > 253) return false;
    if (std.mem.findAny(u8, hostname, "/\\:@ \t") != null) return false;
    if (std.mem.startsWith(u8, hostname, ".") or std.mem.endsWith(u8, hostname, ".")) return false;
    var it = std.mem.splitScalar(u8, hostname, '.');
    var labels: usize = 0;
    while (it.next()) |label| {
        if (label.len == 0 or label.len > 63) return false;
        labels += 1;
    }
    return labels >= 2;
}

/// Maps a TLS SNI name to a route. `""` means the tunnel host itself (route
/// `@`), a non-empty slice is a one-level subdomain used as a route name, and
/// null means the name does not belong to this tunnel.
pub fn routeOf(hostname: []const u8, sni: []const u8) ?[]const u8 {
    if (!validHostname(hostname) or sni.len == 0 or sni.len > 253) return null;
    var lower_buf: [253]u8 = undefined;
    const host = lowerInto(&lower_buf, hostname);
    var sni_buf: [253]u8 = undefined;
    const name = lowerInto(&sni_buf, sni);
    if (std.mem.indexOfScalarPos(u8, name, 0, ':')) |colon| {
        // tolerate a trailing port in a test client
        if (std.mem.eql(u8, name[0..colon], host)) return "";
        return null;
    }
    if (std.mem.eql(u8, name, host)) return "";
    const dot = std.mem.findScalar(u8, name, '.') orelse return null;
    const label = name[0..dot];
    if (!std.mem.eql(u8, name[dot + 1 ..], host)) return null;
    if (!validRouteLabel(label)) return null;
    // Route names are lowercase. Refuse a mixed-case label instead of returning
    // a slice whose case would never match a configured route.
    if (!std.mem.eql(u8, label, sni[0..dot])) return null;
    return sni[0..label.len];
}

/// A route name is one lowercase DNS label, or `@` for the apex.
pub fn validRouteLabel(label: []const u8) bool {
    if (label.len == 0 or label.len > 63) return false;
    if (label[0] == '-' or label[label.len - 1] == '-') return false;
    for (label) |c| {
        if (!std.ascii.isLower(c) and !std.ascii.isDigit(c) and c != '-') return false;
    }
    return true;
}

fn lowerInto(buf: []u8, s: []const u8) []const u8 {
    const n = @min(s.len, buf.len);
    for (s[0..n], 0..) |c, i| buf[i] = std.ascii.toLower(c);
    return buf[0..n];
}

// ---- tests -------------------------------------------------------------------------

const testing = std.testing;

fn writeTemp(dir: []const u8, name: []const u8, body: []const u8) !void {
    try Io.Dir.cwd().createDirPath(testing.io, dir);
    const path = try std.fs.path.join(testing.allocator, &.{ dir, name });
    defer testing.allocator.free(path);
    const f = try Io.Dir.cwd().createFile(testing.io, path, .{ .truncate = true });
    defer f.close(testing.io);
    try f.writeStreamingAll(testing.io, body);
}

test "loads a complete identity and bundles the chain" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const dir = "zig-cache-test-tunnel-identity";
    defer Io.Dir.cwd().deleteTree(testing.io, dir) catch {};

    try writeTemp(dir, "tunnel.json", "{\"id\":\"abc123\",\"hostname\":\"abc123.opentunnel.xyz\",\"certificateExpiry\":\"2027-03-08T23:59:59.000Z\"}");
    try writeTemp(dir, "token", "rly_secret\n");
    try writeTemp(dir, "certificate.pem", "-----BEGIN CERTIFICATE-----\nleaf\n-----END CERTIFICATE-----");
    try writeTemp(dir, "chain.pem", "-----BEGIN CERTIFICATE-----\nchain\n-----END CERTIFICATE-----");
    try writeTemp(dir, "private-key.pem", "-----BEGIN PRIVATE KEY-----\nkey\n-----END PRIVATE KEY-----");

    const id = try load(a, testing.io, dir);
    try testing.expectEqualStrings("abc123", id.id);
    try testing.expectEqualStrings("abc123.opentunnel.xyz", id.hostname);
    try testing.expectEqualStrings("rly_secret", id.token);
    try testing.expectEqualStrings("2027-03-08T23:59:59.000Z", id.expiry);
    const bundle = try id.pemBundle(a);
    try testing.expect(std.mem.find(u8, bundle, "leaf") != null);
    try testing.expect(std.mem.find(u8, bundle, "chain") != null);
    try testing.expect(bundle.len > 0);
}

test "a missing or corrupt identity is reported, never invented" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try testing.expectError(error.Missing, load(a, testing.io, "Z:\\nope\\nope"));

    const dir = "zig-cache-test-tunnel-corrupt";
    defer Io.Dir.cwd().deleteTree(testing.io, dir) catch {};
    try writeTemp(dir, "tunnel.json", "{\"hostname\":\"bad host\"}");
    try testing.expectError(error.Corrupt, load(a, testing.io, dir));
}

test "routeOf distinguishes the apex, one label, and foreign names" {
    const host = "abcd1234.opentunnel.xyz";
    try testing.expectEqualStrings("", routeOf(host, "abcd1234.opentunnel.xyz").?);
    try testing.expectEqualStrings("", routeOf(host, "ABCD1234.OPENTUNNEL.XYZ").?);
    try testing.expectEqualStrings("api", routeOf(host, "api.abcd1234.opentunnel.xyz").?);
    // Route names are lowercase; a mixed-case label is refused rather than
    // returned with the wrong case.
    try testing.expect(routeOf(host, "API.abcd1234.opentunnel.xyz") == null);
    try testing.expect(routeOf(host, "other.opentunnel.xyz") == null);
    try testing.expect(routeOf(host, "a.b.abcd1234.opentunnel.xyz") == null);
    try testing.expect(routeOf(host, "abcd1234.opentunnel.xyz.evil") == null);
    try testing.expect(routeOf(host, "") == null);
    try testing.expect(routeOf(host, "Bad_Label.abcd1234.opentunnel.xyz") == null);
}

test "hostname validation refuses schemes, paths and empty labels" {
    try testing.expect(validHostname("abc.opentunnel.xyz"));
    try testing.expect(!validHostname(""));
    try testing.expect(!validHostname("https://abc.opentunnel.xyz"));
    try testing.expect(!validHostname("abc.opentunnel.xyz/path"));
    try testing.expect(!validHostname("abc..xyz"));
    try testing.expect(!validHostname(".abc.xyz"));
    try testing.expect(!validHostname("host:443"));
}

test "route labels follow the DNS rule" {
    try testing.expect(validRouteLabel("api"));
    try testing.expect(validRouteLabel("a1-b2"));
    try testing.expect(!validRouteLabel(""));
    try testing.expect(!validRouteLabel("-x"));
    try testing.expect(!validRouteLabel("x-"));
    try testing.expect(!validRouteLabel("API"));
}
