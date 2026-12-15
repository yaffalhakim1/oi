//! Streaming Markdown → ANSI for assistant replies on a terminal. Text is
//! rendered as it arrives: only the start of a line (until its block kind is
//! known) and a trailing '*' wait for more input. Inline styles end at the
//! end of a line, so a stray marker cannot restyle the rest of the reply.

const std = @import("std");
const Allocator = std.mem.Allocator;
const term = @import("term.zig");
const Mermaid = @import("mermaid.zig");
const md_table = @import("md_table.zig");

pub const accent = "\x1b[36m";
pub const bold = "\x1b[1m";
pub const dim = "\x1b[2m";
pub const reset = "\x1b[0m";

const Block = enum { para, heading, quote, bullet, code, fence_open, fence_close, rule };

pub const Md = @This();

gpa: Allocator,
/// The current line, rendered up to `done`.
line: std.ArrayList(u8) = .empty,
done: usize = 0,
/// Where the block's text starts, after its markup.
start: usize = 0,
block: Block = .para,
/// Heading level.
level: usize = 0,
decided: bool = false,
/// Something visible is printed on the current line.
col: bool = false,
fence: bool = false,
in_bold: bool = false,
in_italic: bool = false,
in_strike: bool = false,
in_code: bool = false,
out: std.ArrayList(u8) = .empty,
/// Columns for rules; 0 asks the terminal.
width: usize = 0,
/// A ```mermaid body is held back: the diagram is drawn from the whole block,
/// so its lines wait here until the closing fence.
mermaid: std.ArrayList(u8) = .empty,
mermaid_on: bool = false,
/// A GFM table waits first for its separator line and then for its last row.
tbl: enum { none, held, on } = .none,
tbl_head: std.ArrayList(u8) = .empty,
tbl_rows: std.ArrayList([]u8) = .empty,

pub fn init(gpa: Allocator) Md {
    return .{ .gpa = gpa };
}

pub fn deinit(md: *Md) void {
    md.line.deinit(md.gpa);
    md.out.deinit(md.gpa);
    md.mermaid.deinit(md.gpa);
    for (md.tbl_rows.items) |row| md.gpa.free(row);
    md.tbl_rows.deinit(md.gpa);
    md.tbl_head.deinit(md.gpa);
}

fn emit(md: *Md, s: []const u8) void {
    md.out.appendSlice(md.gpa, s) catch {};
}

/// Renders a chunk of streamed text; returns what to print (valid until the
/// next call). O(N) — scans lines in-place without shifting the remaining buffer
/// per newline.
pub fn feed(md: *Md, text: []const u8) []const u8 {
    md.out.clearRetainingCapacity();
    if (text.len == 0) return md.out.items;

    var rest = text;
    if (md.line.items.len > 0) {
        if (std.mem.findScalar(u8, rest, '\n')) |nl| {
            md.line.appendSlice(md.gpa, rest[0..nl]) catch return text;
            md.completeLine(md.line.items);
            md.line.clearRetainingCapacity();
            rest = rest[nl + 1 ..];
        } else {
            md.line.appendSlice(md.gpa, rest) catch return text;
            md.renderSlice(md.line.items, false);
            return md.out.items;
        }
    }

    // md.line is now empty: render every complete line directly from `rest` (zero copy).
    while (std.mem.findScalar(u8, rest, '\n')) |nl| {
        const cur = rest[0..nl];
        md.completeLine(cur);
        rest = rest[nl + 1 ..];
    }

    if (rest.len > 0) {
        md.line.appendSlice(md.gpa, rest) catch return text;
        md.renderSlice(md.line.items, false);
    }
    return md.out.items;
}

/// Renders only complete `\n`-terminated lines from `text` into `md.out` and
/// returns the rendered ANSI slice along with how many bytes of `text` were
/// consumed. Used by the TUI for O(N) incremental streaming layout.
pub fn feedCompleteLines(md: *Md, text: []const u8) struct { ansi: []const u8, consumed: usize } {
    md.out.clearRetainingCapacity();
    const last_nl = std.mem.findScalarLast(u8, text, '\n') orelse return .{ .ansi = &.{}, .consumed = 0 };
    var rest = text[0 .. last_nl + 1];
    while (std.mem.findScalar(u8, rest, '\n')) |nl| {
        const cur = rest[0..nl];
        md.completeLine(cur);
        rest = rest[nl + 1 ..];
    }
    return .{ .ansi = md.out.items, .consumed = last_nl + 1 };
}

