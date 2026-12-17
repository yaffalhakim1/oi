//! Authentication for the versioned HTTP API: HTTP Basic with the secret, Basic
//! or a cookie with a session token (`<expiry>.<mac>`), or `?auth_token=` with
//! base64("oi:" + value). Tokens are HMAC-keyed from the secret, so rotating it
//! revokes them. No clock reads (callers pass `now_s`); standard library only.

const std = @import("std");
const Allocator = std.mem.Allocator;

/// The Basic username. The password half carries the secret or a token.
pub const user = "oi";
/// Lifetime of an issued session token, 400 days.
pub const session_ttl_s: u64 = 400 * 24 * 60 * 60;
/// Lifetime of a pairing code, 5 minutes.
pub const pair_ttl_s: u64 = 300;
/// Longest cookie or query credential; longer values are refused before any
/// decoding, so a hostile client cannot force an allocation.
pub const max_credential = 512;
/// How many pairing codes may be outstanding at once.
pub const pair_capacity = 1000;
/// How many times one pairing code may be redeemed inside its 5-minute life.
/// A phone may try every listed address, so the cap leaves headroom while
/// still closing unlimited reuse of a leaked link. A browser that already
/// holds a valid session cookie is redirected without spending a use.
pub const pair_max_uses: u8 = 8;

const max_header = 4096; // Authorization cap, large enough for a long secret
const mac_len = 32;
const mac_b64_len = 43;
/// Random bytes in a session token, so two devices paired in the same second
/// get different tokens (and a revocation hits only one of them).
pub const session_nonce_bytes = 9;
const pair_random_bytes = 16;
const pair_code_len = 22;
const max_expiry_digits = 20;
const key_label = "oi-session-v1";

/// A parsed credential; `user` and `pass` are separate allocations owned by the
/// allocator that produced them.
pub const Credentials = struct { user: []const u8, pass: []const u8 };

