//! `oi render [file|-] [--all] [--width N] [--plain]`: the transcript renderer
//! without a terminal and without a model.
//!
//! It feeds markdown through the same `markdown.renderAll` that the full-screen
//! UI uses for replies, so rendering can be checked in a pipe, in a snapshot
//! test, or by eye, with no TTY and no provider call.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const Md = @import("markdown.zig");
const oi = @import("oi");
const util = oi.util;

/// Every construct the renderer claims to support, in one document.
pub const fixture =
    \\# Heading one
    \\## Heading two with `inline code`
    \\### Heading three
    \\
    \\A paragraph with **bold text**, *italic text*, ***both***, ~~struck out~~,
    \\`inline code`, and a [link to docs](https://example.com/docs). It also has
    \\a very long sentence that must wrap at the width the terminal reports, so
    \\the renderer has to break it between words rather than mid-word.
    \\
    \\- first bullet
    \\- second bullet with **bold**
    \\  - nested bullet
    \\    - deeper bullet
    \\- [x] a finished task
    \\- [ ] an open task
    \\
    \\1. first numbered
    \\2. second numbered
    \\   1. nested numbered
    \\
    \\> a quoted line
    \\> a second quoted line with `code`
    \\
    \\```zig
    \\const std = @import("std");
    \\pub fn main() void {
    \\    std.debug.print("hi\n", .{});
    \\}
    \\```
    \\
    \\An indented code block:
    \\
    \\    let x = 1;
    \\    let y = 2;
    \\
    \\| column a | column b | column c |
    \\| --- | --- | --- |
    \\| one | two | three |
    \\| a longer cell here | 42 | `x` |
    \\
    \\```mermaid
    \\flowchart TD
    \\  A[Start] --> B{Ready?}
    \\  B -->|yes| C[Go]
    \\  B -->|no| D[Wait]
    \\```
    \\
    \\---
    \\
    \\Final paragraph after a rule, with a bare URL https://example.org and
    \\<https://example.net>.
;

/// `oi render --fixture mermaid`: the two diagram types that get a drawing.
pub const mermaid_fixture =
    \\```mermaid
    \\flowchart TD
    \\  A[Start] --> B{Works?}
    \\  B -->|yes| C[Ship]
    \\  B -->|no| A
    \\```
    \\
    \\```mermaid
    \\sequenceDiagram
    \\  User->>Daemon: pair
    \\  Daemon-->>User: cookie
    \\```
;

pub fn run(a: Allocator, io: Io, rest: []const []const u8) !u8 {
    var width: usize = 80;
    var plain = false;
    var use_fixture = false;
    var fixture_name: []const u8 = "";
    var source: []const u8 = "";
    var i: usize = 0;
    while (i < rest.len) : (i += 1) {
        const arg = rest[i];
        if (std.mem.eql(u8, arg, "--all")) {
            use_fixture = true;
        } else if (std.mem.eql(u8, arg, "--fixture")) {
            use_fixture = true;
            // `--fixture mermaid` selects a named document.
            if (i + 1 < rest.len and rest[i + 1].len > 0 and rest[i + 1][0] != '-') {
                i += 1;
                fixture_name = rest[i];
            }
        } else if (std.mem.eql(u8, arg, "--plain")) {
            plain = true;
        } else if (std.mem.eql(u8, arg, "--width")) {
            i += 1;
            if (i >= rest.len) {
                std.debug.print("oi render: --width needs a number\n", .{});
                return 2;
            }
            width = std.fmt.parseInt(usize, rest[i], 10) catch {
                std.debug.print("oi render: --width needs a number\n", .{});
                return 2;
            };
        } else {
            source = arg;
        }
    }

    var text: []const u8 = fixture;
    if (use_fixture and std.mem.eql(u8, fixture_name, "mermaid")) text = mermaid_fixture;
    if (!use_fixture and source.len > 0) {
        if (std.mem.eql(u8, source, "-")) {
            var buf: [64 * 1024]u8 = undefined;
            var r = Io.File.stdin().readerStreaming(io, &buf);
            text = r.interface.allocRemaining(a, .limited(16 << 20)) catch {
                std.debug.print("oi render: cannot read stdin\n", .{});
                return 1;
            };
        } else {
            text = util.readFile(a, io, source, 16 << 20) orelse {
                std.debug.print("oi render: cannot read {s}\n", .{source});
                return 1;
            };
        }
    }

    const ansi = Md.renderAll(a, text, if (width == 0) 80 else width) catch {
        std.debug.print("oi render: out of memory\n", .{});
        return 1;
    };
    const body = if (plain) try stripAnsi(a, ansi) else ansi;

    var buf: [8 * 1024]u8 = undefined;
    var w = Io.File.stdout().writerStreaming(io, &buf);
    try w.interface.writeAll(body);
    try w.interface.flush();
    return 0;
}

/// The text without ANSI escape sequences, for a snapshot or a diff.
fn stripAnsi(a: Allocator, s: []const u8) Allocator.Error![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    try out.ensureTotalCapacity(a, s.len);
    var i: usize = 0;
    while (i < s.len) {
        if (s[i] != 0x1b) {
            try out.append(a, s[i]);
            i += 1;
            continue;
        }
        i += 1;
        if (i >= s.len) break;
        if (s[i] == '[') {
            // CSI: parameters, then a final byte in 0x40..0x7e.
            i += 1;
            while (i < s.len and !(s[i] >= 0x40 and s[i] <= 0x7e)) i += 1;
            if (i < s.len) i += 1;
        } else {
            i += 1;
        }
    }
    return out.toOwnedSlice(a);
}