/// Renders a single trailing incomplete line using `md`'s current fence/width
/// state without mutating `md`. Output is allocated in `a`.
pub fn renderTrailingLine(md: *const Md, a: Allocator, line: []const u8) Allocator.Error![]const u8 {
    // A half-arrived line inside a mermaid fence is not shown as code: the
    // diagram replaces the whole block once the fence closes.
    if (md.mermaid_on) return &.{};
    // An open table would show a raw row; the finished table replaces it.
    if (md.tbl != .none) return &.{};
    var tmp: Md = .{ .gpa = a, .fence = md.fence, .width = md.width };
    try tmp.out.ensureTotalCapacity(a, line.len + 32);
    tmp.renderSlice(line, true);
    if (tmp.col) tmp.emit(reset);
    return tmp.out.items;
}

/// One complete line, with a GFM table held back until its rows are known.
fn completeLine(md: *Md, s: []const u8) void {
    if (md.tableStep(s)) return;
    md.renderSlice(s, true);
    md.endLineSlice(s);
}

fn tableStep(md: *Md, s: []const u8) bool {
    if (md.fence) return false;
    switch (md.tbl) {
        .none => {
            if (!md_table.isHeader(s)) return false;
            md.tbl_head.clearRetainingCapacity();
            md.tbl_head.appendSlice(md.gpa, s) catch return false;
            md.tbl = .held;
            return true;
        },
        .held => {
            if (md_table.isSeparator(s)) {
                md.tbl = .on;
                return true;
            }
            // The held line was a paragraph line after all.
            const held = md.tbl_head.items;
            md.tbl = .none;
            md.renderSlice(held, true);
            md.endLineSlice(held);
            md.tbl_head.clearRetainingCapacity();
            return false;
        },
        .on => {
            if (md_table.isHeader(s)) {
                const row = md.gpa.dupe(u8, s) catch return true;
                md.tbl_rows.append(md.gpa, row) catch {
                    md.gpa.free(row);
                    return true;
                };
                return true;
            }
            md.drawTable();
            md.tbl = .none;
            return false;
        },
    }
}

fn drawTable(md: *Md) void {
    if (md.tbl_head.items.len == 0) return;
    const out = md_table.render(md.gpa, md.tbl_head.items, md.tbl_rows.items, md.width) catch "";
    if (out.len > 0) {
        md.emit(out);
        md.gpa.free(out);
    }
    for (md.tbl_rows.items) |row| md.gpa.free(row);
    md.tbl_rows.clearRetainingCapacity();
    md.tbl_head.clearRetainingCapacity();
}

fn flushTable(md: *Md) void {
    switch (md.tbl) {
        .on => md.drawTable(),
        .held => {
            const held = md.tbl_head.items;
            md.renderSlice(held, true);
            md.endLineSlice(held);
            md.tbl_head.clearRetainingCapacity();
        },
        .none => {},
    }
    md.tbl = .none;
}

pub const Finish = struct {
    text: []const u8,
    /// The output does not end with a newline.
    mid_line: bool,
};

/// Renders whatever is held back and resets for the next reply.
pub fn finish(md: *Md) Finish {
    md.out.clearRetainingCapacity();
    if (md.tbl != .none) md.flushTable();
    if (md.line.items.len > 0) md.renderSlice(md.line.items, true);
    // A reply that stops inside a mermaid fence still shows its diagram.
    if (md.mermaid_on) md.drawMermaid();
    const mid = md.col;
    if (md.col) md.emit(reset);
    md.line.clearRetainingCapacity();
    md.done = 0;
    md.decided = false;
    md.col = false;
    md.fence = false;
    md.in_bold = false;
    md.in_italic = false;
    md.in_strike = false;
    md.in_code = false;
    md.mermaid_on = false;
    md.tbl = .none;
    return .{ .text = md.out.items, .mid_line = mid };
}