fn tryDecode(decoder: anytype, dest: []u8, source: []const u8) ?usize {
    const n = decoder.calcSizeForSlice(source) catch return null;
    if (n > dest.len) return null;
    decoder.decode(dest[0..n], source) catch return null;
    return n;
}
/// Decodes base64 with the requested alphabet, padded or unpadded.
fn decode(dest: []u8, source: []const u8, comptime url: bool) ?usize {
    const padded = if (url) std.base64.url_safe else std.base64.standard;
    const bare = if (url) std.base64.url_safe_no_pad else std.base64.standard_no_pad;
    if (tryDecode(padded.Decoder, dest, source)) |n| return n;
    return tryDecode(bare.Decoder, dest, source);
}
/// Splits decoded `user:pass` into two owned slices, or null without a colon.
fn splitCredentials(a: Allocator, raw: []const u8) ?Credentials {
    const colon = std.mem.findScalar(u8, raw, ':') orelse return null;
    const name = a.dupe(u8, raw[0..colon]) catch return null;
    const pass = a.dupe(u8, raw[colon + 1 ..]) catch {
        a.free(name);
        return null;
    };
    return .{ .user = name, .pass = pass };
}
/// Parses `Authorization: Basic <base64>` (standard alphabet, padded or not).
/// Null for another scheme, bad base64, a missing colon, or an oversized
/// header. On success both slices are owned by `a`; free each.
pub fn parseBasic(a: Allocator, header: []const u8) ?Credentials {
    const h = std.mem.trim(u8, header, " \t");
    if (h.len <= 6 or h.len > max_header) return null;
    if (!std.ascii.eqlIgnoreCase(h[0..6], "basic ")) return null;
    var raw: [max_header]u8 = undefined;
    const n = decode(&raw, std.mem.trim(u8, h[6..], " \t"), false) orelse return null;
    return splitCredentials(a, raw[0..n]);
}
fn deriveKey(secret: []const u8) [mac_len]u8 {
    var key: [mac_len]u8 = undefined;
    std.crypto.auth.hmac.sha2.HmacSha256.create(&key, key_label, secret);
    return key;
}
fn macOf(key: [mac_len]u8, msg: []const u8) [mac_len]u8 {
    var out: [mac_len]u8 = undefined;
    std.crypto.auth.hmac.sha2.HmacSha256.create(&out, msg, &key);
    return out;
}
fn formatU64(buf: *[max_expiry_digits]u8, value: u64) []const u8 {
    var i: usize = buf.len;
    var v = value;
    while (true) {
        i -= 1;
        buf[i] = '0' + @as(u8, @intCast(v % 10));
        v /= 10;
        if (v == 0) break;
    }
    return buf[i..];
}
/// Issues `"<expiry>.<nonce>.<base64url(mac)>"`, owned by `a`. The MAC covers
/// `"<expiry>.<nonce>"`, so a token is unique per redemption and revoking one
/// device never revokes another. Errors: `error.EmptySecret`,
/// `error.EmptyNonce`, `error.Overflow` when `now_s + ttl_s` exceeds u64, and
/// `error.OutOfMemory`.
pub fn issueSessionToken(a: Allocator, secret: []const u8, now_s: u64, ttl_s: u64, nonce: []const u8) ![]u8 {
    if (secret.len == 0) return error.EmptySecret;
    if (nonce.len == 0) return error.EmptyNonce;
    const expiry = std.math.add(u64, now_s, ttl_s) catch return error.Overflow;
    var num: [max_expiry_digits]u8 = undefined;
    const digits = formatU64(&num, expiry);
    const nonce_len = std.base64.url_safe_no_pad.Encoder.calcSize(nonce.len);
    const head_len = digits.len + 1 + nonce_len;
    const token = try a.alloc(u8, head_len + 1 + mac_b64_len);
    @memcpy(token[0..digits.len], digits);
    token[digits.len] = '.';
    _ = std.base64.url_safe_no_pad.Encoder.encode(token[digits.len + 1 .. head_len], nonce);
    token[head_len] = '.';
    const mac = macOf(deriveKey(secret), token[0..head_len]);
    _ = std.base64.url_safe_no_pad.Encoder.encode(token[head_len + 1 ..], &mac);
    return token;
}
/// True when the token parses, its MAC matches in constant time, and the expiry
/// is not before `now_s`; a token is valid at the second it expires. Accepts a
/// padded or unpadded MAC, and the older `<expiry>.<mac>` form, which has no
/// nonce. Never allocates; bad input returns false.
pub fn verifySessionToken(secret: []const u8, token: []const u8, now_s: u64) bool {
    if (secret.len == 0) return false;
    if (token.len == 0 or token.len > max_expiry_digits + 2 + 64 + 1 + mac_b64_len) return false;
    const dot = std.mem.findScalar(u8, token, '.') orelse return false;
    const digits = token[0..dot];
    if (digits.len == 0 or digits.len > max_expiry_digits) return false;
    var signed_end = dot;
    var mac_start = dot + 1;
    if (std.mem.findScalar(u8, token[mac_start..], '.')) |i| {
        const nonce = token[mac_start .. mac_start + i];
        if (nonce.len == 0 or nonce.len > 64) return false;
        signed_end = mac_start + i;
        mac_start = signed_end + 1;
    }
    var mac: [mac_len]u8 = undefined;
    const n = decode(&mac, token[mac_start..], true) orelse return false;
    if (n != mac_len) return false;
    if (!std.crypto.timing_safe.eql([mac_len]u8, mac, macOf(deriveKey(secret), token[0..signed_end]))) return false;
    const expiry = std.fmt.parseInt(u64, digits, 10) catch return false;
    return now_s <= expiry;
}
/// Constant-time comparison for variable-length values. Zig 0.17.1 has
/// `std.crypto.timing_safe.eql` for fixed-size arrays only, so both sides are
/// hashed to 32 bytes and the digests are compared in constant time.
pub fn secretEql(secret: []const u8, given: []const u8) bool {
    var a: [mac_len]u8 = undefined;
    var b: [mac_len]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(secret, &a, .{});
    std.crypto.hash.sha2.Sha256.hash(given, &b, .{});
    return std.crypto.timing_safe.eql([mac_len]u8, a, b);
}

/// The three places a credential can arrive.
pub const Source = struct {
    authorization: []const u8 = "",
    /// The raw query string, for example `a=1&auth_token=...`.
    query: []const u8 = "",
    /// The extracted session cookie value, or "".
    cookie: []const u8 = "",
};
fn queryValue(query: []const u8, name: []const u8) []const u8 {
    var it = std.mem.splitScalar(u8, query, '&');
    while (it.next()) |pair| {
        const eq = std.mem.findScalar(u8, pair, '=') orelse continue;
        if (std.mem.eql(u8, pair[0..eq], name)) return pair[eq + 1 ..];
    }
    return "";
}
/// Decodes %XX escapes when present. Returns `src` unchanged otherwise.
fn percentDecode(dest: []u8, src: []const u8) ?[]const u8 {
    if (std.mem.findScalar(u8, src, '%') == null) return src;
    if (src.len > dest.len) return null;
    var n: usize = 0;
    var i: usize = 0;
    while (i < src.len) {
        if (src[i] != '%') {
            dest[n] = src[i];
            n += 1;
            i += 1;
            continue;
        }
        if (i + 2 >= src.len) return null;
        dest[n] = std.fmt.parseInt(u8, src[i + 1 .. i + 3], 16) catch return null;
        n += 1;
        i += 3;
    }
    return dest[0..n];
}
/// Decodes `base64("oi:" + value)` into two owned slices, or null.
fn queryCredentials(a: Allocator, value: []const u8) ?Credentials {
    if (value.len == 0 or value.len > max_credential) return null;
    var raw: [max_credential]u8 = undefined;
    const n = decode(&raw, value, false) orelse return null;
    return splitCredentials(a, raw[0..n]);
}
fn freeCredentials(a: Allocator, c: Credentials) void {
    a.free(@constCast(c.user));
    a.free(@constCast(c.pass));
}
fn credentialsAuthorize(secret: []const u8, c: Credentials, now_s: u64) bool {
    if (!std.mem.eql(u8, c.user, user)) return false;
    if (secretEql(secret, c.pass)) return true;
    return verifySessionToken(secret, c.pass, now_s);
}
/// True when any source proves ownership. An empty secret disables auth and
/// returns true, as the contract states; callers that must refuse to serve
/// without a secret check that first.
/// Parses `Authorization: Bearer <secret-or-session-token>`. The web UI keeps
/// its credential in the URL fragment and sends it this way, so the API accepts
/// the same scheme as the unversioned routes.
pub fn parseBearer(header: []const u8) ?[]const u8 {
    const h = std.mem.trim(u8, header, " \t");
    if (h.len < 8 or h.len > max_credential) return null;
    if (!std.ascii.eqlIgnoreCase(h[0..7], "bearer ")) return null;
    const value = std.mem.trim(u8, h[7..], " \t");
    if (value.len == 0) return null;
    return value;
}

/// A check for credentials that were revoked after they were issued. The
/// context is opaque, so this module stays free of server types.
pub const Revoked = struct {
    ctx: ?*const anyopaque = null,
    is: ?*const fn (?*const anyopaque, []const u8) bool = null,

    pub fn check(self: Revoked, token: []const u8) bool {
        const f = self.is orelse return false;
        return f(self.ctx, token);
    }
};

pub fn authorize(a: Allocator, secret: []const u8, src: Source, now_s: u64) bool {
    return authorizeWith(a, secret, src, now_s, .{});
}

pub fn authorizeWith(a: Allocator, secret: []const u8, src: Source, now_s: u64, revoked: Revoked) bool {
    if (secret.len == 0) return true;
    if (src.authorization.len > 0) {
        if (parseBasic(a, src.authorization)) |c| {
            defer freeCredentials(a, c);
            if (credentialsAuthorize(secret, c, now_s)) {
                // The server secret is never revocable through the device list.
                if (secretEql(secret, c.pass)) return true;
                return !revoked.check(c.pass);
            }
        }
        if (parseBearer(src.authorization)) |value| {
            if (value.len <= max_credential) {
                if (secretEql(secret, value)) return true;
                if (verifySessionToken(secret, value, now_s)) return !revoked.check(value);
            }
        }
    }
    if (src.query.len > 0) {
        const raw = queryValue(src.query, "auth_token");
        if (raw.len > 0 and raw.len <= max_credential) {
            var decoded: [max_credential]u8 = undefined;
            if (percentDecode(&decoded, raw)) |value| {
                if (queryCredentials(a, value)) |c| {
                    defer freeCredentials(a, c);
                    if (credentialsAuthorize(secret, c, now_s)) {
                        if (secretEql(secret, c.pass)) return true;
                        return !revoked.check(c.pass);
                    }
                }
            }
        }
    }
    if (src.cookie.len > 0 and src.cookie.len <= max_credential) {
        if (verifySessionToken(secret, src.cookie, now_s)) return !revoked.check(src.cookie);
    }
    return false;
}