/// Renders a whole reply at once (the full-screen UI's transcript) in a single
/// O(N) pass without intermediate copies.
pub fn renderAll(a: Allocator, text: []const u8, width: usize) Allocator.Error![]const u8 {
    var md: Md = .{ .gpa = a, .width = width };
    defer md.line.deinit(a);
    try md.out.ensureTotalCapacity(a, text.len + text.len / 4 + 32);
    var rest = text;
    while (std.mem.findScalar(u8, rest, '\n')) |nl| {
        const cur = rest[0..nl];
        md.completeLine(cur);
        rest = rest[nl + 1 ..];
    }
    if (rest.len > 0) {
        if (!md.tableStep(rest)) {
            md.renderSlice(rest, true);
            // No newline follows the last line, so a closing fence that ends
            // the reply would otherwise never reach endLineSlice and its
            // diagram would be dropped.
            if (md.decided and md.block == .fence_close) md.endLineSlice(rest);
        }
        if (md.col) md.emit(reset);
    }
    if (md.tbl != .none) md.flushTable();
    // An unterminated mermaid fence still shows its diagram.
    if (md.mermaid_on) md.drawMermaid();
    return md.out.items;
}

fn renderSlice(md: *Md, s: []const u8, final: bool) void {
    if (!md.decided) {
        const c = md.classify(s, final) orelse return;
        md.decided = true;
        md.block = c.block;
        md.done = c.skip;
        md.start = c.skip;
        md.openBlock(s);
    }
    switch (md.block) {
        .fence_open, .fence_close, .rule => return, // drawn at the end of the line
        .code => {
            if (!md.mermaid_on) md.emit(s[md.done..]);
            md.done = s.len;
        },
        else => md.inline_(s, final),
    }
    md.col = true;
}

const Class = struct { block: Block, skip: usize };

/// Block kind of a line and how many bytes of markup to drop; null while
/// the line so far could still become a different kind.
fn classify(md: *Md, s: []const u8, final: bool) ?Class {
    const t = std.mem.trimStart(u8, s, " ");
    const indent = s.len - t.len;
    if (!final and t.len == 0) return null;
    const could_be_fence = !final and t.len < 3 and std.mem.startsWith(u8, "```", t);
    if (md.fence) {
        if (could_be_fence) return null;
        return .{ .block = if (std.mem.startsWith(u8, t, "```")) .fence_close else .code, .skip = 0 };
    }
    if (could_be_fence) return null;
    if (std.mem.startsWith(u8, t, "```")) return .{ .block = .fence_open, .skip = 0 };
    if (t.len == 0) return .{ .block = .para, .skip = 0 };
    switch (t[0]) {
        '#' => {
            var n: usize = 0;
            while (n < t.len and t[n] == '#') n += 1;
            if (n == t.len and !final) return null;
            if (n < t.len and n <= 6 and t[n] == ' ') {
                md.level = n;
                return .{ .block = .heading, .skip = indent + n + 1 };
            }
        },
        '-', '*', '+', '_' => {
            const ch = t[0];
            var rule = true;
            var count: usize = 0;
            for (t) |x| {
                if (x == ch) {
                    count += 1;
                } else if (x != ' ') {
                    rule = false;
                    break;
                }
            }
            if (rule and !final) return null; // "- " or "--" so far
            if (rule and count >= 3 and ch != '+') return .{ .block = .rule, .skip = 0 };
            if (ch != '_' and t.len >= 2 and t[1] == ' ') return .{ .block = .bullet, .skip = indent + 2 };
        },
        '>' => {
            if (t.len == 1 and !final) return null;
            return .{ .block = .quote, .skip = indent + @as(usize, if (t.len > 1 and t[1] == ' ') 2 else 1) };
        },
        else => {},
    }
    return .{ .block = .para, .skip = 0 };
}