const Entry = struct { code: []u8, host: []u8, expires_s: u64, uses: u8 };
/// Pairing codes. No internal locking: the caller serialises access.
/// Entries keep insertion order, so capacity eviction drops the oldest first. A
/// default value (`.{}`) is inert until `init`; `deinit` on such a value, and a
/// second `deinit`, are no-ops.
pub const PairCodes = struct {
    a: Allocator = undefined,
    items: std.ArrayList(Entry) = .empty,
    ready: bool = false,
    /// Binds the store to `a`. Does not allocate until the first `issue`.
    pub fn init(a: Allocator) PairCodes {
        return .{ .a = a, .ready = true };
    }
    /// Frees one entry's owned slices.
    fn freeEntry(self: *PairCodes, e: Entry) void {
        self.a.free(e.code);
        self.a.free(e.host);
    }
    /// Frees every code and the list. Safe on a default value and twice.
    pub fn deinit(self: *PairCodes) void {
        if (!self.ready) return;
        for (self.items.items) |e| self.freeEntry(e);
        self.items.deinit(self.a);
        self.items = .empty;
        self.ready = false;
    }
    /// Drops expired entries, then the oldest while at capacity.
    fn sweep(self: *PairCodes, now_s: u64) void {
        var i = self.items.items.len;
        while (i > 0) {
            i -= 1;
            if (self.items.items[i].expires_s >= now_s) continue;
            self.freeEntry(self.items.orderedRemove(i));
        }
        while (self.items.items.len >= pair_capacity) {
            self.freeEntry(self.items.orderedRemove(0));
        }
    }
    /// Issues an unbound code from the first 16 bytes of `random`. Kept for
    /// older clients and QR payloads that redeem on more than one address.
    pub fn issue(self: *PairCodes, now_s: u64, random: []const u8) ![]const u8 {
        return self.issueFor(now_s, random, "");
    }
    /// Issues a code from the first 16 bytes of `random`, optionally bound to
    /// `host` (the Host header without its port). An empty `host` stays
    /// unbound; a bound code is refused on every other host.
    ///
    /// Ownership: the returned slice belongs to the store, not the caller. It
    /// stays valid until that code is redeemed to its use cap, evicted, or the
    /// store is deinited; copy it if it must outlive that. A duplicate encoded
    /// code frees and replaces the old entry. Errors: `error.NotInitialised`,
    /// `error.NotEnoughRandom`, `error.Overflow`, `error.OutOfMemory`.
    pub fn issueFor(self: *PairCodes, now_s: u64, random: []const u8, host: []const u8) ![]const u8 {
        if (!self.ready) return error.NotInitialised;
        if (random.len < pair_random_bytes) return error.NotEnoughRandom;
        const expires_s = std.math.add(u64, now_s, pair_ttl_s) catch return error.Overflow;
        var enc: [pair_code_len]u8 = undefined;
        _ = std.base64.url_safe_no_pad.Encoder.encode(&enc, random[0..pair_random_bytes]);
        self.sweep(now_s);
        var i: usize = 0;
        while (i < self.items.items.len) : (i += 1) {
            if (!std.mem.eql(u8, self.items.items[i].code, &enc)) continue;
            self.freeEntry(self.items.orderedRemove(i));
            break;
        }
        const key = try self.a.dupe(u8, &enc);
        errdefer self.a.free(key);
        const bound = try self.a.dupe(u8, host);
        errdefer self.a.free(bound);
        try self.items.append(self.a, .{ .code = key, .host = bound, .expires_s = expires_s, .uses = 0 });
        return key;
    }
    /// Checks the code without host binding. False when unknown, expired or
    /// already spent; a bound code needs `redeemFor` with its host.
    pub fn redeem(self: *PairCodes, code: []const u8, now_s: u64) bool {
        return self.redeemFor(code, now_s, "");
    }
    /// Checks and spends one use of the code. False when unknown, expired,
    /// spent (`pair_max_uses`), or bound to another host. A browser reload or
    /// prefetch is handled by the route's cookie check, not by unlimited reuse.
    pub fn redeemFor(self: *PairCodes, code: []const u8, now_s: u64, host: []const u8) bool {
        if (!self.ready or code.len != pair_code_len) return false;
        for (self.items.items) |*entry| {
            if (!secretEql(entry.code, code)) continue;
            if (now_s > entry.expires_s) return false;
            if (entry.host.len > 0 and (host.len == 0 or !std.ascii.eqlIgnoreCase(entry.host, host))) return false;
            if (entry.uses >= pair_max_uses) return false;
            entry.uses += 1;
            return true;
        }
        return false;
    }
    /// Stored codes, including expired ones not yet swept.
    pub fn len(self: *const PairCodes) usize {
        return self.items.items.len;
    }
};