fn openBlock(md: *Md, s: []const u8) void {
    switch (md.block) {
        .bullet => {
            const indent = s.len - std.mem.trimStart(u8, s, " ").len;
            md.emit(s[0..indent]);
            const rest = s[md.done..];
            // Task lists carry their state in the marker: show it, do not print
            // the literal "[x] ".
            if (std.mem.startsWith(u8, rest, "[x] ") or std.mem.startsWith(u8, rest, "[X] ")) {
                md.emit("\x1b[32m✓\x1b[0m ");
                md.done += 4;
            } else if (std.mem.startsWith(u8, rest, "[ ] ")) {
                md.emit(accent ++ "·" ++ reset ++ " ");
                md.done += 4;
            } else {
                md.emit(accent ++ "•" ++ reset ++ " ");
            }
        },
        .quote => md.emit(dim ++ "│ " ++ reset),
        .code => {
            if (!md.mermaid_on) md.emit(dim ++ "│ " ++ reset);
        },
        else => {},
    }
    md.style();
}

fn style(md: *Md) void {
    md.emit(reset);
    switch (md.block) {
        .heading => md.emit(if (md.level == 1) "\x1b[1;4m" else bold),
        .quote => md.emit("\x1b[2;3m"),
        else => {},
    }
    if (md.in_bold) md.emit(bold);
    if (md.in_italic) md.emit("\x1b[3m");
    if (md.in_strike) md.emit("\x1b[9m");
    if (md.in_code) md.emit(accent);
}

fn isWord(ch: u8) bool {
    return ch >= 0x80 or std.ascii.isAlphanumeric(ch);
}

fn inline_(md: *Md, s: []const u8, final: bool) void {
    var i = md.done;
    while (i < s.len) {
        if (md.in_code) {
            const next_tick = std.mem.findScalarPos(u8, s, i, '`') orelse {
                md.emit(s[i..]);
                i = s.len;
                break;
            };
            if (next_tick > i) md.emit(s[i..next_tick]);
            md.in_code = false;
            md.style();
            i = next_tick + 1;
            continue;
        }
        const ch = s[i];
        switch (ch) {
            '`' => {
                md.in_code = true;
                md.style();
                i += 1;
            },
            '*' => {
                if (i + 1 >= s.len and !final) break; // "*" or "**"?
                if (i + 1 < s.len and s[i + 1] == '*') {
                    if (!md.in_bold) {
                        if (i + 2 >= s.len and !final) break;
                        if (i + 2 < s.len and s[i + 2] != ' ') {
                            md.in_bold = true;
                            md.style();
                            i += 2;
                            continue;
                        }
                    } else if (i > md.start and s[i - 1] != ' ') {
                        md.in_bold = false;
                        md.style();
                        i += 2;
                        continue;
                    }
                    md.emit("**");
                    i += 2;
                    continue;
                }
                const opens = !md.in_italic and i + 1 < s.len and s[i + 1] != ' ' and (i == md.start or !isWord(s[i - 1]));
                const closes = md.in_italic and i > md.start and s[i - 1] != ' ';
                if (opens or closes) {
                    md.in_italic = opens;
                    md.style();
                } else md.emit("*");
                i += 1;
            },
            '~' => {
                if (i + 1 < s.len and s[i + 1] == '~') {
                    if (!md.in_strike) {
                        md.in_strike = true;
                        md.style();
                        i += 2;
                        continue;
                    } else if (i > md.start and s[i - 1] != ' ') {
                        md.in_strike = false;
                        md.style();
                        i += 2;
                        continue;
                    }
                }
                md.emit("~");
                i += 1;
            },
            '[' => {
                // [label](url): the label underlined, the url dim beside it.
                const close = std.mem.findScalarPos(u8, s, i + 1, ']');
                if (close) |c| if (c + 2 < s.len and s[c + 1] == '(') {
                    if (std.mem.findScalarPos(u8, s, c + 2, ')')) |end| {
                        const label = s[i + 1 .. c];
                        const url = s[c + 2 .. end];
                        md.emit("\x1b[4m");
                        md.emit(label);
                        if (url.len > 0 and !std.mem.eql(u8, url, label)) {
                            md.emit(reset);
                            md.emit(dim);
                            md.emit(" (");
                            md.emit(url);
                            md.emit(")");
                        }
                        md.style();
                        i = end + 1;
                        continue;
                    }
                };
                md.emit("[");
                i += 1;
            },
            '<' => {
                // <https://…> and <mailto:…>: underline the address, no brackets.
                const end = std.mem.findScalarPos(u8, s, i + 1, '>');
                const url: ?[]const u8 = if (end) |e| blk: {
                    const inner = s[i + 1 .. e];
                    if (!std.mem.startsWith(u8, inner, "http://") and
                        !std.mem.startsWith(u8, inner, "https://") and
                        !std.mem.startsWith(u8, inner, "mailto:")) break :blk null;
                    break :blk inner;
                } else null;
                if (url) |u| {
                    md.emit("\x1b[4m");
                    md.emit(u);
                    md.style();
                    i = end.? + 1;
                    continue;
                }
                md.emit("<");
                i += 1;
            },
            else => {
                // Batch contiguous plain text until the next markdown marker.
                const next_mark = std.mem.findAnyPos(u8, s, i + 1, "`*~[<") orelse s.len;
                md.emit(s[i..next_mark]);
                i = next_mark;
            },
        }
    }
    md.done = i;
}