// ---------------------------------------------------------------------------
const testing = std.testing;
fn encB64(buf: []u8, text: []const u8) []const u8 {
    return std.base64.standard.Encoder.encode(buf, text);
}
fn basicHeader(buf: []u8, plain: []const u8) ![]const u8 {
    var tmp: [256]u8 = undefined;
    return std.fmt.bufPrint(buf, "Basic {s}", .{encB64(&tmp, plain)});
}
fn fill(buf: *[pair_random_bytes]u8, seed: usize) void {
    buf[0] = @truncate(seed);
    buf[1] = @truncate(seed >> 8);
    for (buf[2..]) |*b| b.* = 0x5a;
}

test "parseBasic: padded, unpadded, malformed" {
    const a = testing.allocator;
    var buf: [128]u8 = undefined;
    var tmp: [128]u8 = undefined;
    const c = parseBasic(a, try basicHeader(&buf, "oi:secret!")) orelse return error.TestExpectedBasic;
    defer freeCredentials(a, c);
    try testing.expectEqualStrings("oi", c.user);
    try testing.expectEqualStrings("secret!", c.pass);
    const bare = try std.fmt.bufPrint(&buf, "basic {s}", .{std.mem.trimEnd(u8, encB64(&tmp, "oi:secret!"), "=")});
    const c2 = parseBasic(a, bare) orelse return error.TestExpectedBasic;
    defer freeCredentials(a, c2);
    try testing.expectEqualStrings("secret!", c2.pass);
    for ([_][]const u8{ "", "Basic", "Basic ", "Bearer abc", "Basic !!!!", "Basic bm9jb2xvbg==" }) |h| try testing.expect(parseBasic(a, h) == null);
    var big: [max_header + 1]u8 = @splat('A');
    @memcpy(big[0..6], "Basic ");
    try testing.expect(parseBasic(a, &big) == null);
}
test "authorize: secret, wrong secret, disabled auth, token errors" {
    const a = testing.allocator;
    var buf: [128]u8 = undefined;
    try testing.expect(authorize(a, "secret", .{ .authorization = try basicHeader(&buf, "oi:secret") }, 1000));
    try testing.expect(!authorize(a, "secret", .{ .authorization = try basicHeader(&buf, "oi:nope") }, 1000));
    try testing.expect(!authorize(a, "secret", .{ .authorization = try basicHeader(&buf, "bob:secret") }, 1000));
    try testing.expect(!authorize(a, "secret", .{}, 1000) and authorize(a, "", .{}, 1000));
    try testing.expectError(error.EmptySecret, issueSessionToken(a, "", 0, 60, "n"));
    try testing.expectError(error.EmptyNonce, issueSessionToken(a, "secret", 0, 60, ""));
    try testing.expectError(error.Overflow, issueSessionToken(a, "secret", std.math.maxInt(u64), 1, "n"));
}
test "session tokens: unique per nonce, expiry boundary, tampering, junk" {
    const a = testing.allocator;
    const t1 = try issueSessionToken(a, "secret", 1000, 60, "0123456789a");
    defer a.free(t1);
    const t2 = try issueSessionToken(a, "secret", 1000, 60, "0123456789b");
    defer a.free(t2);
    // Two devices pairing in the same second hold different tokens.
    try testing.expect(!std.mem.eql(u8, t1, t2));
    try testing.expect(t1.len <= 96);
    try testing.expect(verifySessionToken("secret", t1, 1000) and verifySessionToken("secret", t1, 1060));
    try testing.expect(!verifySessionToken("secret", t1, 1061));
    try testing.expect(!verifySessionToken("another", t1, 1000) and !verifySessionToken("", t1, 1000));
    var buf: [128]u8 = undefined;
    try testing.expect(verifySessionToken("secret", try std.fmt.bufPrint(&buf, "{s}=", .{t1}), 1000));
    const tampered = try a.dupe(u8, t1);
    defer a.free(tampered);
    tampered[tampered.len - 1] = if (tampered[tampered.len - 1] == 'A') 'B' else 'A';
    try testing.expect(!verifySessionToken("secret", tampered, 1000));
    // Swapping the nonce while keeping the MAC is refused.
    const dot1 = std.mem.findScalar(u8, t1, '.').?;
    const dot2 = std.mem.findScalar(u8, t1[dot1 + 1 ..], '.').? + dot1 + 1;
    try testing.expect(!verifySessionToken("secret", try std.fmt.bufPrint(&buf, "{s}.0123456789b{s}", .{ t1[0..dot1], t1[dot2..] }), 1000));
    // The older `<expiry>.<mac>` form still verifies.
    const old_mac = macOf(deriveKey("secret"), "1060");
    var mac_buf: [mac_b64_len]u8 = undefined;
    const old = try std.fmt.bufPrint(&buf, "1060.{s}", .{std.base64.url_safe_no_pad.Encoder.encode(&mac_buf, &old_mac)});
    try testing.expect(verifySessionToken("secret", old, 1060) and !verifySessionToken("secret", old, 1061));
    for ([_][]const u8{ "", "1000", "x.abcdef", "1000.abcdef", "1000..abcdef", "1000.nonce." }) |junk| try testing.expect(!verifySessionToken("secret", junk, 1000));
}
test "authorize: query, percent encoding, cookie, oversize" {
    const a = testing.allocator;
    var buf: [2048]u8 = undefined;
    var tmp: [2048]u8 = undefined;
    var tmp2: [2048]u8 = undefined;
    const query = try std.fmt.bufPrint(&buf, "x=1&auth_token={s}", .{encB64(&tmp, "oi:secret")});
    try testing.expect(authorize(a, "secret", .{ .query = query }, 1000));
    const encoded = try std.fmt.bufPrint(&buf, "auth_token={s}%3D%3D", .{std.mem.trimEnd(u8, encB64(&tmp, "oi:secret!"), "=")});
    try testing.expect(authorize(a, "secret!", .{ .query = encoded }, 1000));
    const token = try issueSessionToken(a, "secret", 1000, 60, "cookie12345");
    defer a.free(token);
    const token_query = try std.fmt.bufPrint(&buf, "auth_token={s}", .{encB64(&tmp, try std.fmt.bufPrint(&tmp2, "oi:{s}", .{token}))});
    try testing.expect(authorize(a, "secret", .{ .query = token_query }, 1000));
    try testing.expect(!authorize(a, "secret", .{ .query = token_query }, 1061));
    const bad_query = try std.fmt.bufPrint(&buf, "auth_token={s}", .{encB64(&tmp, "oi:nope")});
    try testing.expect(!authorize(a, "secret", .{ .query = bad_query }, 1000));
    try testing.expect(!authorize(a, "secret", .{ .query = "auth_token=!!!" }, 1000));
    try testing.expect(!authorize(a, "secret", .{ .query = "y=2" }, 1000));
    try testing.expect(authorize(a, "secret", .{ .cookie = token }, 1060) and !authorize(a, "secret", .{ .cookie = token }, 1061));
    try testing.expect(!authorize(a, "secret", .{ .cookie = "secret" }, 1000));
    var oversized: [max_credential + 1]u8 = @splat('A');
    try testing.expect(!authorize(a, "secret", .{ .query = try std.fmt.bufPrint(&buf, "auth_token={s}", .{&oversized}) }, 0));
    try testing.expect(!authorize(a, "secret", .{ .cookie = &oversized }, 0));
    var source: [387]u8 = undefined;
    @memcpy(source[0..9], "oi:secret");
    @memset(source[9..], 'x');
    var enc_buf: [516]u8 = undefined;
    const enc = std.base64.standard.Encoder.encode(&enc_buf, &source);
    try testing.expectEqual(@as(usize, 516), enc.len);
    try testing.expect(!authorize(a, "secret", .{ .query = try std.fmt.bufPrint(&buf, "auth_token={s}", .{enc}) }, 0));
}
test "pairing codes: TTL boundary, reuse, collision, errors, deinit" {
    var pairs = PairCodes.init(testing.allocator);
    defer pairs.deinit();
    var random: [pair_random_bytes]u8 = undefined;
    fill(&random, 1);
    var code: [pair_code_len]u8 = undefined;
    @memcpy(&code, try pairs.issue(1000, &random));
    try testing.expect(pairs.redeem(&code, 1000 + pair_ttl_s));
    // A link is reused: a reload, a prefetch or a second device must work.
    try testing.expect(pairs.redeem(&code, 1000 + pair_ttl_s));
    try testing.expect(!pairs.redeem("unknown", 1000));
    @memcpy(&code, try pairs.issue(1000, &random));
    try testing.expect(!pairs.redeem(&code, 1000 + pair_ttl_s + 1));
    var first: [pair_code_len]u8 = undefined;
    var second: [pair_code_len]u8 = undefined;
    const before = pairs.len();
    fill(&random, 7);
    @memcpy(&first, try pairs.issue(1000, &random));
    @memcpy(&second, try pairs.issue(1000, &random));
    try testing.expectEqualStrings(&first, &second);
    // A duplicate code replaces its entry instead of appending one.
    try testing.expectEqual(before + 1, pairs.len());
    try testing.expect(pairs.redeem(&second, 1000));
    try testing.expect(pairs.redeem(&first, 1000));
    var short: [pair_random_bytes - 1]u8 = @splat(1);
    try testing.expectError(error.NotEnoughRandom, pairs.issue(0, &short));
    try testing.expectError(error.Overflow, pairs.issue(std.math.maxInt(u64), &random));
    var inert: PairCodes = .{};
    inert.deinit();
    inert.deinit();
    try testing.expectEqual(@as(usize, 0), inert.len());
    try testing.expectError(error.NotInitialised, inert.issue(0, &random));
    try testing.expect(!inert.redeem("any", 0));
    pairs.deinit();
    pairs.deinit();
}
test "pairing codes: swept at capacity, oldest evicted at capacity" {
    var random: [pair_random_bytes]u8 = undefined;
    var oldest: [pair_code_len]u8 = undefined;
    var code: [pair_code_len]u8 = undefined;
    var pairs = PairCodes.init(testing.allocator);
    defer pairs.deinit();
    var i: usize = 0;
    while (i < pair_capacity) : (i += 1) {
        fill(&random, i);
        if (i == 0) @memcpy(&oldest, try pairs.issue(1000, &random)) else _ = try pairs.issue(1000, &random);
    }
    try testing.expectEqual(@as(usize, pair_capacity), pairs.len());
    fill(&random, pair_capacity);
    @memcpy(&code, try pairs.issue(1000 + pair_ttl_s + 1, &random));
    try testing.expectEqual(@as(usize, 1), pairs.len());
    try testing.expect(pairs.redeem(&code, 1000 + pair_ttl_s + 1) and !pairs.redeem(&oldest, 1000 + pair_ttl_s + 1));
    var evict = PairCodes.init(testing.allocator);
    defer evict.deinit();
    i = 0;
    while (i < pair_capacity) : (i += 1) {
        fill(&random, i);
        if (i == 0) @memcpy(&oldest, try evict.issue(1000, &random)) else _ = try evict.issue(1000, &random);
    }
    fill(&random, pair_capacity);
    @memcpy(&code, try evict.issue(1000, &random));
    try testing.expectEqual(@as(usize, pair_capacity), evict.len());
    try testing.expect(!evict.redeem(&oldest, 1000) and evict.redeem(&code, 1000));
}

test "pairing codes: use cap and host binding" {
    var pairs = PairCodes.init(testing.allocator);
    defer pairs.deinit();
    var seed: [pair_random_bytes]u8 = undefined;
    var unbound: [pair_code_len]u8 = undefined;
    fill(&seed, 41);
    @memcpy(&unbound, try pairs.issue(1000, &seed));
    var i: u8 = 0;
    while (i < pair_max_uses) : (i += 1) try testing.expect(pairs.redeemFor(&unbound, 1000, "box.example"));
    try testing.expect(!pairs.redeemFor(&unbound, 1000, "box.example"));

    fill(&seed, 42);
    var bound: [pair_code_len]u8 = undefined;
    @memcpy(&bound, try pairs.issueFor(1000, &seed, "box.example"));
    try testing.expect(!pairs.redeemFor(&bound, 1000, "evil.example"));
    try testing.expect(!pairs.redeemFor(&bound, 1000, ""));
    try testing.expect(!pairs.redeem(&bound, 1000));
    try testing.expect(pairs.redeemFor(&bound, 1000, "BOX.EXAMPLE"));
    try testing.expect(pairs.redeemFor(&bound, 1000, "box.example"));

    // A duplicate replaces the entry, so its uses reset and its binding updates.
    fill(&seed, 43);
    var dup: [pair_code_len]u8 = undefined;
    @memcpy(&dup, try pairs.issueFor(1000, &seed, "a.example"));
    @memcpy(&bound, try pairs.issueFor(1000, &seed, "b.example"));
    try testing.expect(pairs.redeemFor(&dup, 1000, "b.example"));
    try testing.expect(!pairs.redeemFor(&dup, 1000, "a.example"));
}