/// Draws the buffered ```mermaid body and empties the buffer.
fn drawMermaid(md: *Md) void {
    md.mermaid_on = false;
    if (md.mermaid.items.len == 0) return;
    const cols = if (md.width > 0) md.width else term.size().cols;
    const budget = if (cols > 0) cols else 80;
    if (Mermaid.render(md.gpa, md.mermaid.items, budget)) |drawn| {
        md.emit(reset);
        md.emit(drawn);
        md.emit(reset ++ "\n");
        md.gpa.free(drawn);
    } else |_| {
        // Out of memory: the source is still better than a lost block.
        md.emit(reset);
        md.emit(md.mermaid.items);
        md.emit(reset ++ "\n");
    }
    md.mermaid.clearRetainingCapacity();
}

fn endLineSlice(md: *Md, s: []const u8) void {
    if (md.block == .code and md.mermaid_on) {
        md.mermaid.appendSlice(md.gpa, s) catch {};
        md.mermaid.append(md.gpa, '\n') catch {};
        md.done = 0;
        md.decided = false;
        md.col = false;
        return;
    }
    switch (md.block) {
        .fence_open => {
            md.fence = true;
            const lang = std.mem.trim(u8, std.mem.trimStart(u8, std.mem.trim(u8, s, " \t\r"), "`"), " \t\r");
            if (std.mem.eql(u8, lang, "mermaid")) {
                md.mermaid_on = true;
                md.mermaid.clearRetainingCapacity();
            } else if (lang.len > 0) {
                md.emit(dim);
                md.emit(lang);
                md.emit(reset ++ "\n");
            }
        },
        .fence_close => {
            md.fence = false;
            if (md.mermaid_on) md.drawMermaid();
        },
        .rule => {
            const cols = if (md.width > 0) md.width else term.size().cols;
            const n = std.math.clamp(@as(isize, @intCast(cols)) - 6, 10, 80);
            md.emit(dim);
            for (0..@intCast(n)) |_| md.emit("─");
            md.emit(reset ++ "\n");
        },
        else => md.emit(reset ++ "\n"),
    }
    md.in_bold = false;
    md.in_italic = false;
    md.in_strike = false;
    md.in_code = false;
    md.done = 0;
    md.decided = false;
    md.col = false;
}

test "streamed markdown" {
    const gpa = std.testing.allocator;
    var md: Md = .init(gpa);
    defer md.deinit();
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(gpa);
    // split mid-marker: "**" must wait for the next chunk
    for ([_][]const u8{ "Got *", "*it**.\n- item\n# Head", "ing\n" }) |chunk| try out.appendSlice(gpa, md.feed(chunk));
    try out.appendSlice(gpa, md.finish().text);
    try std.testing.expectEqualStrings("\x1b[0mGot \x1b[0m\x1b[1mit\x1b[0m.\x1b[0m\n\x1b[36m•\x1b[0m \x1b[0mitem\x1b[0m\n\x1b[0m\x1b[1;4mHeading\x1b[0m\n", out.items);
}