test "a pair batch: one code per link, same expiry, both usable" {
    var pairs = PairCodes.init(testing.allocator);
    defer pairs.deinit();
    const now: u64 = 5000;
    var seed: [pair_random_bytes]u8 = undefined;
    var local: [pair_code_len]u8 = undefined;
    var remote: [pair_code_len]u8 = undefined;
    fill(&seed, 11);
    @memcpy(&local, try pairs.issue(now, &seed));
    fill(&seed, 12);
    @memcpy(&remote, try pairs.issue(now, &seed));
    try testing.expect(!std.mem.eql(u8, &local, &remote));
    try testing.expectEqual(@as(usize, 2), pairs.len());

    // Redeeming one code leaves the other device's code live too.
    try testing.expect(pairs.redeem(&local, now + 10));
    try testing.expect(pairs.redeem(&remote, now + pair_ttl_s));
    try testing.expect(pairs.redeem(&local, now + 10));

    // A redemption neither extends nor shortens the other code's life.
    fill(&seed, 21);
    @memcpy(&local, try pairs.issue(now, &seed));
    fill(&seed, 22);
    @memcpy(&remote, try pairs.issue(now, &seed));
    try testing.expect(pairs.redeem(&remote, now + 1));
    try testing.expect(pairs.redeem(&local, now + pair_ttl_s));

    fill(&seed, 31);
    @memcpy(&local, try pairs.issue(now, &seed));
    fill(&seed, 32);
    @memcpy(&remote, try pairs.issue(now, &seed));
    try testing.expect(!pairs.redeem(&local, now + pair_ttl_s + 1));
    try testing.expect(pairs.redeem(&remote, now + pair_ttl_s));
}

test "a pair batch never exceeds the outstanding-code cap" {
    var pairs = PairCodes.init(testing.allocator);
    defer pairs.deinit();
    var seed: [pair_random_bytes]u8 = undefined;
    var i: usize = 0;
    while (i < pair_capacity - 1) : (i += 1) {
        fill(&seed, i);
        _ = try pairs.issue(1000, &seed);
    }
    var batch: [2][pair_code_len]u8 = undefined;
    fill(&seed, pair_capacity);
    @memcpy(&batch[0], try pairs.issue(1000, &seed));
    fill(&seed, pair_capacity + 1);
    @memcpy(&batch[1], try pairs.issue(1000, &seed));
    try testing.expectEqual(@as(usize, pair_capacity), pairs.len());
    try testing.expect(pairs.redeem(&batch[0], 1000) and pairs.redeem(&batch[1], 1000));
}

test "authorize: bearer secret and bearer session token" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const secret = "bearer-secret";

    const bearer = try std.fmt.allocPrint(a, "Bearer {s}", .{secret});
    const tok = try issueSessionToken(a, secret, 7000, 60, "bearer12345");
    const bearer_tok = try std.fmt.allocPrint(a, "bearer {s}", .{tok});
    const wrong = try std.fmt.allocPrint(a, "Bearer nope", .{});

    try std.testing.expect(authorize(a, secret, .{ .authorization = bearer }, 7000));
    try std.testing.expect(authorize(a, secret, .{ .authorization = bearer_tok }, 7000));
    try std.testing.expect(!authorize(a, secret, .{ .authorization = bearer_tok }, 8000));
    try std.testing.expect(!authorize(a, secret, .{ .authorization = wrong }, 7000));
    try std.testing.expect(!authorize(a, "other", .{ .authorization = bearer }, 7000));
    try std.testing.expect(parseBearer("Bearer x") != null);
    try std.testing.expect(parseBearer("Basic x") == null);
    try std.testing.expect(parseBearer("Bearer ") == null);
}

test "authorizeWith rejects a revoked session token, never the secret" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const now: u64 = 1_700_000_000;
    const token = try issueSessionToken(a, "s3cret", now, 300, "revoke12345");
    const header = try std.fmt.allocPrint(a, "Bearer {s}", .{token});
    const src: Source = .{ .authorization = header, .query = "", .cookie = "" };

    const Ctx = struct { revoked: []const u8 };
    const revokes = struct {
        fn is(ctx: ?*const anyopaque, t: []const u8) bool {
            const c: *const Ctx = @constCast(@ptrCast(@alignCast(ctx.?)));
            return std.mem.eql(u8, c.revoked, t);
        }
    }.is;
    const ctx: Ctx = .{ .revoked = token };
    const check: Revoked = .{ .ctx = &ctx, .is = revokes };

    try std.testing.expect(authorizeWith(a, "s3cret", src, now, .{}));
    try std.testing.expect(!authorizeWith(a, "s3cret", src, now, check));

    // The server secret is not a paired token and cannot be revoked this way.
    const always = struct {
        fn is(_: ?*const anyopaque, _: []const u8) bool {
            return true;
        }
    }.is;
    const secret_src: Source = .{ .authorization = "Bearer s3cret", .query = "", .cookie = "" };
    try std.testing.expect(authorizeWith(a, "s3cret", secret_src, now, .{ .is = always }));
}