test "incremental feedCompleteLines + renderTrailingLine matches renderAll" {
    const gpa = std.testing.allocator;
    const sample = "# Title\n\nSome **bold** and `code` text.\n- bullet one\n- bullet *two*\n```zig\nconst x = 1;\n```\n---\nfinal partial **line";
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const want = try Md.renderAll(a, sample, 80);

    var md: Md = .{ .gpa = gpa, .width = 80 };
    defer md.deinit();
    var got: std.ArrayList(u8) = .empty;
    defer got.deinit(gpa);
    var pos: usize = 0;
    // Feed in small irregular increments simulating token streaming
    var end: usize = 5;
    while (end <= sample.len) : (end = if (end == sample.len) sample.len + 1 else @min(end + 7, sample.len)) {
        const res = md.feedCompleteLines(sample[pos..end]);
        if (res.consumed > 0) {
            try got.appendSlice(gpa, res.ansi);
            pos += res.consumed;
        }
    }
    if (pos < sample.len) {
        const tail = try md.renderTrailingLine(a, sample[pos..]);
        try got.appendSlice(gpa, tail);
    }
    try std.testing.expectEqualStrings(want, got.items);
}

test "a GFM table becomes box rows" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const out = try renderAll(arena.allocator(), "| a | b |\n|---|:--:|\n| 1 | 2 |\n", 80);
    try std.testing.expect(std.mem.find(u8, out, "│") != null);
    try std.testing.expect(std.mem.find(u8, out, "├") != null);
    try std.testing.expect(std.mem.find(u8, out, "|---") == null);
}

test "a state diagram fence draws a diagram, not its source" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const out = try renderAll(arena.allocator(),
        \\```mermaid
        \\stateDiagram-v2
        \\[*] --> IDLE
        \\IDLE --> BUSY: start
        \\```
        \\
    , 80);
    try std.testing.expect(std.mem.find(u8, out, "stateDiagram-v2") == null);
    try std.testing.expect(std.mem.find(u8, out, "IDLE") != null);
}

test "a wide state diagram still renders its transitions" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const out = try renderAll(arena.allocator(),
        \\```mermaid
        \\stateDiagram-v2
        \\[*] --> INVALID_CODE: ticketCode unknown
        \\INVALID_CODE --> WRONG_PRODUCT: ticket belongs to another row
        \\WRONG_PRODUCT --> VOID: ticket void or refunded
        \\VOID --> ALREADY_CHECKED_IN: checkedInAt already set
        \\ALREADY_CHECKED_IN --> VALID: payable paid
        \\VALID --> SUCCESS: conditional update wins
        \\VALID --> ALREADY_CHECKED_IN: lost the update race
        \\```
        \\
    , 90);
    try std.testing.expect(std.mem.find(u8, out, "stateDiagram-v2") == null);
    try std.testing.expect(std.mem.find(u8, out, "ticketCode unknown") != null);
}

test "mermaid fence becomes a diagram, not a code block" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const out = try renderAll(a,
        \\before
        \\```mermaid
        \\flowchart TD
        \\  A[Start] --> B[End]
        \\```
        \\after
        \\
    , 80);
    try std.testing.expect(std.mem.find(u8, out, "Start") != null);
    try std.testing.expect(std.mem.find(u8, out, "End") != null);
    try std.testing.expect(std.mem.find(u8, out, "▼") != null);
    try std.testing.expect(std.mem.find(u8, out, "flowchart") == null);
    try std.testing.expect(std.mem.find(u8, out, "before") != null);
    try std.testing.expect(std.mem.find(u8, out, "after") != null);
}

test "strike, links and task boxes" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const out = try renderAll(a, "~~old~~ and [docs](https://x.y) plus\n- [x] done\n- [ ] open\n", 80);
    try std.testing.expect(std.mem.find(u8, out, "\x1b[9m") != null);
    try std.testing.expect(std.mem.find(u8, out, "~~") == null);
    try std.testing.expect(std.mem.find(u8, out, "\x1b[4mdocs") != null);
    try std.testing.expect(std.mem.find(u8, out, "(https://x.y)") != null);
    try std.testing.expect(std.mem.find(u8, out, "done") != null);
    try std.testing.expect(std.mem.find(u8, out, "[x]") == null);
    try std.testing.expect(std.mem.find(u8, out, "[ ]") == null);
    try std.testing.expect(std.mem.find(u8, out, "·") != null);
}
