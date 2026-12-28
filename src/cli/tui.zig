//! Full-screen terminal UI on the alternate screen. Top to bottom: header,
//! conversation, input box, status bar. The command menu, the approval
//! prompt and API key entry pop up above the input box. Drawing goes
//! through screen.zig's cell buffers, so a frame writes only what changed.
//!
//! The kernel is single-threaded (SQLite, QuickJS), so turns run on this
//! thread. While a turn waits on the model stream or on tools the kernel
//! calls `tick_hook`, which reads keys and redraws. stdout and stderr go to
//! a pipe while the UI runs, so anything children or plugins print lands in
//! the conversation instead of over the screen.

const std = @import("std");
const builtin = @import("builtin");
const oi = @import("oi");
const term = @import("term.zig");
const scr = @import("screen.zig");
const theme = @import("theme.zig");
const vcs = oi.api.vcs;
const Md = @import("markdown.zig");
const repl = @import("repl.zig");
const qdialog = @import("question_dialog.zig");
const clipboard = @import("clipboard.zig");
const osc = @import("osc.zig");
const think = @import("thinking.zig");
const call = @import("tool_call.zig");
const AgentStrip = @import("agent_strip.zig");
const AgentView = @import("agent_strip_view.zig");
const queue_view = @import("queue_view.zig");
const inbox = oi.inbox;
const Allocator = std.mem.Allocator;
const Io = std.Io;
const Kernel = oi.Kernel;
const util = oi.util;
const json = oi.json;
const Key = term.Key;
const Style = scr.Style;
const Cell = scr.Cell;
const Buf = scr.Buf;
const Choice = repl.Choice;

const accent = Md.accent;
const bold = Md.bold;
const dim = Md.dim;
const reset = Md.reset;

const menu_rows = 8;
const history_max = 500;

fn nowMs(io: Io) i64 {
    return util.monoMs(io);
}

/// `t` was set less than `ms` ago.
fn armed(io: Io, t: i64, ms: i64) bool {
    return t != 0 and nowMs(io) - t < ms;
}

fn runeBytes(r: u21, buf: *[4]u8) []const u8 {
    const n = std.unicode.utf8Encode(r, buf) catch return "";
    return buf[0..n];
}

fn runesToString(a: Allocator, runes: []const u21) []const u8 {
    var out: std.ArrayList(u8) = .empty;
    for (runes) |r| {
        var b: [4]u8 = undefined;
        out.appendSlice(a, runeBytes(r, &b)) catch break;
    }
    return out.items;
}

// ---- the composer's line editor -------------------------------------------------------

pub const Action = enum { none, submit, exit, edit, shell, undo, model, agent };

/// A screen row of the draft: runes [start, end).
const Row = struct { start: usize, end: usize };

const Layout = struct {
    rows: []Row,
    crow: usize,
    ccol: i32,
};

/// Splits the draft into screen rows of at most `w` columns (newlines start
/// a row) and finds the cursor's row and column.
fn layoutDraft(a: Allocator, d: []const u21, cur: usize, w: i32) Layout {
    var rows: std.ArrayList(Row) = .empty;
    var start: usize = 0;
    var col: i32 = 0;
    var crow: usize = 0;
    var ccol: i32 = 0;
    for (d, 0..) |r, i| {
        if (i == cur) {
            crow = rows.items.len;
            ccol = col;
        }
        if (r == '\n') {
            rows.append(a, .{ .start = start, .end = i }) catch {};
            start = i + 1;
            col = 0;
            continue;
        }
        const rw = scr.runeWidth(r);
        if (col + rw > w) {
            rows.append(a, .{ .start = start, .end = i }) catch {};
            start = i;
            col = 0;
            if (i == cur) {
                crow = rows.items.len;
                ccol = 0;
            }
        }
        col += rw;
    }
    if (cur == d.len) {
        if (col >= w) {
            rows.append(a, .{ .start = start, .end = d.len }) catch {};
            start = d.len;
            col = 0;
        }
        crow = rows.items.len;
        ccol = col;
    }
    rows.append(a, .{ .start = start, .end = d.len }) catch {};
    return .{ .rows = rows.items, .crow = crow, .ccol = ccol };
}

/// Index in `row` nearest to column `col`.
fn indexAtCol(d: []const u21, row: Row, col: i32) usize {
    var c: i32 = 0;
    for (row.start..row.end) |i| {
        if (c >= col) return i;
        c += scr.runeWidth(d[i]);
    }
    return row.end;
}

fn isWordRune(r: u21) bool {
    return r != ' ' and r != '\n' and r != '\t' and r != '/' and r != '-' and r != '.';
}

const Mention = struct { start: usize, end: usize };

fn mentionBreak(r: u21) bool {
    return r == ' ' or r == '\t' or r == '\n' or r == '\r';
}

/// The `@path` and `@"path with spaces"` tokens in the draft, by rune index.
/// A token starts at `@` after whitespace or at the start of the draft.
fn mentionRanges(a: Allocator, d: []const u21) Allocator.Error![]const Mention {
    var out: std.ArrayList(Mention) = .empty;
    var i: usize = 0;
    while (i < d.len) {
        if (d[i] == '@' and (i == 0 or mentionBreak(d[i - 1]))) {
            var j = i + 1;
            if (j < d.len and d[j] == '"') {
                j += 1;
                while (j < d.len and d[j] != '"') j += 1;
                if (j < d.len) j += 1;
            } else {
                while (j < d.len and !mentionBreak(d[j])) j += 1;
            }
            if (j > i + 1) {
                try out.append(a, .{ .start = i, .end = j });
                i = j;
                continue;
            }
        }
        i += 1;
    }
    return out.items;
}

fn inMention(ms: []const Mention, idx: usize) bool {
    for (ms) |m| if (idx >= m.start and idx < m.end) return true;
    return false;
}

fn isBreakByte(c: u8) bool {
    return c == ' ' or c == '\t' or c == '\n' or c == '\r';
}

/// Colors `@path` mentions in a plain user prompt for the transcript.
fn highlightMentions(a: Allocator, text: []const u8) []const u8 {
    var out: std.ArrayList(u8) = .empty;
    var i: usize = 0;
    while (i < text.len) {
        if (text[i] == '@' and (i == 0 or isBreakByte(text[i - 1]))) {
            var j = i + 1;
            if (j < text.len and text[j] == '"') {
                j += 1;
                while (j < text.len and text[j] != '"') j += 1;
                if (j < text.len) j += 1;
            } else {
                while (j < text.len and !isBreakByte(text[j])) j += 1;
            }
            if (j > i + 1) {
                out.appendSlice(a, accent) catch return text;
                out.appendSlice(a, text[i..j]) catch return text;
                out.appendSlice(a, "\x1b[39m") catch return text;
                i = j;
                continue;
            }
        }
        out.append(a, text[i]) catch return text;
        i += 1;
    }
    return out.items;
}

/// A configured key as the rune the terminal delivers (0 when unusable).
fn keyRune(bound: []const u8) u21 {
    if (bound.len != 1) return 0;
    return std.ascii.toLower(bound[0]);
}

/// A decoded rune as a key comparison value: ASCII only, lower-cased.
fn runeKey(ch: u21) u21 {
    return if (ch <= 0x7f) std.ascii.toLower(@intCast(ch)) else 0;
}

/// True when `key` is the configured palette binding: `ctrl+<letter>` or one
/// character. The control table mirrors the decoder in term.zig.
fn paletteHit(bound: []const u8, key: Key) bool {
    if (bound.len == 6 and std.mem.eql(u8, bound[0..5], "ctrl+")) {
        const l = bound[5];
        return switch (key) {
            .home => l == 'a',
            .left => l == 'b',
            .ctrl_c => l == 'c',
            .ctrl_d => l == 'd',
            .end => l == 'e',
            .right => l == 'f',
            .backspace => l == 'h',
            .tab => l == 'i',
            .newline => l == 'j',
            .ctrl_k => l == 'k',
            .ctrl_l => l == 'l',
            .enter => l == 'm',
            .down => l == 'n',
            .ctrl_o => l == 'o',
            .ctrl_p => l == 'p',
            .ctrl_u => l == 'u',
            .ctrl_v => l == 'v',
            .word_backspace => l == 'w',
            .ctrl_x => l == 'x',
            .ctrl_z => l == 'z',
            else => false,
        };
    }
    if (bound.len != 1) return false;
    return switch (key) {
        .rune => |ch| runeKey(ch) == keyRune(bound),
        else => false,
    };
}

pub const Editor = struct {
    gpa: Allocator,
    io: Io,
    draft: std.ArrayList(u21) = .empty,
    cur: usize = 0,
    history: std.ArrayList([]const u8) = .empty,
    hist_idx: usize = 0,
    stash: std.ArrayList(u21) = .empty,
    hist_path: []const u8 = "",
    /// Highlighted menu item; null picks the current choice (or the first).
    sel: ?usize = null,
    /// Menu scroll.
    scroll: usize = 0,
    /// Esc closed the menu until the draft changes.
    dismissed: bool = false,
    /// The draft is a shell command (! was typed first); enter runs it.
    shell: bool = false,
    /// Ctrl+X was pressed; the next key is the leader's choice.
    leader: bool = false,
    ctrl_c_at: i64 = 0,
    esc_at: i64 = 0,
    /// Workspace files for the @-mention picker (gpa), and when they were listed.
    files: std.ArrayList([]const u8) = .empty,
    files_at: i64 = 0,
    files_root: []const u8 = "",

    pub fn init(e: *Editor, k: *Kernel) void {
        e.files_root = k.cfg.cwd;
        e.initHistory(k.arena.allocator(), k.cfg.db_path, k.cfg.no_save);
    }

    fn initHistory(e: *Editor, arena: Allocator, db_path: []const u8, no_save: bool) void {
        if (!no_save and !std.mem.eql(u8, db_path, ":memory:")) {
            e.hist_path = util.join(arena, &.{ util.dirname(db_path), "history" }) catch "";
            e.historyLoad();
        }
        e.hist_idx = e.history.items.len;
    }

    pub fn deinit(e: *Editor) void {
        for (e.files.items) |f| e.gpa.free(f);
        e.files.deinit(e.gpa);
        for (e.history.items) |h| e.gpa.free(h);
        e.history.deinit(e.gpa);
        e.draft.deinit(e.gpa);
        e.stash.deinit(e.gpa);
    }

    /// Entries are stored one per line with \ and newline escaped.
    fn historyLoad(e: *Editor) void {
        const data = util.readFile(e.gpa, e.io, e.hist_path, 16 << 20) orelse return;
        defer e.gpa.free(data);
        var lines: std.ArrayList([]const u8) = .empty;
        defer lines.deinit(e.gpa);
        var it = std.mem.splitScalar(u8, data, '\n');
        while (it.next()) |l| lines.append(e.gpa, l) catch return;
        const from = lines.items.len -| history_max;
        for (lines.items[from..]) |l| {
            if (l.len == 0) continue;
            var b: std.ArrayList(u8) = .empty;
            var esc = false;
            for (l) |ch| {
                if (esc) {
                    b.append(e.gpa, if (ch == 'n') '\n' else ch) catch {};
                    esc = false;
                } else if (ch == '\\') {
                    esc = true;
                } else b.append(e.gpa, ch) catch {};
            }
            e.history.append(e.gpa, b.toOwnedSlice(e.gpa) catch continue) catch {};
        }
    }

    pub fn historyAdd(e: *Editor, line: []const u8) void {
        if (e.history.items.len > 0 and std.mem.eql(u8, e.history.items[e.history.items.len - 1], line)) return;
        const copy = e.gpa.dupe(u8, line) catch return;
        e.history.append(e.gpa, copy) catch {
            e.gpa.free(copy);
            return;
        };
        if (e.history.items.len > history_max) {
            e.gpa.free(e.history.orderedRemove(0));
        }
        if (e.hist_path.len == 0) return;
        var b: std.ArrayList(u8) = .empty;
        defer b.deinit(e.gpa);
        for (line) |ch| switch (ch) {
            '\\' => b.appendSlice(e.gpa, "\\\\") catch return,
            '\n' => b.appendSlice(e.gpa, "\\n") catch return,
            else => b.append(e.gpa, ch) catch return,
        };
        b.append(e.gpa, '\n') catch return;
        const dir = Io.Dir.cwd();
        dir.createDirPath(e.io, util.dirname(e.hist_path)) catch {};
        const f = dir.createFile(e.io, e.hist_path, .{ .truncate = false }) catch return;
        defer f.close(e.io);
        const end = f.length(e.io) catch return;
        f.writePositionalAll(e.io, b.items, end) catch {};
    }

    /// The `@` token the cursor is in: its start and what follows the `@`.
    fn mentionToken(e: *const Editor, a: Allocator) ?struct { start: usize, query: []const u8 } {
        var i = e.cur;
        while (i > 0) {
            const r = e.draft.items[i - 1];
            if (r == ' ' or r == '\n' or r == '\t') break;
            i -= 1;
        }
        if (i >= e.draft.items.len or e.draft.items[i] != '@') return null;
        if (i > 0) {
            const prev = e.draft.items[i - 1];
            if (prev != ' ' and prev != '\n' and prev != '\t' and prev != '(') return null;
        }
        return .{ .start = i, .query = runesToString(a, e.draft.items[i + 1 .. e.cur]) };
    }

    /// Lists the workspace (gitignore-aware) for the picker, at most every 15 s.
    fn ensureFiles(e: *Editor) void {
        const now = nowMs(e.io);
        if (e.files.items.len > 0 and now - e.files_at < 15_000) return;
        e.files_at = now;
        for (e.files.items) |f| e.gpa.free(f);
        e.files.clearRetainingCapacity();
        var arena: std.heap.ArenaAllocator = .init(e.gpa);
        defer arena.deinit();
        var w = oi.glob.Walker.init(arena.allocator(), e.io, e.files_root, .{}) catch return;
        defer w.deinit();
        var dirs: std.StringArrayHashMapUnmanaged(void) = .empty;
        while (w.next() catch null) |entry| {
            if (e.files.items.len >= 20_000) break;
            e.files.append(e.gpa, e.gpa.dupe(u8, entry.rel) catch break) catch break;
            // directories can be mentioned too
            var d = std.fs.path.dirnamePosix(entry.rel);
            while (d) |dir| : (d = std.fs.path.dirnamePosix(dir)) {
                if (dirs.contains(dir)) break;
                dirs.put(arena.allocator(), dir, {}) catch break;
            }
        }
        for (dirs.keys()) |dir| e.files.append(e.gpa, std.fmt.allocPrint(e.gpa, "{s}/", .{dir}) catch continue) catch {};
    }

    /// Replaces the `@` token at the cursor with a mention of `path`.
    fn completeMention(e: *Editor, a: Allocator, start: usize, path: []const u8) void {
        const quoted = std.mem.findScalar(u8, path, ' ') != null;
        const ins = std.fmt.allocPrint(a, "{s}{s}{s}{s}", .{ if (quoted) "@\"" else "@", path, if (quoted) "\"" else "", if (std.mem.endsWith(u8, path, "/")) "" else " " }) catch return;
        e.removeRange(start, e.cur);
        e.cur = start;
        e.insertText(ins);
    }

    pub fn text(e: *const Editor, a: Allocator) []const u8 {
        return runesToString(a, e.draft.items);
    }

    pub fn setDraft(e: *Editor, s: []const u8) void {
        // A recalled or generated draft is a prompt, not a shell command.
        e.shell = false;
        e.draft.clearRetainingCapacity();
        var it: scr.Runes = .{ .s = s };
        while (it.next()) |r| e.draft.append(e.gpa, r) catch break;
        e.cur = e.draft.items.len;
        e.edited();
    }

    fn edited(e: *Editor) void {
        e.sel = null;
        e.scroll = 0;
        e.dismissed = false;
    }

    pub fn insertText(e: *Editor, s: []const u8) void {
        var runes: std.ArrayList(u21) = .empty;
        defer runes.deinit(e.gpa);
        var after_cr = false;
        var it: scr.Runes = .{ .s = s };
        while (it.next()) |r| {
            var ch = r;
            if (ch == '\n' and after_cr) { // \r\n
                after_cr = false;
                continue;
            }
            after_cr = ch == '\r';
            if (ch == '\r') ch = '\n'; // terminals paste line breaks as \r
            if (ch < 0x20 and ch != '\n' and ch != '\t') continue;
            runes.append(e.gpa, ch) catch break;
        }
        if (runes.items.len > 0) {
            e.draft.insertSlice(e.gpa, e.cur, runes.items) catch return;
            e.cur += runes.items.len;
        }
        e.edited();
    }

    fn wordLeft(e: *const Editor) usize {
        var i = e.cur;
        const d = e.draft.items;
        while (i > 0 and !isWordRune(d[i - 1])) i -= 1;
        while (i > 0 and isWordRune(d[i - 1])) i -= 1;
        return i;
    }

    fn wordRight(e: *const Editor) usize {
        var i = e.cur;
        const d = e.draft.items;
        while (i < d.len and !isWordRune(d[i])) i += 1;
        while (i < d.len and isWordRune(d[i])) i += 1;
        return i;
    }

    fn removeRange(e: *Editor, from: usize, to: usize) void {
        if (to <= from) return;
        e.draft.replaceRangeAssumeCapacity(from, to - from, &.{});
    }

    pub fn handleKey(e: *Editor, k: *Kernel, a: Allocator, menu: *Menu, key: Key, width: i32) Action {
        const n = menu.items.len;
        if (menu.visible) {
            if (e.sel == null) e.sel = menu.defaultSel();
            if (e.sel.? >= n) e.sel = n - 1;
            // A filtered rebuild can leave the cursor on a section header.
            if (menu.items[e.sel.?].group) e.sel = Menu.step(menu, e.sel.?, 1);
        }
        if (key == .none) return .none; // a redraw tick
        // Ctrl+X is a leader: it does nothing alone, and the key after it picks
        // the action. Which character picks which action is `keys` in the config.
        if (e.leader) {
            e.leader = false;
            if (key == .rune) {
                const r = runeKey(key.rune);
                const ks = k.cfg.keys;
                if (r != 0 and r == keyRune(ks.editor)) return .edit;
                if (r != 0 and r == keyRune(ks.undo)) return .undo;
                if (r != 0 and r == keyRune(ks.model)) return .model;
                if (r != 0 and r == keyRune(ks.agent)) return .agent;
            }
        }
        if (key == .ctrl_x) {
            e.leader = true;
            return .none;
        }
        if (key != .ctrl_c) e.ctrl_c_at = 0;
        if (key != .esc) e.esc_at = 0;
        // The command menu is the palette: a configured key opens it from an
        // empty composer. ctrl+p unless the config says otherwise.
        if (!e.shell and e.draft.items.len == 0 and e.cur == 0 and paletteHit(k.cfg.keys.palette, key)) {
            e.dismissed = false;
            e.setDraft("/");
            return .none;
        }
        const lay = layoutDraft(a, e.draft.items, e.cur, width);
        const rows = lay.rows;
        const crow = lay.crow;
        const ccol = lay.ccol;
        switch (key) {
            .eof => return .exit,
            .rune => |r| {
                // "!" opens shell mode, so it must not land in the command text.
                if (!e.shell and e.draft.items.len == 0 and e.cur == 0 and r == '!') {
                    e.shell = true;
                    e.edited();
                    return .none;
                }
                var b: [4]u8 = undefined;
                e.insertText(runeBytes(r, &b));
            },
            .paste => |t| e.insertText(t),
            .enter => {
                if (e.shell) {
                    for (e.draft.items) |r| if (r != ' ' and r != '\n' and r != '\t') return .shell;
                    return .none; // an empty command runs nothing
                }
                if (menu.visible and menu.mention) {
                    e.completeMention(a, menu.mention_start, menu.items[e.sel.?].label);
                    return .none;
                }
                if (menu.visible) {
                    const sel = e.sel.?;
                    const item = menu.items[sel];
                    // A section header is not a choice; move to its first row.
                    if (item.group) {
                        e.sel = Menu.step(menu, sel, 1);
                        return .none;
                    }
                    if (menu.cmd_phase and menu.cmds[sel] == kernel_cmd) {
                        if (menu.takes_args[sel]) {
                            e.setDraft(std.fmt.allocPrint(a, "{s} ", .{item.label}) catch return .none);
                            e.dismissed = true;
                            return .none;
                        }
                        e.setDraft(item.label);
                        return .submit;
                    }
                    if (menu.cmd_phase) {
                        const c = &repl.list[menu.cmds[sel]];
                        if (c.choices != null or std.mem.startsWith(u8, c.args, "<")) {
                            e.setDraft(std.fmt.allocPrint(a, "/{s} ", .{c.name}) catch return .none); // open its argument picker
                            return .none;
                        }
                        e.setDraft(item.label);
                    } else {
                        e.setDraft(std.fmt.allocPrint(a, "/{s} {s}", .{ menu.cmd.?.name, item.label }) catch return .none);
                    }
                    return .submit;
                }
                if (e.cur > 0 and e.draft.items[e.cur - 1] == '\\') {
                    e.draft.items[e.cur - 1] = '\n';
                    return .none;
                }
                for (e.draft.items) |r| if (r != ' ' and r != '\n' and r != '\t') return .submit;
            },
            .newline => e.insertText("\n"),
            .tab => if (menu.visible) {
                const sel = e.sel.?;
                if (menu.mention) {
                    e.completeMention(a, menu.mention_start, menu.items[sel].label);
                } else if (menu.cmd_phase and menu.cmds[sel] == kernel_cmd) {
                    e.setDraft(std.fmt.allocPrint(a, "{s} ", .{menu.items[sel].label}) catch return .none);
                    e.dismissed = true;
                } else if (menu.cmd_phase) {
                    const c = repl.list[menu.cmds[sel]];
                    e.setDraft(std.fmt.allocPrint(a, "/{s}{s}", .{ c.name, if (c.args.len > 0) " " else "" }) catch return .none);
                } else {
                    e.setDraft(std.fmt.allocPrint(a, "/{s} {s}", .{ menu.cmd.?.name, menu.items[sel].label }) catch return .none);
                }
            },
            .shift_tab => {
                k.cfg.mode = k.cfg.mode.next();
                k.cfg.mode_by_user = true;
            },
            .up => {
                if (menu.visible) {
                    e.sel = Menu.step(menu, e.sel.?, -1);
                } else if (crow > 0) {
                    e.cur = indexAtCol(e.draft.items, rows[crow - 1], ccol);
                } else if (e.hist_idx > 0) {
                    if (e.hist_idx == e.history.items.len) {
                        e.stash.clearRetainingCapacity();
                        e.stash.appendSlice(e.gpa, e.draft.items) catch {};
                    }
                    e.hist_idx -= 1;
                    e.setDraft(e.history.items[e.hist_idx]);
                    e.dismissed = true; // recalled commands don't reopen the menu
                }
            },
            .down => {
                if (menu.visible) {
                    e.sel = Menu.step(menu, e.sel.?, 1);
                } else if (crow + 1 < rows.len) {
                    e.cur = indexAtCol(e.draft.items, rows[crow + 1], ccol);
                } else if (e.hist_idx < e.history.items.len) {
                    e.hist_idx += 1;
                    if (e.hist_idx == e.history.items.len) {
                        e.setDraft(runesToString(a, e.stash.items));
                    } else e.setDraft(e.history.items[e.hist_idx]);
                    e.dismissed = true;
                }
            },
            .left => e.cur -|= 1,
            .right => {
                if (e.cur < e.draft.items.len) e.cur += 1;
            },
            .home => e.cur = rows[crow].start,
            .end => e.cur = rows[crow].end,
            .word_left => e.cur = e.wordLeft(),
            .word_right => e.cur = e.wordRight(),
            .backspace => if (e.cur > 0) {
                e.cur -= 1;
                _ = e.draft.orderedRemove(e.cur);
                e.edited();
            },
            .delete => if (e.cur < e.draft.items.len) {
                _ = e.draft.orderedRemove(e.cur);
                e.edited();
            },
            .word_backspace => {
                const i = e.wordLeft();
                e.removeRange(i, e.cur);
                e.cur = i;
                e.edited();
            },
            .word_delete => {
                e.removeRange(e.cur, e.wordRight());
                e.edited();
            },
            .ctrl_u => {
                var s = rows[crow].start;
                if (s == e.cur and s > 0) s -= 1; // at a line start: join with the line above
                e.removeRange(s, e.cur);
                e.cur = s;
                e.edited();
            },
            .ctrl_k => {
                var end = rows[crow].end;
                if (end == e.cur and end < e.draft.items.len) end += 1;
                e.removeRange(e.cur, end);
                e.edited();
            },
            .esc => {
                if (e.shell) {
                    e.shell = false; // leave shell mode; the command does not run
                } else if (menu.visible) {
                    e.dismissed = true;
                } else if (e.draft.items.len > 0) {
                    if (armed(e.io, e.esc_at, 1000)) {
                        e.setDraft("");
                        e.esc_at = 0;
                    } else e.esc_at = nowMs(e.io);
                }
            },
            .ctrl_c => {
                if (e.draft.items.len > 0) {
                    e.shell = false;
                    e.setDraft("");
                    e.hist_idx = e.history.items.len;
                } else if (armed(e.io, e.ctrl_c_at, 2000)) {
                    return .exit;
                } else e.ctrl_c_at = nowMs(e.io);
            },
            .ctrl_d => {
                if (e.draft.items.len == 0) return .exit;
                if (e.cur < e.draft.items.len) {
                    _ = e.draft.orderedRemove(e.cur);
                    e.edited();
                }
            },
            else => {},
        }
        return .none;
    }
};

// ---- the command menu -----------------------------------------------------------------

/// `Menu.cmds` entry of a command the kernel expands (not a `repl.list` one).
const kernel_cmd = std.math.maxInt(usize);

pub const Menu = struct {
    visible: bool = false,
    /// Choosing a command (no space typed yet).
    cmd_phase: bool = false,
    /// Completing an @-mention; the token starts at `mention_start`.
    mention: bool = false,
    mention_start: usize = 0,
    /// Command phase: whether the item takes arguments (kernel commands).
    takes_args: []bool = &.{},
    /// Argument phase: the command being completed.
    cmd: ?*const repl.Command = null,
    items: []Choice = &.{},
    /// Command phase: `repl.list` index of each item.
    cmds: []usize = &.{},
    noun: []const u8 = "",

    fn defaultSel(m: *const Menu) usize {
        for (m.items, 0..) |c, i| if (c.current and !c.group) return i;
        for (m.items, 0..) |c, i| if (!c.group) return i;
        return 0;
    }

    /// The next row that can be chosen, wrapping. Section headers are skipped.
    fn step(m: *const Menu, from: usize, dir: i32) usize {
        const n = m.items.len;
        if (n == 0) return 0;
        var i = from;
        var guard: usize = 0;
        while (guard < n) : (guard += 1) {
            i = if (dir > 0) (i + 1) % n else (i + n - 1) % n;
            if (!m.items[i].group) return i;
        }
        return from;
    }

    /// While a turn runs, argument pickers stay closed: their sources read
    /// the kernel's store, which is busy until the turn ends.
    fn build(e: *Editor, s: *repl.Session, a: Allocator, busy: bool) Menu {
        var m: Menu = .{};
        if (e.dismissed or e.draft.items.len == 0) return m;
        if (e.shell) return m; // a shell command is not a slash command
        if (e.mentionToken(a)) |tok| return mentionMenu(e, a, tok.start, tok.query);
        if (e.draft.items[0] != '/') return m;
        const draft = e.text(a);
        if (std.mem.findScalar(u8, draft, '\n') != null) return m;
        const Ranked = struct { i: usize, r: u8 };
        var ranked: std.ArrayList(Ranked) = .empty;
        var items: std.ArrayList(Choice) = .empty;
        const less = struct {
            fn less(_: void, x: Ranked, y: Ranked) bool {
                return x.r < y.r;
            }
        }.less;
        if (std.mem.findScalar(u8, draft, ' ')) |sp| {
            const cmd = repl.find(draft[1..sp]) orelse return m;
            const source = cmd.choices orelse return m;
            if (busy) return m;
            const q = std.ascii.allocLowerString(a, std.mem.trimStart(u8, draft[sp + 1 ..], " \t")) catch return m;
            const all = source(s, a, q) catch return m;
            for (all, 0..) |c, i| {
                var r = repl.matchRank(c.label, q);
                if (r == null and q.len > 0 and std.ascii.findIgnoreCase(c.desc, q) != null) r = 4;
                if (r) |rr| ranked.append(a, .{ .i = i, .r = rr }) catch {};
            }
            std.sort.insertion(Ranked, ranked.items, {}, less);
            for (ranked.items) |x| items.append(a, all[x.i]) catch {};
            m.cmd = cmd;
            m.noun = cmd.noun;
        } else {
            const q = std.ascii.allocLowerString(a, draft[1..]) catch return m;
            for (repl.list, 0..) |c, i| {
                var r = repl.matchRank(c.name, q);
                for (c.aliases) |al| {
                    if (repl.matchRank(al, q)) |ra| {
                        if (r == null or ra < r.?) r = ra;
                    }
                }
                if (r) |rr| ranked.append(a, .{ .i = i, .r = rr }) catch {};
            }
            std.sort.insertion(Ranked, ranked.items, {}, less);
            var cmds: std.ArrayList(usize) = .empty;
            var takes: std.ArrayList(bool) = .empty;
            for (ranked.items) |x| {
                const c = repl.list[x.i];
                var desc = c.desc;
                if (c.aliases.len > 0) {
                    const al = std.mem.join(a, ", /", c.aliases) catch "";
                    desc = std.fmt.allocPrint(a, "{s}  (/{s})", .{ c.desc, al }) catch c.desc;
                }
                items.append(a, .{ .label = std.fmt.allocPrint(a, "/{s}", .{c.name}) catch c.name, .desc = desc }) catch {};
                cmds.append(a, x.i) catch {};
                takes.append(a, c.args.len > 0) catch {};
            }
            // commands the agent expands: /compact, custom commands, skills, MCP prompts
            const K = struct { name: []const u8, desc: []const u8, args: bool };
            var extra: std.ArrayList(K) = .empty;
            for (oi.commands.builtin) |c| extra.append(a, .{ .name = c.name, .desc = c.description, .args = false }) catch {};
            for (s.k.commands.list.items) |c| extra.append(a, .{ .name = c.name, .desc = if (c.argument_hint.len > 0) std.fmt.allocPrint(a, "{s}  {s}", .{ c.description, c.argument_hint }) catch c.description else c.description, .args = c.argument_hint.len > 0 }) catch {};
            // A skill takes the task as its argument, so choosing one leaves
            // the composer open instead of sending it at once.
            for (s.k.skills.list.items) |sk| extra.append(a, .{ .name = sk.name, .desc = std.fmt.allocPrint(a, "skill · {s}", .{util.firstLine(sk.description, 120)}) catch sk.description, .args = true }) catch {};
            for (s.mcp_commands) |c| extra.append(a, .{ .name = c.label, .desc = c.desc, .args = c.current }) catch {};
            var kr: std.ArrayList(Ranked) = .empty;
            for (extra.items, 0..) |c, i| if (repl.matchRank(c.name, q)) |rr| kr.append(a, .{ .i = i, .r = rr }) catch {};
            std.sort.insertion(Ranked, kr.items, {}, less);
            for (kr.items) |x| {
                const c = extra.items[x.i];
                if (repl.find(c.name) != null) continue; // a built-in UI command wins
                items.append(a, .{ .label = std.fmt.allocPrint(a, "/{s}", .{c.name}) catch c.name, .desc = c.desc }) catch {};
                cmds.append(a, kernel_cmd) catch {};
                takes.append(a, c.args) catch {};
            }
            m.cmd_phase = true;
            m.cmds = cmds.items;
            m.takes_args = takes.items;
            m.noun = "Commands";
        }
        m.items = items.items;
        m.visible = m.items.len > 0;
        return m;
    }
};

/// The @-mention picker: workspace files and folders ranked against what
/// follows the `@` (basename matches first).
fn mentionMenu(e: *Editor, a: Allocator, start: usize, query: []const u8) Menu {
    var m: Menu = .{ .mention = true, .mention_start = start, .noun = "Files" };
    e.ensureFiles();
    const q = std.ascii.allocLowerString(a, query) catch return m;
    const Ranked = struct { i: usize, r: u16 };
    var ranked: std.ArrayList(Ranked) = .empty;
    for (e.files.items, 0..) |f, i| {
        const base = std.fs.path.basenamePosix(std.mem.trimEnd(u8, f, "/"));
        const rb = repl.matchRank(base, q);
        const rf = if (rb != null) null else repl.matchRank(f, q);
        if (rb == null and rf == null) continue;
        // basename hits beat path hits; shorter paths break ties
        const score: u16 = @as(u16, if (rb) |x| x else 4 + @as(u16, rf.?)) * 512 + @as(u16, @intCast(@min(f.len, 511)));
        ranked.append(a, .{ .i = i, .r = score }) catch break;
    }
    std.mem.sort(Ranked, ranked.items, {}, struct {
        fn lt(_: void, x: Ranked, y: Ranked) bool {
            return x.r < y.r;
        }
    }.lt);
    var items: std.ArrayList(Choice) = .empty;
    for (ranked.items[0..@min(ranked.items.len, 200)]) |x| {
        const f = e.files.items[x.i];
        items.append(a, .{ .label = f, .desc = if (std.mem.endsWith(u8, f, "/")) "folder" else "" }) catch break;
    }
    m.items = items.items;
    m.visible = m.items.len > 0;
    return m;
}

// ---- conversation entries -------------------------------------------------------------

const EntryKind = enum { user, steer, assistant, thinking, tool, text };
const ToolState = enum { running, ok, failed };

const PendingAsk = struct {
    id: u32,
    tool: []const u8,
    text: []const u8,
    /// What "always" saves ("" when no rule fits the call).
    rules: []const u8 = "",
};

/// A media attachment waiting to go out with the next prompt, shown in the
/// draft as "[image #N]", "[pdf #N]" or "[audio #N]" (gpa strings).
const PendingImage = struct {
    n: u32,
    kind: oi.media.Kind = .image,
    media_type: []const u8,
    data: []const u8,
    name: []const u8 = "",
};

const Entry = struct {
    kind: EntryKind,
    /// Prompt, reply, thinking, tool preview, or preformatted ANSI.
    text: std.ArrayList(u8) = .empty,
    tool_id: []const u8 = "",
    tool_name: []const u8 = "",
    result: []const u8 = "",
    state: ToolState = .running,
    /// An `agent` call: its sub-agent's live status line (gpa).
    status: []const u8 = "",
    /// Sub-agent tool calls so far.
    agent_calls: u32 = 0,
    /// A blank row above.
    gap: bool = true,
    version: u32 = 0,
    cache: std.ArrayList([]Cell) = .empty,
    cache_arena: std.heap.ArenaAllocator,
    cache_key: [3]i64 = .{ -1, -1, -1 },
    /// Incremental streaming state for `.assistant` entries so streaming frames
    /// only render newly completed lines + the 1 active trailing line (O(N) total).
    stream_md: ?Md = null,
    stream_pos: usize = 0,
    stream_committed: usize = 0,
    stream_width: i32 = -1,
    tail_arena: ?std.heap.ArenaAllocator = null,
    /// A thinking block or tool call is open (ctrl+t, or a click on its line).
    expanded: bool = false,
};

const Piece = struct { text: []const u8, hang: i32 };

const Tr = struct { x: i32 = 0, y: i32 = 0, w: i32 = 0, hh: i32 = 0, total: i32 = 0, start: i32 = 0, max_scroll: i32 = 0, thumb: i32 = 0, pos: i32 = 0 };
const Span = struct { x0: i32 = 0, x1: i32 = 0, cmd: []const u8 = "" };

/// Output the capture thread collected; lives as long as the process,
/// because the thread may still be blocked on the pipe after the UI exits.
const Captured = struct {
    io: Io,
    mu: Io.Mutex = .init,
    buf: std.ArrayList(u8) = .empty,
    cap: term.Capture = .{},

    fn reader(c: *Captured) void {
        var chunk: [4096]u8 = undefined;
        while (true) {
            const n = c.cap.read(&chunk);
            if (n <= 0) return;
            c.mu.lockUncancelable(c.io);
            c.buf.appendSlice(std.heap.page_allocator, chunk[0..@intCast(n)]) catch {};
            c.mu.unlock(c.io);
        }
    }
};

/// What the terminal was last told about this program (see osc.zig).
const Report = struct {
    /// The root status report last sent; only a change is sent again.
    last: osc.StatusBuf = undefined,
    last_len: usize = 0,
    /// How the last turn ended, shown while the prompt waits.
    outcome: osc.State = .idle,
    /// The error an `error` outcome reports (gpa).
    outcome_msg: std.ArrayList(u8) = .empty,
    /// The terminal's OSC 7577 token; "" sends no resume reports.
    token: []const u8 = "",
    /// The command that starts the UI again; the session flag is added.
    cmd: []const []const u8 = &.{},
    /// The session the last resume report named (gpa); null before the first.
    sid: ?[]const u8 = null,
    /// The terminal went away: its resume record stays.
    tty_gone: bool = false,

    fn setOutcome(r: *Report, gpa: Allocator, state: osc.State, msg: []const u8) void {
        r.outcome = state;
        r.outcome_msg.clearRetainingCapacity();
        r.outcome_msg.appendSlice(gpa, util.firstLine(msg, 400)) catch {};
    }
};

pub const Ui = struct {
    k: *Kernel,
    gpa: Allocator,
    io: Io,
    s: *repl.Session,
    tty: term.Tty,
    saved: term.Saved,
    keys: term.KeyReader,
    ed: Editor,
    title: std.ArrayList(u8) = .empty,
    /// The checked-out branch of the working directory, drawn in the header.
    branch: []const u8 = "",
    entries: std.ArrayList(*Entry) = .empty,
    /// The reply or thinking block being streamed.
    open: ?*Entry = null,
    /// The captured output being appended to.
    out_entry: ?*Entry = null,
    /// Rows scrolled up from the bottom; 0 follows new output.
    scroll: i32 = 0,
    last_total: i32 = 0,
    /// Ctrl+O: every thinking block and tool call open; Ctrl+T: the newest.
    detail: bool = false,
    /// Conversation layout of the last frame, for mouse hit tests.
    tr: Tr = .{},
    /// The entry whose line owns each transcript row (0 = none), so a click
    /// on a block's line opens or closes it. Rebuilt every frame.
    row_owner: std.ArrayList(u32) = .empty,
    /// Set when streamed tokens arrived since the last drawn frame.
    stream_dirty: bool = false,
    /// The left button went down in the conversation.
    selecting: bool = false,
    /// A selection is shown.
    sel_on: bool = false,
    /// Where the drag started and where it is now: conversation row, column.
    sel_a: [2]i32 = .{ 0, 0 },
    sel_b: [2]i32 = .{ 0, 0 },
    /// The scrollbar thumb is being dragged, grabbed at this row of it.
    drag_bar: bool = false,
    drag_grab: i32 = 0,
    /// Clickable status bar items.
    foot_y: i32 = -1,
    foot: [3]Span = .{ .{}, .{}, .{} },
    /// The prompt being typed when a status bar click opened a picker.
    held: []const u8 = "",
    /// That picker is open; closing it puts `held` back.
    foot_pick: bool = false,
    cur: Buf = .{},
    prev: Buf = .{},
    redraw: bool = false,
    cursor: ?scr.Cursor = null,
    last_draw: i64 = 0,
    /// A turn is running.
    busy: bool = false,
    /// A turn or command is running; the kernel is not reentrant.
    in_kernel: bool = false,
    in_tick: bool = false,
    started: i64 = 0,
    turn_error: bool = false,
    /// Prompts queued for this session (the store's inbox), oldest first.
    /// Strings live in `queued_arena` and are reloaded when `queued_dirty`.
    queued: []queue_view.Item = &.{},
    queued_dirty: bool = true,
    queued_arena: std.heap.ArenaAllocator,
    /// The review list `ctrl+q` opens over the queue.
    qlist: queue_view.List = .{},
    quit: bool = false,
    hint: std.ArrayList(u8) = .empty,
    hint_at: i64 = 0,
    /// Brief confirmation box at the top right, such as a clipboard copy.
    toast: std.ArrayList(u8) = .empty,
    toast_at: i64 = 0,
    // approval prompt (the head of `asks` is on screen)
    asking: bool = false,
    ask_tool: []const u8 = "",
    ask_text: []const u8 = "",
    ask_sel: usize = 0,
    ask_rules: []const u8 = "",
    /// Approval requests waiting their turn on screen (several agents can
    /// ask at once). Strings are gpa-owned.
    asks: std.ArrayList(PendingAsk) = .empty,
    /// `question` tool dialogs waiting their turn, after approvals; the head
    /// is on screen.
    q_asks: std.ArrayList(*qdialog.Dialog) = .empty,
    q_on: bool = false,
    /// Images pasted into the draft.
    images: std.ArrayList(PendingImage) = .empty,
    next_image: u32 = 0,
    /// This session's children, above the composer (see agent_strip.zig).
    agents: AgentStrip.Strip,
    // API key entry
    key_for: []const u8 = "",
    key_label: []const u8 = "",
    key_hint: []const u8 = "",
    key_buf: std.ArrayList(u21) = .empty,
    /// Last mode written to config.
    mode_seen: oi.config.PermissionMode = .ask,
    captured: ?*Captured = null,
    /// Terminal reports (OSC 7501 status, OSC 7577 resume).
    report: Report = .{},
    out_part: std.ArrayList(u8) = .empty,
    loop_arena: std.heap.ArenaAllocator,
    tick_arena: std.heap.ArenaAllocator,
    /// Kept for the key entry and the approval prompt (gpa).
    owned: std.heap.ArenaAllocator,

    /// Scratch memory for the current frame or key.
    fn scratch(ui: *Ui) Allocator {
        return if (ui.in_tick or ui.asking or ui.q_on) ui.tick_arena.allocator() else ui.loop_arena.allocator();
    }

    fn fmt(ui: *Ui, comptime f: []const u8, args: anytype) []const u8 {
        return std.fmt.allocPrint(ui.scratch(), f, args) catch "";
    }

    fn now(ui: *Ui) i64 {
        return nowMs(ui.io);
    }

    // ---- entries ----------------------------------------------------------------------

    fn entryNew(ui: *Ui, kind: EntryKind, gap: bool) *Entry {
        const e = ui.gpa.create(Entry) catch @panic("out of memory");
        e.* = .{ .kind = kind, .gap = gap, .expanded = ui.detail, .cache_arena = .init(ui.gpa) };
        ui.entries.append(ui.gpa, e) catch @panic("out of memory");
        ui.out_entry = null;
        return e;
    }

    fn entryAdd(ui: *Ui, e: *Entry, s: []const u8) void {
        e.text.appendSlice(ui.gpa, s) catch {};
        e.version += 1;
    }

    fn entryFree(ui: *Ui, e: *Entry) void {
        e.text.deinit(ui.gpa);
        ui.gpa.free(e.tool_id);
        ui.gpa.free(e.tool_name);
        ui.gpa.free(e.result);
        ui.gpa.free(e.status);
        if (e.stream_md) |*md| md.deinit();
        if (e.tail_arena) |*ta| ta.deinit();
        e.cache_arena.deinit();
        ui.gpa.destroy(e);
    }

    fn releaseStreamState(e: *Entry) void {
        if (e.stream_md) |*md| {
            md.deinit();
            e.stream_md = null;
        }
        if (e.tail_arena) |*ta| {
            ta.deinit();
            e.tail_arena = null;
        }
        e.stream_pos = 0;
        e.stream_committed = 0;
        e.stream_width = -1;
    }

    fn addText(ui: *Ui, ansi: []const u8, gap: bool) void {
        ui.entryAdd(ui.entryNew(.text, gap), ansi);
        ui.open = null;
    }

    fn clearEntries(ui: *Ui) void {
        for (ui.entries.items) |e| ui.entryFree(e);
        ui.entries.clearRetainingCapacity();
        ui.open = null;
        ui.out_entry = null;
        ui.scroll = 0;
        ui.last_total = 0;
    }

    fn findTool(ui: *Ui, id: []const u8) ?*Entry {
        var i = ui.entries.items.len;
        while (i > 0) {
            i -= 1;
            const e = ui.entries.items[i];
            if (e.kind == .tool and std.mem.eql(u8, e.tool_id, id)) return e;
        }
        return null;
    }

    /// Ctrl+T: opens or closes the newest thinking block or tool call. The
    /// bottom of the transcript is what the reader watches; ctrl+o moves all
    /// blocks at once, and a click moves the one under the pointer.
    fn toggleNewestBlock(ui: *Ui) void {
        var i = ui.entries.items.len;
        while (i > 0) {
            i -= 1;
            const e = ui.entries.items[i];
            if (e.kind != .thinking and e.kind != .tool) continue;
            e.expanded = !e.expanded;
            return;
        }
    }

    fn addTool(ui: *Ui, id: []const u8, name: []const u8, preview: []const u8) void {
        const n = ui.entries.items.len;
        const prev_tool = n > 0 and ui.entries.items[n - 1].kind == .tool;
        const e = ui.entryNew(.tool, !prev_tool);
        e.tool_id = ui.gpa.dupe(u8, id) catch "";
        e.tool_name = ui.gpa.dupe(u8, name) catch "";
        ui.entryAdd(e, preview);
        ui.open = null;
    }

    fn setResult(ui: *Ui, e: *Entry, content: []const u8, is_error: bool) void {
        ui.gpa.free(e.result);
        e.result = ui.gpa.dupe(u8, content) catch "";
        e.state = if (is_error) .failed else .ok;
        e.version += 1;
    }

    fn entryPieces(ui: *Ui, a: Allocator, e: *Entry, width: i32) []Piece {
        var out: std.ArrayList(Piece) = .empty;
        const text = e.text.items;
        const P = struct {
            fn add(o: *std.ArrayList(Piece), al: Allocator, t: []const u8, hang: i32) void {
                o.append(al, .{ .text = t, .hang = hang }) catch {};
            }
        };
        switch (e.kind) {
            .user => {
                const body = util.replaceAll(a, util.trimSpace(text), "\n", "\n  ") catch text;
                const shown = highlightMentions(a, body);
                P.add(&out, a, std.fmt.allocPrint(a, accent ++ bold ++ "› " ++ reset ++ bold ++ "{s}" ++ reset, .{shown}) catch "", 2);
            },
            .steer => {
                // A message the user added to a turn already running: it is
                // not a prompt, so it reads as an aside inside the turn.
                const body = util.replaceAll(a, util.trimSpace(text), "\n", "\n  ") catch text;
                P.add(&out, a, std.fmt.allocPrint(a, "\x1b[35m↳ steer" ++ reset ++ " {s}", .{body}) catch "", 2);
            },
            .assistant => P.add(&out, a, Md.renderAll(a, std.mem.trimStart(u8, text, "\n "), @intCast(@max(ui.cur.w, 0))) catch text, 0),
            .thinking => {
                const head = think.line(a, ui.open == e, e.expanded, ui.spinner());
                if (!e.expanded) {
                    P.add(&out, a, head, 2);
                } else {
                    const body = think.body(a, text);
                    P.add(&out, a, if (body.len > 0) std.mem.concat(a, u8, &.{ head, "\n", body }) catch head else head, 2);
                }
            },
            .tool => {
                const body = util.trimSpace(oi.gate.stripTaintAlloc(a, e.result) catch oi.gate.stripTaint(e.result));
                const c: call.Call = .{
                    .name = e.tool_name,
                    .preview = text,
                    .running = e.state == .running,
                    .failed = e.state == .failed,
                    .agent = std.mem.eql(u8, e.tool_name, oi.subagent.tool_name),
                    .status = e.status,
                    .result = body,
                    .spinner = ui.spinner(),
                };
                const head = call.line(a, c, width);
                if (!e.expanded) {
                    P.add(&out, a, head, 2);
                } else {
                    const tail = call.body(a, body, e.state == .failed, call.max_lines);
                    P.add(&out, a, if (tail.len > 0) std.mem.concat(a, u8, &.{ head, tail }) catch head else head, 4);
                }
            },
            .text => P.add(&out, a, text, 0),
        }
        return out.items;
    }

    fn entryRows(ui: *Ui, e: *Entry, width: i32) []const []Cell {
        // A running block animates its spinner, so the frame's phase is part of
        // the key: without it the first drawn frame would freeze.
        const live = (e.kind == .thinking and ui.open == e) or (e.kind == .tool and e.state == .running);
        const step: i64 = if (live) @intCast(ui.phase()) else 0;
        const key = [3]i64{ width, e.version, @as(i64, @intFromBool(e.expanded)) | (step << 1) };
        if (std.mem.eql(i64, &e.cache_key, &key) and e.cache.items.len > 0) return visibleRows(e.cache.items);

        // Incremental O(N) streaming path for active `.assistant` entries.
        if (e.kind == .assistant and ui.open == e) {
            return ui.entryRowsStreaming(e, width, key);
        }

        // If this entry just finished streaming at the same width, commit its final
        // trailing line into `cache_arena` and release streaming state in O(1).
        if (e.kind == .assistant and e.stream_md != null and e.stream_width == width) {
            const trimmed = std.mem.trimStart(u8, e.text.items, "\n ");
            e.cache.shrinkRetainingCapacity(e.stream_committed);
            if (e.stream_pos <= trimmed.len) {
                const a = e.cache_arena.allocator();
                const md = &e.stream_md.?;
                const res = md.feedCompleteLines(trimmed[e.stream_pos..]);
                if (res.ansi.len > 0) scr.layoutAnsi(a, &e.cache, res.ansi, width, 0, .{}) catch {};
                const tail = trimmed[e.stream_pos + res.consumed ..];
                if (tail.len > 0) {
                    const tail_ansi = md.renderTrailingLine(ui.scratch(), tail) catch tail;
                    if (tail_ansi.len > 0) scr.layoutAnsi(a, &e.cache, tail_ansi, width, 0, .{}) catch {};
                }
            }
            releaseStreamState(e);
            const vis = visibleRows(e.cache.items);
            e.cache.shrinkRetainingCapacity(vis.len);
            e.cache_key = key;
            return e.cache.items;
        }
        if (e.stream_md != null) releaseStreamState(e);

        _ = e.cache_arena.reset(.retain_capacity);
        e.cache = .empty;
        const a = e.cache_arena.allocator();
        for (ui.entryPieces(ui.scratch(), e, width)) |p| scr.layoutAnsi(a, &e.cache, p.text, width, p.hang, .{}) catch {};
        const vis = visibleRows(e.cache.items);
        e.cache.shrinkRetainingCapacity(vis.len);
        e.cache_key = key;
        return e.cache.items;
    }

    fn visibleRows(rows: []const []Cell) []const []Cell {
        var len = rows.len;
        while (len > 1) {
            const r = rows[len - 1];
            var is_blank = true;
            for (r) |c| if (c.r != ' ' and c.r != 0) {
                is_blank = false;
                break;
            };
            if (!is_blank) break;
            len -= 1;
        }
        return rows[0..len];
    }

    /// Incremental O(N) Markdown + ANSI layout for the actively streaming `.assistant` entry.
    fn entryRowsStreaming(ui: *Ui, e: *Entry, width: i32, key: [3]i64) []const []Cell {
        const md_w: usize = @intCast(@max(ui.cur.w, 0));
        if (e.stream_md == null or e.stream_width != width) {
            releaseStreamState(e);
            _ = e.cache_arena.reset(.retain_capacity);
            e.cache = .empty;
            e.stream_md = .{ .gpa = ui.gpa, .width = md_w };
            e.tail_arena = .init(ui.gpa);
            e.stream_width = width;
        }
        const trimmed = std.mem.trimStart(u8, e.text.items, "\n ");
        e.cache.shrinkRetainingCapacity(e.stream_committed);
        const a = e.cache_arena.allocator();
        const md = &e.stream_md.?;
        md.width = md_w;

        if (e.stream_pos < trimmed.len) {
            const res = md.feedCompleteLines(trimmed[e.stream_pos..]);
            if (res.consumed > 0) {
                if (res.ansi.len > 0) scr.layoutAnsi(a, &e.cache, res.ansi, width, 0, .{}) catch {};
                e.stream_pos += res.consumed;
                e.stream_committed = e.cache.items.len;
            }
        }
        if (e.stream_pos < trimmed.len) {
            const ta = &e.tail_arena.?;
            _ = ta.reset(.{ .retain_with_limit = 32 * 1024 });
            const tail = trimmed[e.stream_pos..];
            const tail_ansi = md.renderTrailingLine(ui.scratch(), tail) catch tail;
            if (tail_ansi.len > 0) {
                var tail_rows: std.ArrayList([]Cell) = .empty;
                scr.layoutAnsi(ta.allocator(), &tail_rows, tail_ansi, width, 0, .{}) catch {};
                e.cache.appendSlice(a, tail_rows.items) catch {};
            }
        }
        e.cache_key = key;
        return visibleRows(e.cache.items);
    }

    fn setTitle(ui: *Ui, t: []const u8) void {
        ui.title.clearRetainingCapacity();
        ui.title.appendSlice(ui.gpa, t) catch {};
    }

    /// Rebuilds the conversation from the session's event path (resume, rewind).
    fn loadTranscript(ui: *Ui) void {
        ui.clearEntries();
        _ = ui.agents.reload(ui.k, ui.s.sid);
        if (ui.s.sid.len == 0) {
            ui.title.clearRetainingCapacity();
            return;
        }
        const k = ui.k;
        const a = ui.scratch();
        const info = (k.store.getSession(a, ui.s.sid) catch null) orelse return;
        ui.setTitle(util.firstLine(info.title, 60));
        const path = k.store.path(a, info.head) catch return;
        const eql = std.mem.eql;
        for (path) |ev| {
            const v = json.parseOrNull(a, ev.payload) orelse continue;
            if (eql(u8, ev.kind, "user") or eql(u8, ev.kind, "steer")) {
                const kind: EntryKind = if (eql(u8, ev.kind, "steer")) .steer else .user;
                ui.entryAdd(ui.entryNew(kind, true), json.str(v, "text"));
            } else if (eql(u8, ev.kind, "assistant")) {
                for (json.arr(v, "content")) |blk| {
                    const t = json.str(blk, "type");
                    if (eql(u8, t, "text")) {
                        const txt = util.trimSpace(json.str(blk, "text"));
                        if (txt.len > 0) ui.entryAdd(ui.entryNew(.assistant, true), txt);
                    } else if (eql(u8, t, "tool_use")) {
                        const name = json.str(blk, "name");
                        ui.addTool(json.str(blk, "id"), name, oi.dispatch.preview(a, name, json.get(blk, "input") orelse .null));
                    }
                }
            } else if (eql(u8, ev.kind, "tool_result")) {
                if (ui.findTool(json.str(v, "tool_use_id"))) |e| ui.setResult(e, json.str(v, "content"), json.boolean(v, "is_error"));
            } else if (eql(u8, ev.kind, "compaction")) {
                ui.addText(ui.fmt(dim ++ "· earlier context compacted ({s})" ++ reset, .{oi.checkpoint.eventSummary(a, ev, 80)}), true);
            }
        }
        ui.open = null;
    }

    // ---- kernel callbacks -------------------------------------------------------------

    /// A sub-agent's update: the status line of the `agent` call that
    /// started it (its text stays out of the transcript).
    fn agentUpdate(ui: *Ui, u: Kernel.Update) void {
        // only this session's direct children have a call entry here
        if (u.depth != 1) return;
        // The strip lists this session's children; a child of another session
        // (a background agent from before /new) is not ours to show.
        if (std.mem.eql(u8, u.parent_session_id, ui.s.sid)) ui.agents.applyUpdate(u);
        // each child has its own status record under the root, cleared
        // when it ends even if its call left the transcript (/new)
        var sb: osc.StatusBuf = undefined;
        if (u.kind == .agent_end) term.write(ui.tty, osc.clearStatus(&sb, u.session_id));
        if (!std.mem.eql(u8, u.parent_session_id, ui.s.sid)) return;
        const e = ui.findTool(u.parent_tool_id) orelse return;
        var buf: [512]u8 = undefined;
        const line: []const u8 = switch (u.kind) {
            .agent_start => std.fmt.bufPrint(&buf, "{s} · {s} · starting", .{ u.agent, u.session_id }) catch return,
            .tool_call => blk: {
                e.agent_calls += 1;
                break :blk std.fmt.bufPrint(&buf, "{s} · {d} call{s} · {s} {s}", .{ u.agent, e.agent_calls, if (e.agent_calls == 1) "" else "s", u.tool_name, util.firstLine(u.text, 120) }) catch return;
            },
            .agent_status, .notice => std.fmt.bufPrint(&buf, "{s} · {s}", .{ u.agent, util.firstLine(u.text, 160) }) catch return,
            .@"error" => std.fmt.bufPrint(&buf, "{s} · error: {s}", .{ u.agent, util.firstLine(u.text, 160) }) catch return,
            .agent_end => blk: {
                var tb: [32]u8 = undefined;
                break :blk std.fmt.bufPrint(&buf, "{s} · {s} · {d} call{s} · {s} tokens · ${d:.2}", .{
                    u.agent, u.text, e.agent_calls, if (e.agent_calls == 1) "" else "s", util.humanTokens(&tb, u.tokens_in + u.tokens_out), u.cost_usd,
                }) catch return;
            },
            else => return,
        };
        ui.gpa.free(e.status);
        e.status = ui.gpa.dupe(u8, line) catch "";
        e.version += 1;
        if (u.kind != .agent_end) term.write(ui.tty, osc.status(&sb, .{ .state = .working, .id = u.session_id, .title = u.agent, .msg = line }));
    }

    fn sink(ui: *Ui, u: Kernel.Update) void {
        if (u.depth > 0) {
            ui.agentUpdate(u);
            return ui.tick(ui.k);
        }
        switch (u.kind) {
            .text, .thinking => {
                const kind: EntryKind = if (u.kind == .text) .assistant else .thinking;
                var text = u.text;
                if (ui.open == null or ui.open.?.kind != kind) {
                    text = std.mem.trimStart(u8, text, "\n");
                    if (text.len == 0) return;
                    ui.open = ui.entryNew(kind, true);
                }
                ui.entryAdd(ui.open.?, text);
                ui.stream_dirty = true;
                // While pumping a turn, Kernel.pump invokes `tick_hook` right
                // after draining the entire completion batch — avoid redundant
                // per-token key-poll syscalls inside `sink`.
                if (ui.in_kernel) return;
            },
            .tool_call => ui.addTool(u.tool_id, u.tool_name, u.text),
            .tool_result => {
                if (ui.findTool(u.tool_id)) |e| ui.setResult(e, u.text, u.is_error);
                // the parent's call carries a foreground child's report
                if (std.mem.eql(u8, u.tool_name, oi.subagent.tool_name)) ui.agents.settle(u.tool_id, u.text, u.is_error);
            },
            .notice => ui.addText(ui.fmt("\x1b[33m· {s}" ++ reset, .{u.text}), true),
            .@"error" => {
                ui.addText(ui.fmt("\x1b[31m✗ {s}" ++ reset, .{u.text}), true);
                ui.turn_error = true;
                ui.report.setOutcome(ui.gpa, .@"error", u.text);
            },
            .turn_end => {
                ui.open = null;
                // the turn that just ended may have started a queued prompt,
                // and the composer foot must stop counting it
                ui.queued_dirty = true;
            },
            .title => if (std.mem.eql(u8, u.session_id, ui.s.sid)) ui.setTitle(util.firstLine(u.text, 60)),
            // a turn boundary: a background child's report was just written
            // to the path, and only the path knows it
            .turn_start => ui.agents.stale = true,
            .agent_start, .agent_end, .agent_status, .inbox, .step_end => {},
        }
        ui.tick(ui.k);
    }

    /// Called by the kernel while a turn waits; reads keys and redraws.
    fn tick(ui: *Ui, k: *Kernel) void {
        _ = k;
        if (ui.in_tick) return;
        ui.in_tick = true;
        defer {
            ui.in_tick = false;
            _ = ui.tick_arena.reset(.{ .retain_with_limit = 256 * 1024 });
        }
        var got = false;
        while (true) {
            const key = ui.keys.next(0);
            if (key == .none and !ui.keys.pending()) break;
            ui.onKey(key);
            got = true;
        }
        if (got or (ui.stream_dirty and ui.now() - ui.last_draw >= 33) or ui.now() - ui.last_draw >= 80) ui.frame();
    }

    /// The Asker: queue the request; the head of the queue is on screen and
    /// answered by `approvalKey` (keys are read by `tick` while the kernel
    /// pumps, and by the main loop when idle).
    fn ask(ui: *Ui, k: *Kernel, q: Kernel.Ask) void {
        _ = k;
        const gpa = ui.gpa;
        const sa = ui.scratch();
        const prefix = std.fmt.allocPrint(sa, "{s}: ", .{q.tool}) catch "";
        const body = if (std.mem.startsWith(u8, q.summary, prefix)) q.summary[prefix.len..] else q.summary;
        var b: std.ArrayList(u8) = .empty;
        if (q.label.len > 0) b.print(sa, "\x1b[35m{s}\x1b[0m\n", .{q.label}) catch {};
        b.appendSlice(sa, body) catch {};
        // a write or edit shows what it would change
        if (q.diff.len > 0) {
            b.append(sa, '\n') catch {};
            var lines = std.mem.splitScalar(u8, std.mem.trimEnd(u8, q.diff, "\n"), '\n');
            while (lines.next()) |l| {
                const color: []const u8 = if (std.mem.startsWith(u8, l, "+++") or std.mem.startsWith(u8, l, "---")) "\x1b[1m" else if (std.mem.startsWith(u8, l, "+")) "\x1b[32m" else if (std.mem.startsWith(u8, l, "-")) "\x1b[31m" else if (std.mem.startsWith(u8, l, "@@")) "\x1b[36m" else "\x1b[2m";
                b.print(sa, "\n{s}{s}\x1b[0m", .{ color, l }) catch break;
            }
        }
        const text = gpa.dupe(u8, b.items) catch "";
        const rules = std.mem.join(gpa, ", ", q.rules) catch "";
        ui.asks.append(gpa, .{ .id = q.id, .tool = gpa.dupe(u8, q.tool) catch "", .text = text, .rules = rules }) catch return;
        ui.open = null;
        ui.showAsk();
    }

    /// An agent was cancelled while its request waited.
    fn dismissAsk(ui: *Ui, id: u32) void {
        for (ui.asks.items, 0..) |x, i| if (x.id == id) {
            const removed = ui.asks.orderedRemove(i);
            ui.gpa.free(removed.tool);
            ui.gpa.free(removed.text);
            ui.gpa.free(removed.rules);
            if (i == 0) ui.showAsk();
            return;
        };
    }

    fn showAsk(ui: *Ui) void {
        if (ui.asks.items.len == 0) {
            ui.asking = false;
            ui.ask_tool = "";
            ui.ask_text = "";
            ui.ask_rules = "";
            return;
        }
        const head = ui.asks.items[0];
        if (ui.asking and ui.ask_text.ptr == head.text.ptr) return;
        ui.ask_tool = head.tool;
        ui.ask_text = head.text;
        ui.ask_rules = head.rules;
        ui.ask_sel = 0;
        ui.asking = true;
    }

    /// The Questioner: copy the call's questions into a dialog and queue it
    /// behind any approval already on screen.
    fn askQuestion(ui: *Ui, k: *Kernel, q: Kernel.AskQuestion) void {
        const d = qdialog.Dialog.init(ui.gpa, q.id, q.questions) catch {
            // no dialog, no answer: dismiss instead of holding the turn
            k.answerQuestion(q.id, "{\"dismiss\":true}");
            return;
        };
        ui.q_asks.append(ui.gpa, d) catch {
            d.deinit();
            k.answerQuestion(q.id, "{\"dismiss\":true}");
            return;
        };
        ui.open = null;
        ui.showQuestion();
    }

    /// An agent was cancelled while its question waited.
    fn dismissQuestion(ui: *Ui, id: u32) void {
        for (ui.q_asks.items, 0..) |d, i| if (d.id == id) {
            _ = ui.q_asks.orderedRemove(i);
            d.deinit();
            ui.showQuestion();
            return;
        };
    }

    fn showQuestion(ui: *Ui) void {
        ui.q_on = ui.q_asks.items.len > 0;
    }

    fn questionKey(ui: *Ui, key: Key) void {
        if (ui.q_asks.items.len == 0) {
            ui.q_on = false;
            return;
        }
        const d = ui.q_asks.items[0];
        const outcome = d.key(key);
        if (outcome == .idle) return;
        const line = if (outcome == .answered) d.summary(ui.scratch()) else "";
        const payload = if (outcome == .answered) d.payload(ui.scratch()) else "{\"dismiss\":true}";
        _ = ui.q_asks.orderedRemove(0);
        defer d.deinit();
        ui.k.answerQuestion(d.id, payload);
        if (outcome == .answered) {
            ui.addText(ui.fmt("\x1b[36m?\x1b[0m {s}", .{line}), true);
        } else {
            ui.addText(ui.fmt("\x1b[33m?\x1b[0m dismissed" ++ reset, .{}), true);
        }
        ui.showQuestion();
    }

    /// Moves what the redirected stdout/stderr received into the conversation.
    fn drainOutput(ui: *Ui) void {
        const c = ui.captured orelse return;
        c.mu.lockUncancelable(ui.io);
        if (c.buf.items.len == 0) {
            c.mu.unlock(ui.io);
            return;
        }
        ui.out_part.appendSlice(ui.gpa, c.buf.items) catch {};
        c.buf.clearRetainingCapacity();
        c.mu.unlock(ui.io);
        var pos: usize = 0;
        while (std.mem.findScalarPos(u8, ui.out_part.items, pos, '\n')) |i| {
            const line = ui.out_part.items[pos..i];
            const n = ui.entries.items.len;
            var e = ui.out_entry;
            if (e == null or n == 0 or ui.entries.items[n - 1] != e.?) {
                const after_text = n > 0 and ui.entries.items[n - 1].kind == .text;
                e = ui.entryNew(.text, !after_text);
                ui.out_entry = e;
                ui.open = null;
            } else ui.entryAdd(e.?, "\n");
            ui.entryAdd(e.?, line);
            pos = i + 1;
        }
        if (pos > 0) {
            const rem = ui.out_part.items.len - pos;
            if (rem > 0) std.mem.copyForwards(u8, ui.out_part.items[0..rem], ui.out_part.items[pos..]);
            ui.out_part.shrinkRetainingCapacity(rem);
        }
    }

    // ---- input ------------------------------------------------------------------------

    fn inputWidth(ui: *const Ui) i32 {
        return @max(ui.cur.w - 6, 10);
    }

    fn setHint(ui: *Ui, s: []const u8) void {
        ui.hint.clearRetainingCapacity();
        ui.hint.appendSlice(ui.gpa, s) catch {};
        ui.hint_at = ui.now();
    }

    /// Cancels this session's turn and the sub-agents it waits on;
    /// background agents keep running (`/agents stop` stops them).
    fn cancelTurn(ui: *Ui) void {
        if (!ui.k.cancelSession(ui.s.sid)) ui.k.requestCancel();
        ui.setHint("cancelling…");
    }

    fn onKey(ui: *Ui, key: Key) void {
        if (key == .none) return;
        if (ui.asking) return ui.approvalKey(key);
        if (ui.q_on) return ui.questionKey(key);
        if (ui.key_for.len > 0) return ui.secretKey(key);
        if (ui.qlist.open) return ui.queueKey(key);
        switch (key) {
            .mouse_down, .mouse_drag, .mouse_up => return ui.mouse(key),
            .wheel_up, .wheel_down, .page_up, .page_down => {},
            else => ui.sel_on = false,
        }
        const page: i32 = @max(ui.cur.h - 8, 3);
        const a = ui.scratch();
        var menu = Menu.build(&ui.ed, ui.s, a, ui.in_kernel);
        // The strip and its detail view take their own keys; every other key
        // reaches the composer and the menus exactly as before.
        if (ui.agentKey(key, menu.visible)) return;
        switch (key) {
            .page_up => return ui.scrollBy(page),
            .page_down => return ui.scrollBy(-page),
            .wheel_up => return ui.scrollBy(3),
            .wheel_down => return ui.scrollBy(-3),
            .ctrl_o => {
                // Every block opens or closes together; ctrl+t moves one.
                ui.detail = !ui.detail;
                for (ui.entries.items) |e| e.expanded = ui.detail;
                return;
            },
            .ctrl_t => {
                ui.toggleNewestBlock();
                return;
            },
            .ctrl_l => {
                ui.redraw = true;
                return;
            },
            .ctrl_z => return ui.suspendUi(),
            .ctrl_v => return ui.pasteImage(),
            .ctrl_q => return ui.openQueue(),
            .paste_image => |bytes| return ui.pasteBytes(bytes, "terminal"),
            .paste => |t| {
                if (clipboard.filePath(ui.scratch(), ui.io, ui.k.env, t)) |path| return ui.attachPath(path);
                // A very long paste is not a draft: it becomes a file the model
                // reads, so the composer stays usable.
                if (t.len > 4000 or think.lines(t) > 60) return ui.pasteText(t);
            },
            else => {},
        }
        if (ui.busy and ui.ed.draft.items.len == 0 and !menu.visible) {
            switch (key) {
                .ctrl_c => return ui.cancelTurn(),
                .esc => {
                    if (armed(ui.io, ui.ed.esc_at, 1000)) {
                        ui.ed.esc_at = 0;
                        ui.cancelTurn();
                    } else ui.ed.esc_at = ui.now();
                    return;
                },
                else => {},
            }
        }
        // Ctrl+Enter queues while a turn runs (Enter steers it). Where the
        // terminal does not report the modifier it arrives as a newline.
        const typed: Key = if (key == .ctrl_enter) blk: {
            const draft = util.trimSpace(ui.ed.text(a));
            if (ui.in_kernel and draft.len > 0 and !menu.visible) {
                // A command and an attachment have no queued form: say so
                // instead of queueing something the turn boundary cannot run.
                if (draft[0] == '/') {
                    ui.setHint("a command cannot be queued · it runs when the turn ends");
                    break :blk .newline;
                }
                if (draft[0] == '!' or ui.ed.shell) {
                    ui.setHint("a shell command cannot be queued · it waits for the turn");
                    break :blk .newline;
                }
                if (ui.images.items.len > 0) {
                    ui.setHint("a queued prompt cannot carry an attachment · send it as a steer");
                    break :blk .newline;
                }
                ui.ed.setDraft("");
                ui.ed.historyAdd(draft);
                if (ui.enqueue(draft)) return;
                ui.ed.setDraft(draft);
                ui.setHint("could not queue the prompt");
                break :blk .newline;
            }
            break :blk .newline;
        } else key;
        switch (ui.ed.handleKey(ui.k, a, &menu, typed, ui.inputWidth())) {
            .none => {},
            .submit => ui.submit(),
            .edit => ui.editDraft(ui.ed.text(a)),
            .shell => ui.shellSubmit(),
            .undo => ui.runCommand("/undo", false),
            .model => ui.runCommand("/model", false),
            .agent => ui.runCommand("/agent", false),
            .exit => {
                if (ui.in_kernel) ui.cancelTurn();
                if (key == .eof) ui.report.tty_gone = true;
                ui.quit = true;
            },
        }
        // MCP prompts join the command menu once listed (servers start lazily)
        if (!ui.in_kernel and ui.s.mcp_state == .idle and ui.ed.draft.items.len >= 4 and std.mem.startsWith(u8, ui.ed.text(a), "/mcp")) ui.s.fetchMcpCommands();
        if (ui.foot_pick and (ui.ed.draft.items.len == 0 or ui.ed.dismissed)) { // the picker was used or closed
            ui.ed.setDraft(ui.held);
            ui.ed.dismissed = true;
            ui.gpa.free(ui.held);
            ui.held = "";
            ui.foot_pick = false;
        }
    }

    /// True when the sub-agent strip or its detail view owned `key`.
    fn agentKey(ui: *Ui, key: Key, menu_visible: bool) bool {
        if (ui.agents.open) {
            switch (key) {
                .esc, .enter => {
                    ui.agents.open = false;
                    return true;
                },
                .ctrl_g => {
                    ui.agents.cycle();
                    ui.agents.fetchReport(ui.k);
                    return true;
                },
                .up => {
                    ui.agents.scrollBy(-1);
                    return true;
                },
                .down => {
                    ui.agents.scrollBy(1);
                    return true;
                },
                .page_up, .wheel_up => {
                    ui.agents.scrollBy(-8);
                    return true;
                },
                .page_down, .wheel_down => {
                    ui.agents.scrollBy(8);
                    return true;
                },
                // Any other key closes the view and goes to the composer, so
                // typing never lands in an invisible trap.
                else => {
                    ui.agents.open = false;
                    return false;
                },
            }
        }
        if (ui.agents.isEmpty()) return false;
        if (key == .ctrl_g) {
            ui.agents.cycle();
            return true;
        }
        // Enter opens the detail only on an empty composer: a prompt, a menu
        // choice and a shell command all reach Enter first.
        if (key == .enter and !menu_visible and !ui.ed.shell and ui.ed.draft.items.len == 0 and ui.ed.cur == 0) {
            ui.agents.open = true;
            ui.agents.scroll = 0;
            ui.agents.fetchReport(ui.k);
            return true;
        }
        return false;
    }

    /// Ctrl+V: saves the clipboard's image to a temp file and attaches it the
    /// same way an `@path` image is attached.
    fn pasteImage(ui: *Ui) void {
        var tmp: std.heap.ArenaAllocator = .init(ui.gpa);
        defer tmp.deinit();
        const bytes = clipboard.readImage(tmp.allocator(), ui.io, ui.k.env) orelse {
            ui.toastSet(clipboard.unavailableHint(ui.k.env));
            return;
        };
        ui.pasteBytes(bytes, "clipboard");
    }

    /// Attachment from raw image bytes (clipboard or a terminal's inline
    /// paste): written to a temp file first, so it carries a real name.
    /// Saves a long paste under the data directory and attaches it as a file.
    fn pasteText(ui: *Ui, text: []const u8) void {
        var tmp: std.heap.ArenaAllocator = .init(ui.gpa);
        defer tmp.deinit();
        const a = tmp.allocator();
        const name = std.fmt.allocPrint(a, "paste_{d}.txt", .{util.monoMs(ui.io)}) catch return;
        const path = std.fs.path.join(a, &.{ ui.k.cfg.data_dir, "pastes", name }) catch return;
        util.writeFile(ui.io, path, text) catch {
            ui.setHint("cannot save the pasted text");
            return;
        };
        ui.attachPath(path);
    }

    fn pasteBytes(ui: *Ui, bytes: []const u8, from: []const u8) void {
        if (ui.saveTempImage(bytes)) |path| {
            defer ui.gpa.free(path);
            return ui.attachPath(path);
        }
        ui.attachImage(bytes, from);
    }

    /// Writes `bytes` under the temp directory; the caller owns the path.
    fn saveTempImage(ui: *Ui, bytes: []const u8) ?[]const u8 {
        const kind = oi.media.sniffImage(bytes) orelse return null;
        const ext = switch (kind) {
            .png => "png",
            .jpeg => "jpg",
            .gif => "gif",
            .webp => "webp",
            else => "img",
        };
        var rnd: [4]u8 = undefined;
        ui.io.random(&rnd);
        const name = std.fmt.allocPrint(ui.gpa, "oi-paste-{s}.{s}", .{ std.fmt.bytesToHex(rnd, .lower), ext }) catch return null;
        defer ui.gpa.free(name);
        const path = util.join(ui.gpa, &.{ util.tempDir(ui.k.env), name }) catch return null;
        util.writeFile(ui.io, path, bytes) catch {
            ui.gpa.free(path);
            return null;
        };
        return path;
    }

    fn attachPath(ui: *Ui, path: []const u8) void {
        var tmp: std.heap.ArenaAllocator = .init(ui.gpa);
        defer tmp.deinit();
        const a = tmp.allocator();
        const st = std.Io.Dir.cwd().statFile(ui.io, path, .{}) catch {
            ui.setHint("cannot read that file");
            return;
        };
        if (st.size <= oi.media.max_file_bytes) {
            if (util.readFile(a, ui.io, path, oi.media.max_file_bytes + 1)) |bytes| {
                if (oi.media.sniff(bytes)) |media_fmt| {
                    if (oi.media.mediaFromBytes(a, bytes, oi.gate.relToCwd(ui.k.cfg.cwd, path))) |att| {
                        return ui.attachMedia(att, util.basename(path));
                    } else |e| {
                        if (media_fmt.kind() == .image) {
                            ui.setHint(ui.fmt("image not attached: {s}", .{oi.media.describeError(e)}));
                            return;
                        }
                    }
                }
            }
        }
        // Any other file (text, office docs, archives, oversized binaries):
        // insert an @mention so expand.zig attaches text or a binary reference.
        const rel = oi.gate.relToCwd(ui.k.cfg.cwd, path);
        const needs_quote = std.mem.findAny(u8, rel, " \t\"") != null;
        ui.ed.insertText(if (needs_quote) ui.fmt("@\"{s}\" ", .{rel}) else ui.fmt("@{s} ", .{rel}));
        ui.toastSet(ui.fmt("attached {s}", .{util.basename(path)}));
    }

    fn attachImage(ui: *Ui, bytes: []const u8, from: []const u8) void {
        const img = oi.media.fromBytes(ui.scratch(), bytes) catch |e| {
            ui.setHint(ui.fmt("image not attached: {s}", .{oi.media.describeError(e)}));
            return;
        };
        ui.attachMedia(img, from);
    }

    fn attachMedia(ui: *Ui, att: oi.media.Attachment, from: []const u8) void {
        const k = att.kind();
        switch (k) {
            .image => if (!ui.k.model.images) ui.setHint(ui.fmt("{s} does not accept images; it will get a placeholder", .{ui.k.cfg.model})),
            .document => if (!ui.k.model.pdf) ui.setHint(ui.fmt("{s} does not accept PDFs; it will get a placeholder", .{ui.k.cfg.model})),
            .audio => if (!ui.k.model.audio) ui.setHint(ui.fmt("{s} does not accept audio; it will get a placeholder", .{ui.k.cfg.model})),
        }
        ui.next_image += 1;
        ui.images.append(ui.gpa, .{
            .n = ui.next_image,
            .kind = k,
            .media_type = ui.gpa.dupe(u8, att.media_type) catch return,
            .data = ui.gpa.dupe(u8, att.data) catch return,
            .name = if (att.name.len > 0) ui.gpa.dupe(u8, att.name) catch return else "",
        }) catch return;
        ui.ed.insertText(ui.fmt("[{s} #{d}] ", .{ k.label(), ui.next_image }));
        ui.toastSet(ui.fmt("attached {s} #{d} from {s}", .{ k.label(), ui.next_image, from }));
    }

    fn toastSet(ui: *Ui, t: []const u8) void {
        ui.toast.clearRetainingCapacity();
        ui.toast.appendSlice(ui.gpa, t) catch {};
        ui.toast_at = ui.now();
    }

    /// The attachments whose "[image|pdf|audio #N]" marker is still in `text`,
    /// as canonical blocks; all pending attachments are released.
    fn takeImages(ui: *Ui, a: Allocator, text: []const u8) json.Value {
        defer {
            for (ui.images.items) |img| {
                ui.gpa.free(img.media_type);
                ui.gpa.free(img.data);
                if (img.name.len > 0) ui.gpa.free(img.name);
            }
            ui.images.clearRetainingCapacity();
        }
        var out = json.emptyArray(a);
        for (ui.images.items) |img| {
            const marker = std.fmt.allocPrint(a, "[{s} #{d}]", .{ img.kind.label(), img.n }) catch continue;
            if (std.mem.find(u8, text, marker) == null) continue;
            const blk = oi.media.block(a, .{
                .media_type = a.dupe(u8, img.media_type) catch continue,
                .data = a.dupe(u8, img.data) catch continue,
                .name = if (img.name.len > 0) a.dupe(u8, img.name) catch continue else "",
            }) catch continue;
            json.push(&out, blk) catch {};
        }
        return if (json.items(out).len > 0) out else .null;
    }

    fn scrollBy(ui: *Ui, n: i32) void {
        ui.scroll = @max(ui.scroll + n, 0);
    }

    /// Opens a command's picker in the input box, as if "/cmd " had been
    /// typed. A prompt being typed is held and comes back when the picker closes.
    fn openPicker(ui: *Ui, cmd: []const u8) void {
        if (ui.in_kernel) {
            ui.setHint(ui.fmt("/{s} opens when the turn ends", .{cmd}));
            return;
        }
        const draft = ui.ed.text(ui.scratch());
        if (!ui.foot_pick) {
            ui.held = ui.gpa.dupe(u8, if (std.mem.startsWith(u8, draft, "/")) "" else draft) catch "";
            ui.foot_pick = true;
        }
        ui.ed.setDraft(ui.fmt("/{s} ", .{cmd}));
    }

    fn approvalKey(ui: *Ui, key: Key) void {
        var pick: ?usize = null;
        switch (key) {
            .rune => |r| switch (r) {
                '1', 'y', 'Y' => pick = 0,
                '2', 'a', 'A' => pick = 1,
                '3', 'n', 'N' => pick = 2,
                else => {},
            },
            .left, .up, .shift_tab => ui.ask_sel = (ui.ask_sel + 2) % 3,
            .right, .down, .tab => ui.ask_sel = (ui.ask_sel + 1) % 3,
            .enter => pick = ui.ask_sel,
            .esc, .eof => pick = 2,
            .ctrl_c => {
                pick = 2;
                ui.cancelTurn();
            },
            else => {},
        }
        const p = pick orelse return;
        if (ui.asks.items.len == 0) {
            ui.asking = false;
            return;
        }
        const answers = [3]Kernel.AskAnswer{ .yes, .always, .no };
        const head = ui.asks.orderedRemove(0);
        defer {
            ui.gpa.free(head.tool);
            ui.gpa.free(head.text);
            ui.gpa.free(head.rules);
        }
        // no reusable rule: "always" is a plain yes
        const choice = if (p == 1 and head.rules.len == 0) 0 else p;
        ui.k.answer(head.id, answers[choice]);
        const t = head.tool;
        ui.addText(switch (choice) {
            0 => ui.fmt("\x1b[32m✓" ++ reset ++ " allowed " ++ bold ++ "{s}" ++ reset, .{t}),
            1 => ui.fmt("\x1b[32m✓" ++ reset ++ " always allowing " ++ bold ++ "{s}" ++ reset ++ dim ++ " (saved to projects.json)" ++ reset, .{head.rules}),
            else => ui.fmt("\x1b[31m✗" ++ reset ++ " denied " ++ bold ++ "{s}" ++ reset, .{t}),
        }, true);
        ui.asking = false;
        ui.showAsk();
    }

    fn closeKeyEntry(ui: *Ui) void {
        @memset(ui.key_buf.items, 0);
        ui.key_buf.clearRetainingCapacity();
        ui.key_for = "";
        ui.key_label = "";
        ui.key_hint = "";
    }

    fn secretKey(ui: *Ui, key: Key) void {
        switch (key) {
            .rune => |r| ui.key_buf.append(ui.gpa, r) catch {},
            .paste => |t| {
                var it: scr.Runes = .{ .s = util.trimSpace(t) };
                while (it.next()) |r| if (r >= 0x20) ui.key_buf.append(ui.gpa, r) catch {};
            },
            .backspace => _ = ui.key_buf.pop(),
            .ctrl_u, .word_backspace => ui.key_buf.clearRetainingCapacity(),
            .enter => {
                if (ui.key_buf.items.len == 0) return;
                const value = runesToString(ui.gpa, ui.key_buf.items);
                defer {
                    @memset(@constCast(value), 0);
                    ui.gpa.free(value);
                }
                var aw: Io.Writer.Allocating = .init(ui.scratch());
                ui.s.saveKey(ui.scratch(), &aw.writer, ui.key_for, value);
                ui.addOutput(aw.written(), true);
                ui.closeKeyEntry();
                ui.takeNextDraft();
            },
            .esc, .ctrl_c, .ctrl_d, .eof => {
                ui.addText(dim ++ "key entry cancelled" ++ reset, false);
                if (std.mem.eql(u8, ui.key_for, "opencode")) ui.ed.setDraft("/model opencode/");
                ui.closeKeyEntry();
            },
            else => {},
        }
    }

    fn takeNextDraft(ui: *Ui) void {
        const d = ui.s.takeNextDraft();
        if (d.len > 0) ui.ed.setDraft(d);
    }

    /// Command output as a conversation entry.
    fn addOutput(ui: *Ui, out: []const u8, gap: bool) void {
        const t = std.mem.trimEnd(u8, out, "\n");
        if (t.len > 0) ui.addText(t, gap);
    }

    fn submit(ui: *Ui) void {
        const a = ui.scratch();
        const text = util.trimSpace(ui.ed.text(a));
        ui.ed.setDraft("");
        if (text.len == 0) return;
        ui.ed.historyAdd(text);
        ui.ed.hist_idx = ui.ed.history.items.len;
        ui.scroll = 0;
        if (text[0] == '/') return ui.runCommand(text, true);
        if (ui.in_kernel) {
            // The turn is running (or a command is): enter steers it, and its
            // attachments go with it. With nothing to steer, the message is a
            // queued prompt for the next turn.
            if (ui.k.scopeOf(ui.s.sid) != null and ui.steer(text, ui.takeImages(a, text))) return;
            if (ui.images.items.len > 0) {
                ui.ed.setDraft(text);
                ui.setHint("a queued prompt cannot carry an attachment · send it after the turn");
                return;
            }
            if (ui.enqueue(text)) return;
            ui.ed.setDraft(text);
            ui.setHint("could not queue the prompt");
            return;
        }
        ui.runTurn(text);
    }

    /// Adds `text` to the turn that is running. False when no turn is running
    /// any more, so the caller queues it as an ordinary prompt instead.
    fn steer(ui: *Ui, text: []const u8, blocks: json.Value) bool {
        if (!Kernel.steer(ui.k, ui.scratch(), ui.s.sid, text, blocks)) return false;
        ui.entryAdd(ui.entryNew(.steer, true), text);
        ui.open = null;
        ui.setHint("steer · this turn sees it at its next step");
        return true;
    }

    /// Queues `text` for this session in the durable inbox. False when there is
    /// no session or the row could not be written: the caller keeps the draft.
    fn enqueue(ui: *Ui, text: []const u8) bool {
        if (ui.s.sid.len == 0) return false;
        var tmp: std.heap.ArenaAllocator = .init(ui.gpa);
        defer tmp.deinit();
        const a = tmp.allocator();
        const body = json.stringify(a, json.object(a, .{ .text = text }) catch return false) catch return false;
        _ = inbox.add(ui.k.io, ui.k.store.db, a, ui.s.sid, "", "queue", body, util.nowNs(ui.k.io)) catch return false;
        ui.queued_dirty = true;
        ui.setHint("queued · ctrl+q reviews the queue");
        return true;
    }

    /// The oldest queued prompt of this session, taken out of the inbox, or
    /// null. The text lives in `a`.
    fn takeQueued(ui: *Ui, a: Allocator) ?[]const u8 {
        if (ui.s.sid.len == 0) return null;
        const row = (inbox.take(ui.k.store.db, a, ui.s.sid) catch return null) orelse return null;
        ui.queued_dirty = true;
        const v = json.parseOrNull(a, row.body) orelse return null;
        const text = json.str(v, "text");
        if (text.len == 0) return null;
        return text;
    }

    /// Reloads the queue view after a row changed.
    fn refreshQueued(ui: *Ui) void {
        if (!ui.queued_dirty) return;
        _ = ui.queued_arena.reset(.retain_capacity);
        ui.queued = queue_view.load(ui.k.store.db, ui.queued_arena.allocator(), ui.s.sid);
        ui.qlist.clamp(ui.queued.len);
        if (ui.queued.len == 0) ui.qlist.open = false;
        ui.queued_dirty = false;
    }

    /// Ctrl+Q: review, steer or take back the prompts queued for this session.
    fn openQueue(ui: *Ui) void {
        ui.queued_dirty = true;
        ui.refreshQueued();
        if (ui.queued.len == 0) {
            ui.setHint("nothing is queued · ctrl+enter queues the draft");
            return;
        }
        ui.qlist.open = true;
        ui.open = null;
    }

    /// Keys of the review list: enter steers the prompt now, `d` deletes it,
    /// `e` puts it back in the composer, esc closes.
    fn queueKey(ui: *Ui, key: Key) void {
        ui.refreshQueued();
        const row = ui.qlist.selected(ui.queued.len) orelse {
            ui.qlist.open = false;
            return;
        };
        const item = ui.queued[row];
        switch (ui.qlist.key(key, ui.queued.len)) {
            .none => {},
            .close => ui.qlist.open = false,
            .steer => ui.steerQueued(item),
            .remove => ui.removeQueued(item),
            .edit => ui.editQueued(item),
        }
    }

    /// Deletes a queued row; false when it already started.
    fn dropQueued(ui: *Ui, item: queue_view.Item) bool {
        ui.queued_dirty = true;
        return inbox.cancel(ui.k.store.db, ui.s.sid, item.id) catch false;
    }

    fn steerQueued(ui: *Ui, item: queue_view.Item) void {
        // The queue view is reloaded by the next frame, which frees the row's
        // strings: keep a copy for the turn that may start below.
        var tmp: std.heap.ArenaAllocator = .init(ui.gpa);
        defer tmp.deinit();
        const text = tmp.allocator().dupe(u8, item.text) catch return;
        const running = ui.k.scopeOf(ui.s.sid) != null;
        // Inside the kernel pump only a steer is safe: starting a turn there
        // would re-enter it. Keep the row and say so.
        if (!running and ui.in_kernel) {
            ui.setHint("the turn ended · ctrl+q again once this command finishes");
            return;
        }
        if (!ui.dropQueued(item)) {
            ui.setHint("that prompt already started");
            return;
        }
        ui.qlist.open = false;
        if (running and ui.steer(text, .null)) return;
        // no turn to steer: the prompt is a prompt of its own now
        ui.runTurn(text);
    }

    fn removeQueued(ui: *Ui, item: queue_view.Item) void {
        if (!ui.dropQueued(item)) {
            ui.setHint("that prompt already started");
            return;
        }
        ui.setHint("deleted the queued prompt");
        ui.refreshQueued();
    }

    /// Takes a queued prompt out of the queue and puts it back in the composer.
    fn editQueued(ui: *Ui, item: queue_view.Item) void {
        if (!ui.dropQueued(item)) {
            ui.setHint("that prompt already started");
            return;
        }
        ui.qlist.open = false;
        ui.ed.insertText(if (ui.ed.draft.items.len > 0) ui.fmt("\n{s}", .{item.text}) else item.text);
        ui.setHint("the queued prompt is back in the composer");
    }

    fn runCommand(ui: *Ui, line: []const u8, typed: bool) void {
        const a = ui.scratch();
        var words = std.mem.tokenizeAny(u8, line, " \t\n");
        const first: []const u8 = words.next() orelse "/";
        const cmd = repl.find(first[1..]);
        if (ui.in_kernel) {
            // A turn owns the session, so a slash line waits for it: a typed
            // line goes back into the composer. A skill is a prompt template,
            // not a command, so it returns without a complaint; a command says
            // why it did nothing.
            if (typed) ui.ed.setDraft(line);
            if (ui.k.skills.find(oi.commands.split(line).name) == null) {
                ui.setHint("cannot use slash command when turn running");
            }
            return;
        }
        if (cmd == null and repl.isKernelCommand(ui.k, line)) {
            // A skill is a prompt template: without a task it would run empty.
            const sp = oi.commands.split(line);
            if (ui.k.skills.find(sp.name) != null and sp.args.len == 0) {
                ui.ed.setDraft(ui.fmt("/{s} ", .{sp.name}));
                ui.setHint("type the task after the skill name");
                return;
            }
            return ui.runTurn(line);
        }
        // /editor seeds the editor with its argument; the result becomes the
        // draft, ready to send. The draft itself was already cleared.
        if (repl.is(cmd, "editor")) return ui.editDraft(util.trimSpace(line[first.len..]));
        if (repl.is(cmd, "new")) {
            ui.clearEntries();
            ui.title.clearRetainingCapacity();
            ui.s.sid = "";
            ui.queued_dirty = true;
            ui.qlist.open = false;
            ui.report.setOutcome(ui.gpa, .idle, "");
            return;
        }
        const echo = ui.fmt(dim ++ "› {s}" ++ reset, .{line});
        ui.addText(echo, true);
        const was = ui.in_kernel;
        const before_sid = ui.s.sid;
        ui.in_kernel = true;
        var aw: Io.Writer.Allocating = .init(a);
        const quit = ui.s.run(a, &aw.writer, line);
        ui.in_kernel = was;
        if (quit) {
            ui.quit = true;
            return;
        }
        // Any command that changes the current session (resume, sessions,
        // fork, worktree) must rebuild the transcript; the entries belong to
        // the session that was open before.
        const switched = !std.mem.eql(u8, before_sid, ui.s.sid);
        if (switched or repl.is(cmd, "rewind") or repl.is(cmd, "undo") or repl.is(cmd, "resume") or repl.is(cmd, "worktree")) {
            ui.report.setOutcome(ui.gpa, .idle, "");
            ui.loadTranscript();
            ui.addText(echo, true);
        }
        ui.addOutput(aw.written(), false);
        ui.takeNextDraft();
        const need = ui.s.takeNeedKey();
        if (need.len > 0) {
            _ = ui.owned.reset(.retain_capacity);
            const oa = ui.owned.allocator();
            ui.key_for = need;
            ui.key_label = std.fmt.allocPrint(oa, "{s} API key", .{ui.s.providerName(need)}) catch "";
            ui.key_hint = ui.s.keyHint(oa, need);
        }
    }

    fn runTurn(ui: *Ui, text: []const u8) void {
        const k = ui.k;
        if (ui.s.sid.len == 0) {
            const sid = k.newSession(ui.scratch()) catch {
                ui.addText(ui.fmt("\x1b[31m✗ {s}" ++ reset, .{k.store.errmsg()}), true);
                return;
            };
            ui.s.setSid(sid);
            ui.s.persistSelection();
        }
        if (ui.title.items.len == 0) ui.setTitle(util.firstLine(text, 60));
        ui.entryAdd(ui.entryNew(.user, true), text);
        ui.open = null;
        ui.busy = true;
        ui.in_kernel = true;
        ui.turn_error = false;
        ui.report.setOutcome(ui.gpa, .idle, "");
        repl.busy.store(true, .seq_cst);
        ui.started = ui.now();
        ui.frame();
        var turn: std.heap.ArenaAllocator = .init(ui.gpa);
        defer turn.deinit();
        const blocks = ui.takeImages(turn.allocator(), text);
        const res = oi.agent.promptWith(k, turn.allocator(), .{ .sid = ui.s.sid, .text = text, .blocks = blocks, .agent = ui.s.agentProfile(k) });
        repl.busy.store(false, .seq_cst);
        ui.busy = false;
        ui.in_kernel = false;
        ui.open = null;
        if (res.err.len > 0 and !ui.turn_error) ui.addText(ui.fmt("\x1b[31m✗ {s}" ++ reset, .{res.err}), true);
        const cancelled = std.mem.eql(u8, res.stop_reason, "cancelled");
        if (cancelled) ui.addText("\x1b[33m· cancelled" ++ reset, true);
        // a cancelled turn waits on the user like any idle prompt
        if (cancelled) {
            ui.report.setOutcome(ui.gpa, .idle, "");
        } else if (res.err.len > 0) {
            ui.report.setOutcome(ui.gpa, .@"error", res.err);
        } else if (!ui.turn_error) ui.report.setOutcome(ui.gpa, .done, "");
    }

    /// Ctrl+X E, and /editor with its argument as the seed: the text goes to
    /// $VISUAL (or $EDITOR) in a temp file and comes back as the draft. The
    /// child owns the terminal while it runs, so the alt screen is left first
    /// and every exit path restores it.
    fn editDraft(ui: *Ui, seed: []const u8) void {
        const k = ui.k;
        const a = ui.scratch();
        var spec = util.trimSpace(util.getenv(k.env, "VISUAL"));
        if (spec.len == 0) spec = util.trimSpace(util.getenv(k.env, "EDITOR"));
        if (spec.len == 0) {
            ui.toastSet("set EDITOR or VISUAL");
            return;
        }
        var argv: std.ArrayList([]const u8) = .empty;
        var words = std.mem.tokenizeAny(u8, spec, " \t");
        while (words.next()) |word| argv.append(a, word) catch return;
        if (argv.items.len == 0) {
            ui.toastSet("set EDITOR or VISUAL");
            return;
        }
        const id = util.newId(a, ui.io, "oi-editor-") catch return;
        const path = util.join(a, &.{ util.tempDir(k.env), ui.fmt("{s}.md", .{id}) }) catch return;
        util.writeFile(ui.io, path, seed) catch {
            ui.toastSet("cannot write the temp file");
            return;
        };
        argv.append(a, path) catch {
            Io.Dir.cwd().deleteFile(ui.io, path) catch {};
            return;
        };

        ui.screenLeave();
        term.restore(ui.tty, &ui.saved);
        defer {
            if (term.raw(ui.tty)) |s| ui.saved = s;
            ui.screenEnter();
            ui.redraw = true;
            ui.report.last_len = 0;
            ui.reportResume(true);
        }
        defer Io.Dir.cwd().deleteFile(ui.io, path) catch {};

        var child = std.process.spawn(ui.io, .{
            .argv = argv.items,
            .cwd = .{ .path = k.cfg.cwd },
            .environ_map = k.env,
            .stdin = .inherit,
            .stdout = .inherit,
            .stderr = .inherit,
            .create_no_window = false,
        }) catch {
            ui.toastSet(ui.fmt("cannot start {s}", .{argv.items[0]}));
            return;
        };
        const status = child.wait(ui.io) catch null;
        const text = util.readFile(a, ui.io, path, 8 << 20) orelse {
            ui.toastSet("cannot read the temp file");
            return;
        };
        if (status == null or !status.?.success()) {
            ui.toastSet("the editor failed; draft unchanged");
            return;
        }
        var out = text;
        if (std.mem.endsWith(u8, out, "\n")) out = out[0 .. out.len - 1];
        if (std.mem.endsWith(u8, out, "\r")) out = out[0 .. out.len - 1];
        if (out.len == 0) {
            ui.toastSet("the editor returned nothing; draft unchanged");
            return;
        }
        ui.ed.setDraft(out);
    }

    /// Enter in shell mode: run the command the draft holds, as the agent's
    /// bash tool would, and put its output in the transcript. No model turn.
    fn shellSubmit(ui: *Ui) void {
        const a = ui.scratch();
        const cmd = util.trimSpace(ui.ed.text(a));
        if (cmd.len == 0) return; // an empty command does nothing
        if (ui.in_kernel) {
            ui.setHint("shell waits for the turn: ctrl+c cancels it");
            return;
        }
        ui.ed.shell = false;
        ui.ed.setDraft("");
        ui.scroll = 0;
        const e = ui.entryNew(.tool, true);
        e.tool_name = ui.gpa.dupe(u8, "!") catch "";
        ui.entryAdd(e, cmd);
        ui.open = null;
        ui.runShell(cmd, e);
    }

    fn runShell(ui: *Ui, cmd: []const u8, e: *Entry) void {
        var tmp: std.heap.ArenaAllocator = .init(ui.gpa);
        defer tmp.deinit();
        const a = tmp.allocator();
        const argv = oi.platform.shellArgv(a, ui.io, ui.k.env, cmd) catch {
            ui.setResult(e, "out of memory", true);
            return;
        };
        var cancel: oi.Scope.Cancel = .{};
        const params: oi.tools.BashParams = .{
            .io = ui.io,
            .cwd = ui.k.cfg.cwd,
            .argv = argv,
            .env = ui.k.env,
            .timeout_ms = 120_000,
            .cancel = &cancel,
        };
        const Job = struct {
            out: oi.tools.Output = .{ .content = "" },
            done: std.atomic.Value(bool) = .init(false),

            fn run(j: *@This(), job_a: Allocator, bp: oi.tools.BashParams) void {
                j.out = oi.tools.bash(job_a, bp);
                j.done.store(true, .release);
            }
        };
        var job: Job = .{};
        // The command runs on its own thread so this loop keeps reading keys:
        // ctrl+c must reach the cancel token while the command is still out.
        const thread = std.Thread.spawn(.{}, Job.run, .{ &job, a, params }) catch null;
        if (thread == null) {
            Job.run(&job, a, params);
        } else {
            var last = ui.now();
            while (!job.done.load(.acquire)) {
                if (ui.keys.next(60) == .ctrl_c) cancel.set();
                const t = ui.now();
                if (t - last >= 100) {
                    last = t;
                    ui.frame();
                }
            }
            thread.?.join();
        }
        ui.setResult(e, job.out.content, job.out.is_error);
    }

    fn suspendUi(ui: *Ui) void {
        ui.screenLeave();
        term.restore(ui.tty, &ui.saved);
        term.suspendSelf();
        if (term.raw(ui.tty)) |s| ui.saved = s;
        ui.screenEnter();
        // the shell may have replaced the status meanwhile; resume reports
        // are renewed after every stop
        ui.report.last_len = 0;
        ui.reportResume(true);
    }

    // ---- terminal reports -------------------------------------------------------------

    /// OSC 7501 for the root record: what the UI is doing now. Runs every
    /// frame; only a change reaches the terminal.
    fn reportStatus(ui: *Ui) void {
        const r = &ui.report;
        const title = ui.title.items;
        const session_busy = ui.s.sid.len > 0 and ui.k.scopeOf(ui.s.sid) != null;
        const st: osc.Status = if (ui.asks.items.len > 0)
            .{ .state = .blocked, .kind = .permission, .title = title, .msg = ui.fmt("Allow {s}?", .{ui.asks.items[0].tool}) }
        else if (ui.key_for.len > 0)
            .{ .state = .blocked, .kind = .auth, .title = title, .msg = ui.key_label }
        else if (ui.busy or session_busy)
            .{ .state = .working, .title = title, .msg = ui.runningTool() }
        else
            .{ .state = r.outcome, .title = title, .msg = r.outcome_msg.items };
        var buf: osc.StatusBuf = undefined;
        const out = osc.status(&buf, st);
        if (std.mem.eql(u8, out, r.last[0..r.last_len])) return;
        term.write(ui.tty, out);
        @memcpy(r.last[0..out.len], out);
        r.last_len = out.len;
    }

    /// "bash npm test" while this turn's newest tool call runs.
    fn runningTool(ui: *Ui) []const u8 {
        var i = ui.entries.items.len;
        while (i > 0) {
            i -= 1;
            const e = ui.entries.items[i];
            if (e.kind == .user) break;
            if (e.kind != .tool) continue;
            if (e.state != .running) break;
            return ui.fmt("{s} {s}", .{ e.tool_name, util.firstLine(e.text.items, 200) });
        }
        return "";
    }

    /// OSC 7577: tells the terminal to start this command, in this session
    /// and directory, after it restarts. Sent when the session changes, and
    /// always with `force`.
    fn reportResume(ui: *Ui, force: bool) void {
        const r = &ui.report;
        if (r.token.len == 0) return;
        if (!force) if (r.sid) |last| if (std.mem.eql(u8, last, ui.s.sid)) return;
        const a = ui.scratch();
        var argv: std.ArrayList([]const u8) = .empty;
        argv.appendSlice(a, r.cmd) catch return;
        if (ui.s.sid.len > 0) argv.appendSlice(a, &.{ "-s", ui.s.sid }) catch return;
        ui.sendResume(argv.items);
        if (r.sid) |old| ui.gpa.free(old);
        r.sid = ui.gpa.dupe(u8, ui.s.sid) catch null;
    }

    /// No `argv` clears the record: the user ended the program.
    fn sendResume(ui: *Ui, argv: []const []const u8) void {
        const out = osc.resumeReport(ui.scratch(), ui.report.token, .{
            .pid = oi.platform.pid(),
            .time = Io.Clock.real.now(ui.io).toSeconds(),
            .argv = argv,
            .cwd = ui.k.cfg.cwd,
        }) catch return;
        term.write(ui.tty, out);
    }

    /// The last reports of a deliberate quit: nothing to resume, nothing
    /// running. A lost terminal gets neither, so it can bring oi back.
    fn reportQuit(ui: *Ui) void {
        if (ui.report.tty_gone) return;
        var buf: osc.StatusBuf = undefined;
        term.write(ui.tty, osc.status(&buf, .{ .state = .idle }));
        if (ui.report.token.len > 0) ui.sendResume(&.{});
    }

    // ---- drawing ----------------------------------------------------------------------

    /// The spinner's current frame, 0..9. Also part of a running block's cache
    /// key, so each 80 ms step draws the next frame.
    fn phase(ui: *Ui) usize {
        return @intCast(@mod(@divTrunc(ui.now() - ui.started, 80), 10));
    }

    fn spinner(ui: *Ui) []const u8 {
        const frames = "⠋⠙⠹⠸⠼⠴⠦⠧⠇⠏";
        return frames[ui.phase() * 3 ..][0..3];
    }

    fn frame(ui: *Ui) void {
        ui.stream_dirty = false;
        ui.drainOutput();
        ui.reportStatus();
        ui.reportResume(false);
        const k = ui.k;
        const a = ui.scratch();
        // the composer foot and the review list read the queue as it is now
        ui.refreshQueued();
        if (k.cfg.mode != ui.mode_seen) { // shift+tab or /mode: keep it for later runs
            ui.mode_seen = k.cfg.mode;
            if (oi.config.set(a, ui.io, k.env, k.cfg.cwd, "permission_mode", k.cfg.mode.name())) |path| {
                ui.setHint(ui.fmt("mode saved to {s}", .{repl.homePath(a, k.env, path)}));
            } else |e| ui.setHint(ui.fmt("mode not saved: {s}", .{@errorName(e)}));
        }
        const sz = term.size();
        const cols: i32 = @intCast(sz.cols);
        const rows: i32 = @intCast(sz.rows);
        if (cols != ui.cur.w or rows != ui.cur.h or ui.redraw) {
            ui.cur.resize(ui.gpa, cols, rows, scr.blank);
            ui.prev.resize(ui.gpa, cols, rows, Cell.invalid);
            term.write(ui.tty, "\x1b[0m\x1b[2J");
            ui.redraw = false;
        } else ui.cur.clear();
        defer {
            var aw: Io.Writer.Allocating = .init(ui.scratch());
            scr.flush(&ui.cur, &ui.prev, ui.cursor, &aw.writer);
            if (aw.written().len > 0) term.write(ui.tty, aw.written());
            ui.last_draw = ui.now();
        }
        const b = &ui.cur;
        const W = b.w;
        const H = b.h;
        ui.cursor = null;
        if (W < 24 or H < 8) {
            _ = b.text(0, 0, "terminal too small", .{ .fg = scr.yellow });
            return;
        }

        // input box
        const iw = ui.inputWidth();
        const lay = layoutDraft(a, ui.ed.draft.items, ui.ed.cur, iw);
        const mentions = mentionRanges(a, ui.ed.draft.items) catch &.{};
        const nlines: i32 = @intCast(lay.rows.len);
        const crow: i32 = @intCast(lay.crow);
        const max_in = @max(1, @min(8, @divTrunc(H, 3)));
        const vs = std.math.clamp(crow - max_in + 1, 0, @max(0, nlines - max_in));
        const ve = @min(nlines, vs + max_in);
        const box_h = ve - vs + 2;
        const status_y = H - 1;
        const box_y = status_y - box_h;
        // The working line and the sub-agent strip take the rows above the
        // composer, so the transcript shrinks instead of being covered.
        if (ui.agents.stale) _ = ui.agents.reload(k, ui.s.sid);
        const strip_h: i32 = if (ui.agents.isEmpty()) 0 else 1;
        const work_h: i32 = if (ui.busy) 1 else 0;

        ui.drawHeader(W);
        ui.drawTranscript(2, 1, W - 4, box_y - 1 - strip_h - work_h);
        if (ui.toast.items.len > 0 and armed(ui.io, ui.toast_at, 2000)) {
            const msg = ui.fmt("✓ {s}", .{ui.toast.items});
            const tw = scr.strWidth(msg) + 4;
            if (tw < W - 4 and box_y > 4) {
                b.box(W - 3 - tw, 1, tw, 3, .{ .fg = scr.green }, .{});
                _ = b.text(W - 1 - tw, 2, msg, .{ .fg = scr.green, .attrs = .{ .bold = true } });
            }
        }

        const border: Style = if (ui.busy) .{ .fg = scr.border } else if (ui.ed.shell) .{ .fg = scr.yellow } else .{ .fg = scr.cyan };
        if (ui.busy) {
            // The turn's progress sits on its own row, right above the
            // composer: the box keeps its shape whether a turn runs or not.
            var db: [32]u8 = undefined;
            const label = ui.fmt("{s} working {s}", .{ ui.spinner(), formatDuration(&db, ui.now() - ui.started, false) });
            _ = b.textW(2, box_y - 1, label, .{ .fg = scr.yellow }, W - 4);
        }
        var opts: Buf.BoxOptions = .{};
        opts.foot = queue_view.foot(a, ui.queued);
        b.box(0, box_y, W, box_h, border, opts);
        var ri = vs;
        while (ri < ve) : (ri += 1) {
            const y = box_y + 1 + ri - vs;
            if (ri == 0) {
                if (ui.ed.shell) {
                    _ = b.text(2, y, "!", .{ .fg = scr.yellow, .attrs = .{ .bold = true } });
                } else _ = b.text(2, y, "›", .{ .fg = scr.cyan, .attrs = .{ .bold = true } });
            }
            const row = lay.rows[@intCast(ri)];
            var x: i32 = 4;
            var mi = row.start;
            while (mi < row.end) : (mi += 1) {
                const r = ui.ed.draft.items[mi];
                var rb: [4]u8 = undefined;
                const mst: Style = if (!ui.ed.shell and inMention(mentions, mi)) .{ .fg = scr.cyan, .attrs = .{ .bold = true } } else .{};
                x = b.textW(x, y, if (r == '\t') "    " else runeBytes(r, &rb), mst, W - 2 - x);
            }
        }
        if (ui.ed.draft.items.len == 0) {
            const ph = if (ui.ed.shell)
                "Shell command · enter runs · esc cancels"
            else if (ui.in_kernel)
                "Enter steers this turn · ctrl+enter queues · ctrl+c cancels"
            else
                "Ask anything, or type / for commands";
            _ = b.textW(4, box_y + 1, ph, .{ .fg = scr.gray }, W - 6);
        }
        ui.cursor = .{ .x = 4 + lay.ccol, .y = box_y + 1 + crow - vs };

        // pop-ups above the input box
        var menu: Menu = if (ui.in_kernel and ui.ed.draft.items.len == 0) .{} else Menu.build(&ui.ed, ui.s, a, ui.in_kernel);
        var right: []const u8 = "";
        if (ui.asking) {
            ui.drawApproval(box_y);
            ui.cursor = null;
            right = "1/y yes · 2/a always · 3/n no";
        } else if (ui.q_on and ui.q_asks.items.len > 0) {
            qdialog.Dialog.draw(ui.q_asks.items[0], &ui.cur, box_y, ui.scratch());
            ui.cursor = null;
            right = "↑↓ move · enter send · esc dismiss";
        } else if (ui.key_for.len > 0) {
            ui.drawKeyEntry(box_y);
            right = "enter save · esc cancel";
        } else if (ui.qlist.open and ui.queued.len > 0) {
            queue_view.draw(&ui.qlist, ui.queued, b, box_y - queue_view.height(ui.queued.len), a);
            ui.cursor = null;
            right = "↑↓ move · enter steer now · d delete · e edit · esc close";
        } else if (menu.visible) {
            ui.drawMenu(&menu, box_y);
            right = "↑↓ move · tab complete · enter select · esc close";
        }
        if (strip_h > 0) {
            AgentView.drawStrip(&ui.agents, b, box_y - 1 - work_h, W, ui.spinner());
            _ = AgentView.drawDetail(&ui.agents, b, box_y - 2 - work_h, W);
        }
        ui.drawStatus(status_y, right);
    }

    fn drawHeader(ui: *Ui, W: i32) void {
        const b = &ui.cur;
        const bar: Style = .{ .bg = scr.bar_bg };
        b.fill(0, 0, W, 1, bar);
        var x = b.text(1, 0, "●", .{ .fg = scr.cyan, .bg = scr.bar_bg });
        x = b.text(x + 1, 0, "oi", .{ .fg = scr.on_surface, .bg = scr.bar_bg, .attrs = .{ .bold = true } });
        x = b.text(x + 1, 0, oi.version, .{ .fg = scr.on_surface, .bg = scr.bar_bg, .attrs = .{ .dim = true } });
        x = b.textW(x + 2, 0, repl.homePath(ui.scratch(), ui.k.env, ui.k.cfg.cwd), .{ .fg = scr.on_surface, .bg = scr.bar_bg, .attrs = .{ .dim = true } }, @divTrunc(W, 2) - x);
        if (ui.branch.len > 0) x = b.text(x + 2, 0, ui.branch, .{ .fg = scr.green, .bg = scr.bar_bg });
        if (ui.title.items.len > 0) {
            const t = ui.title.items;
            const tw = @min(scr.strWidth(t), W - x - 4);
            if (tw > 8) _ = b.textW(W - 1 - tw, 0, t, .{ .fg = scr.on_surface, .bg = scr.bar_bg }, tw);
        }
    }

    fn transcriptRows(ui: *Ui, w: i32) []const []Cell {
        var rows: std.ArrayList([]Cell) = .empty;
        const a = ui.scratch();
        ui.row_owner.clearRetainingCapacity();
        for (ui.entries.items, 0..) |e, i| {
            if (e.gap and i > 0) {
                rows.append(a, &.{}) catch {};
                ui.row_owner.append(ui.gpa, 0) catch {};
            }
            const er = ui.entryRows(e, w);
            const block = e.kind == .thinking or e.kind == .tool;
            ui.row_owner.append(ui.gpa, if (block and er.len > 0) @intCast(i + 1) else 0) catch {};
            ui.row_owner.appendNTimes(ui.gpa, 0, er.len -| 1) catch {};
            rows.appendSlice(a, er) catch {};
        }
        return rows.items;
    }

    /// The selection as ordered (first, last) points, inclusive.
    fn selRange(ui: *const Ui) [2][2]i32 {
        const a = ui.sel_a;
        const b = ui.sel_b;
        if (b[0] < a[0] or (b[0] == a[0] and b[1] < a[1])) return .{ b, a };
        return .{ a, b };
    }

    /// The conversation area plus a 1-column scrollbar at its right edge.
    fn drawTranscript(ui: *Ui, x: i32, y: i32, w: i32, hh: i32) void {
        ui.tr = .{ .x = x, .y = y, .w = w, .hh = hh };
        if (hh <= 0) return;
        const b = &ui.cur;
        if (ui.entries.items.len == 0) return ui.drawWelcome(x, y, w, hh);
        const rows = ui.transcriptRows(w);
        const total: i32 = @intCast(rows.len);
        if (ui.scroll > 0 and total > ui.last_total) ui.scroll += total - ui.last_total;
        ui.last_total = total;
        const max_scroll = @max(0, total - hh);
        ui.scroll = std.math.clamp(ui.scroll, 0, max_scroll);
        const start = @max(0, total - hh - ui.scroll);
        const shown = @min(hh, total - start);
        var i: i32 = 0;
        while (i < shown) : (i += 1) b.row(x, y + i, rows[@intCast(start + i)], w);
        if (ui.sel_on) {
            const r = ui.selRange();
            const sa = r[0];
            const sb = r[1];
            i = 0;
            while (i < shown) : (i += 1) {
                const ri = start + i;
                if (ri < sa[0] or ri > sb[0]) continue;
                const c0 = if (ri == sa[0]) sa[1] else 0;
                const c1 = if (ri == sb[0]) sb[1] + 1 else @max(@as(i32, @intCast(rows[@intCast(ri)].len)), 1);
                var cx = @max(c0, 0);
                while (cx < @min(c1, w)) : (cx += 1) {
                    const cl = b.cell(x + cx, y + i);
                    cl.st.attrs.reverse = !cl.st.attrs.reverse;
                }
            }
        }
        var thumb: i32 = 0;
        var pos: i32 = 0;
        if (total > hh) {
            thumb = @max(1, @divTrunc(hh * hh, total));
            pos = @divTrunc(start * (hh - thumb), @max(max_scroll, 1));
            i = 0;
            while (i < hh) : (i += 1) {
                const on = i >= pos and i < pos + thumb;
                const bg: u32 = if (on) (if (ui.drag_bar) scr.scroll_active else scr.scroll) else scr.bar_bg;
                b.fill(x + w + 1, y + i, 1, 1, .{ .bg = bg });
            }
        }
        ui.tr = .{ .x = x, .y = y, .w = w, .hh = hh, .total = total, .start = start, .max_scroll = max_scroll, .thumb = thumb, .pos = pos };
    }

    /// Left-button drags select conversation text (copied on release) or
    /// move the scrollbar thumb; a click on the scrollbar track jumps there.
    fn mouse(ui: *Ui, key: Key) void {
        const t = &ui.tr;
        switch (key) {
            .mouse_down => |p| {
                ui.sel_on = false;
                // the strip: a click selects a tab and opens its detail
                if (AgentView.click(&ui.agents, p.x, p.y)) return;
                if (ui.agents.open) ui.agents.open = false;
                const in_rows = p.y >= t.y and p.y < t.y + t.hh;
                if (p.y == ui.foot_y) {
                    for (ui.foot) |sp| {
                        if (sp.cmd.len > 0 and p.x >= sp.x0 and p.x < sp.x1) ui.openPicker(sp.cmd);
                    }
                    return;
                }
                if (t.total > t.hh and in_rows and p.x > t.x + t.w) {
                    const off = p.y - t.y;
                    ui.drag_bar = true;
                    ui.drag_grab = if (off >= t.pos and off < t.pos + t.thumb) off - t.pos else @divTrunc(t.thumb, 2);
                    ui.scrollToThumb(off);
                    return;
                }
                if (in_rows and p.x >= t.x - 1 and p.x < t.x + t.w and ui.entries.items.len > 0) {
                    ui.selecting = true;
                    const pt = [2]i32{ t.start + p.y - t.y, @max(p.x - t.x, 0) };
                    ui.sel_a = pt;
                    ui.sel_b = pt;
                }
            },
            .mouse_drag => |p| {
                if (ui.drag_bar) return ui.scrollToThumb(p.y - t.y);
                if (!ui.selecting) return;
                var y = p.y;
                if (y < t.y) { // past the top or bottom edge: scroll along
                    ui.scroll += 1;
                    y = t.y;
                } else if (y >= t.y + t.hh) {
                    ui.scroll = @max(ui.scroll - 1, 0);
                    y = t.y + t.hh - 1;
                }
                ui.sel_b = .{ t.start + y - t.y, std.math.clamp(p.x - t.x, 0, @max(t.w - 1, 0)) };
                ui.sel_on = !std.mem.eql(i32, &ui.sel_a, &ui.sel_b);
            },
            .mouse_up => |p| {
                ui.drag_bar = false;
                if (ui.selecting) {
                    ui.selecting = false;
                    if (ui.sel_on) ui.copySelection() else ui.clickBlock(p.y);
                }
            },
            else => {},
        }
    }

    fn scrollToThumb(ui: *Ui, off: i32) void {
        const t = &ui.tr;
        const span = @max(t.hh - t.thumb, 1);
        const pos = std.math.clamp(off - ui.drag_grab, 0, span);
        ui.scroll = t.max_scroll - @divTrunc(pos * t.max_scroll, span);
    }

    /// A click on a block's line opens it; a click inside open text is left to
    /// the selection, so copying it still works.
    fn clickBlock(ui: *Ui, y: i32) void {
        const t = &ui.tr;
        if (ui.entries.items.len == 0 or t.hh <= 0) return;
        if (y < t.y or y >= t.y + t.hh) return;
        const row: usize = @intCast(t.start + y - t.y);
        if (row >= ui.row_owner.items.len) return;
        const owner = ui.row_owner.items[row];
        if (owner == 0 or owner > ui.entries.items.len) return;
        const e = ui.entries.items[owner - 1];
        e.expanded = !e.expanded;
    }

    fn selectionText(ui: *Ui) []const u8 {
        const a = ui.scratch();
        const rows = ui.transcriptRows(ui.tr.w);
        if (rows.len == 0) return "";
        const r = ui.selRange();
        const sa = r[0];
        const sb = r[1];
        var out: std.ArrayList(u8) = .empty;
        var ri: i32 = @max(sa[0], 0);
        const last: i32 = @min(sb[0], @as(i32, @intCast(rows.len)) - 1);
        while (ri <= last) : (ri += 1) {
            const row = rows[@intCast(ri)];
            const len: i32 = @intCast(row.len);
            const c0 = if (ri == sa[0]) sa[1] else 0;
            const c1 = @min(if (ri == sb[0]) sb[1] + 1 else len, len);
            var line: std.ArrayList(u8) = .empty;
            var cx = @max(c0, 0);
            while (cx < c1) : (cx += 1) {
                const cl = row[@intCast(cx)];
                if (cl.r == 0) continue;
                var rb: [4]u8 = undefined;
                line.appendSlice(a, runeBytes(cl.r, &rb)) catch {};
            }
            if (ri > sa[0]) out.append(a, '\n') catch {};
            out.appendSlice(a, std.mem.trimEnd(u8, line.items, " ")) catch {};
        }
        return out.items;
    }

    /// Copies with OSC 52 (the terminal's clipboard, which also works over
    /// SSH) and with the desktop's clipboard tool when there is one.
    fn copySelection(ui: *Ui) void {
        const a = ui.scratch();
        const text = ui.selectionText();
        if (text.len == 0) return;
        const enc = std.base64.standard.Encoder;
        const b64 = a.alloc(u8, enc.calcSize(text.len)) catch return;
        _ = enc.encode(b64, text);
        term.write(ui.tty, ui.fmt("\x1b]52;c;{s}\x07", .{b64}));
        const env = ui.k.env;
        const tools: []const []const []const u8 = if (builtin.os.tag.isDarwin())
            &.{&.{"pbcopy"}}
        else if (builtin.os.tag == .windows)
            &.{}
        else if (util.getenv(env, "WAYLAND_DISPLAY").len > 0)
            &.{&.{"wl-copy"}}
        else if (util.getenv(env, "DISPLAY").len > 0)
            &.{ &.{ "xclip", "-selection", "clipboard" }, &.{ "xsel", "--clipboard", "--input" } }
        else
            &.{};
        for (tools) |argv| {
            var child = std.process.spawn(ui.io, .{ .argv = argv, .environ_map = oi.platform.inherited_env, .stdin = .pipe, .stdout = .ignore, .stderr = .ignore }) catch continue;
            if (child.stdin) |f| {
                f.writeStreamingAll(ui.io, text) catch {};
                f.close(ui.io);
                child.stdin = null;
            }
            _ = child.wait(ui.io) catch {};
            break;
        }
        const n = scr.runeCount(text);
        ui.toast.clearRetainingCapacity();
        ui.toast.print(ui.gpa, "Copied {d} character{s} to the clipboard", .{ n, if (n == 1) "" else "s" }) catch {};
        ui.toast_at = ui.now();
    }

    fn drawWelcome(ui: *Ui, x: i32, y: i32, w: i32, hh: i32) void {
        const b = &ui.cur;
        const k = ui.k;
        const a = ui.scratch();
        const eff = k.model.effort(k.cfg.effort);
        const model = if (eff.len == 0) k.cfg.model else ui.fmt("{s} · {s}", .{ k.cfg.model, eff });
        var sb: [128]u8 = undefined;
        const Line = struct { []const u8, []const u8 };
        var info_buf: [5]Line = undefined;
        var info_n: usize = 0;
        info_buf[info_n] = .{ "model", model };
        info_n += 1;
        info_buf[info_n] = .{ "mode", k.cfg.mode.name() };
        info_n += 1;
        info_buf[info_n] = .{ "sandbox", if (k.cfg.sandbox == .off) "off" else oi.sandbox.describe(&sb) };
        info_n += 1;
        info_buf[info_n] = .{ "cwd", repl.homePath(a, k.env, k.cfg.cwd) };
        info_n += 1;
        if (k.cfg.no_save) {
            info_buf[info_n] = .{ "session", "ephemeral (not saved)" };
            info_n += 1;
        }
        const info = info_buf[0..info_n];
        const keys = [_]Line{
            .{ "/", "browse commands" },
            .{ "/provider", "connect a model provider" },
            .{ "/resume", "pick up an earlier session" },
            .{ "shift+tab", "change the permission mode" },
        };
        const n: i32 = @intCast(3 + info.len + 1 + keys.len);
        const bw = @min(w, 60);
        const bx = x + @divTrunc(w - bw, 2);
        const by = y + @max(0, @divTrunc(hh - n, 2));
        var cx = b.text(bx, by, "●", .{ .fg = scr.cyan });
        cx = b.text(cx + 1, by, "oi", .{ .attrs = .{ .bold = true } });
        _ = b.text(cx + 1, by, oi.version, .{ .fg = scr.gray });
        _ = b.textW(bx, by + 1, "a coding agent in one native binary", .{ .fg = scr.gray }, bw);
        var row = by + 3;
        for (info) |l| {
            _ = b.text(bx, row, l[0], .{ .fg = scr.gray });
            _ = b.textW(bx + 11, row, l[1], .{}, bw - 11);
            row += 1;
        }
        row += 1;
        for (keys) |l| {
            _ = b.text(bx, row, l[0], .{ .fg = scr.cyan });
            _ = b.textW(bx + 11, row, l[1], .{ .fg = scr.gray }, bw - 11);
            row += 1;
        }
    }

    fn drawMenu(ui: *Ui, menu: *const Menu, box_y: i32) void {
        const b = &ui.cur;
        const e = &ui.ed;
        const n: i32 = @intCast(menu.items.len);
        const mrows: i32 = @min(@min(menu_rows, n), @max(box_y - 3, 1));
        if (e.sel == null) e.sel = menu.defaultSel();
        const sel: i32 = std.math.clamp(@as(i32, @intCast(e.sel.?)), 0, n - 1);
        e.sel = @intCast(sel);
        var scroll: i32 = @intCast(e.scroll);
        if (sel < scroll) scroll = sel;
        if (sel >= scroll + mrows) scroll = sel - mrows + 1;
        scroll = std.math.clamp(scroll, 0, n - mrows);
        e.scroll = @intCast(scroll);
        const hh = mrows + 2;
        const y = box_y - hh;
        var title = ui.fmt("{s} {d}", .{ menu.noun, n });
        if (menu.cmd_phase and e.draft.items.len == 1) title = ui.fmt("{s} · type to filter", .{title});
        const foot = if (n > mrows) ui.fmt("{d}–{d} of {d}", .{ scroll + 1, scroll + mrows, n }) else "";
        b.box(0, y, b.w, hh, .{ .fg = scr.border }, .{ .title = title, .title_st = .{ .fg = scr.cyan, .attrs = .{ .bold = true } }, .foot = foot });
        var lw: i32 = 0;
        var i = scroll;
        while (i < scroll + mrows) : (i += 1) lw = @max(lw, scr.strWidth(menu.items[@intCast(i)].label));
        lw = @min(lw, @max(@divTrunc(b.w, 2), 12));
        i = scroll;
        while (i < scroll + mrows) : (i += 1) {
            const it = menu.items[@intCast(i)];
            const ry = y + 1 + i - scroll;
            const is_sel = i == sel;
            if (it.group) {
                // A section header: no marker, no highlight, no check mark.
                _ = b.textW(2, ry, it.label, .{ .fg = scr.gray, .attrs = .{ .bold = true } }, @max(b.w - 4, 1));
                if (it.desc.len > 0) {
                    const x = 2 + scr.strWidth(it.label) + 2;
                    if (x < b.w - 2) _ = b.textW(x, ry, it.desc, .{ .fg = scr.gray }, b.w - 2 - x);
                }
                continue;
            }
            const bg: u32 = if (is_sel) scr.sel_bg else 0;
            if (is_sel) b.fill(1, ry, b.w - 2, 1, .{ .bg = bg });
            _ = b.text(2, ry, if (is_sel) "›" else " ", .{ .fg = scr.cyan, .bg = bg, .attrs = .{ .bold = true } });
            _ = b.textW(4, ry, it.label, .{ .fg = if (is_sel) scr.cyan else 0, .bg = bg, .attrs = .{ .bold = is_sel } }, lw);
            var x = 4 + lw + 3;
            if (!menu.cmd_phase) {
                if (it.current) _ = b.text(x, ry, "✓", .{ .fg = scr.green, .bg = bg });
                x += 2;
            }
            _ = b.textW(x, ry, it.desc, .{ .fg = if (is_sel) scr.on_surface else scr.gray, .bg = bg }, b.w - 2 - x);
        }
    }

    fn drawApproval(ui: *Ui, box_y: i32) void {
        const b = &ui.cur;
        const w = b.w;
        var rows: std.ArrayList([]Cell) = .empty;
        scr.layoutAnsi(ui.scratch(), &rows, ui.ask_text, w - 6, 2, .{}) catch {};
        // diffs get the room the screen has
        const room: usize = @intCast(@max(box_y - 6, 8));
        const cap: usize = if (std.mem.findScalar(u8, ui.ask_text, '\n') != null) room else 8;
        const cut = rows.items.len > cap;
        if (cut) rows.shrinkRetainingCapacity(cap);
        const hh: i32 = @as(i32, @intCast(rows.items.len)) + 4;
        const y = @max(1, box_y - hh);
        b.box(0, y, w, hh, .{ .fg = scr.yellow }, .{
            .title = ui.fmt("Allow {s}?", .{ui.ask_tool}),
            .title_st = .{ .fg = scr.yellow, .attrs = .{ .bold = true } },
            .foot = "enter confirm · esc deny",
        });
        for (rows.items, 0..) |r, ii| {
            const i: i32 = @intCast(ii);
            if (cut and ii == rows.items.len - 1) {
                _ = b.text(3, y + 1 + i, "…", .{ .fg = scr.gray });
                continue;
            }
            b.row(3, y + 1 + i, r, w - 6);
        }
        const always = if (ui.ask_rules.len > 0) ui.fmt("Always allow {s}", .{util.cutUtf8(ui.ask_rules, 60)}) else "Yes (no reusable rule)";
        const labels = [3][]const u8{ "Yes", always, "No" };
        var x: i32 = 3;
        const oy = y + hh - 2;
        for (labels, 0..) |l, i| {
            const is_sel = i == ui.ask_sel;
            const st: Style = .{ .fg = if (is_sel) scr.on_surface else scr.gray, .bg = if (is_sel) scr.sel_bg else 0, .attrs = .{ .bold = is_sel } };
            x = b.textW(x, oy, ui.fmt(" {d} {s} ", .{ i + 1, l }), st, w - 4 - x) + 2;
        }
    }

    fn drawKeyEntry(ui: *Ui, box_y: i32) void {
        const b = &ui.cur;
        const w = b.w;
        const hh = 5;
        const y = @max(1, box_y - hh);
        b.box(0, y, w, hh, .{ .fg = scr.cyan }, .{ .title = ui.key_label, .title_st = .{ .fg = scr.cyan, .attrs = .{ .bold = true } }, .foot = "hidden · enter save · esc cancel" });
        _ = b.textW(3, y + 1, ui.key_hint, .{ .fg = scr.gray }, w - 6);
        _ = b.text(3, y + 3, "›", .{ .fg = scr.cyan, .attrs = .{ .bold = true } });
        const n = @min(@as(i32, @intCast(ui.key_buf.items.len)), w - 8);
        var x: i32 = 5;
        var i: i32 = 0;
        while (i < n) : (i += 1) x = b.text(x, y + 3, "•", .{});
        ui.cursor = .{ .x = x, .y = y + 3 };
    }

    fn drawStatus(ui: *Ui, y: i32, right_in: []const u8) void {
        const b = &ui.cur;
        const k = ui.k;
        const W = b.w;
        const badge: Style = switch (k.cfg.mode) {
            .ask => .{ .fg = scr.on_surface, .bg = scr.border },
            .auto => .{ .fg = scr.on_color, .bg = scr.yellow },
            .yolo => .{ .fg = scr.on_color, .bg = scr.red },
            .read_only => .{ .fg = scr.on_color, .bg = scr.cyan },
        };
        const x = b.text(0, y, ui.fmt(" {s} ", .{k.cfg.mode.name()}), badge);
        var left = k.cfg.model;
        const eff = k.model.effort(k.cfg.effort);
        if (eff.len > 0) left = ui.fmt("{s} · {s}", .{ left, eff });
        ui.foot_y = y;
        ui.foot[0] = .{ .x0 = 0, .x1 = x, .cmd = "mode" };
        const mx = x + 1 + scr.strWidth(k.cfg.model);
        ui.foot[1] = .{ .x0 = x + 1, .x1 = mx, .cmd = "model" };
        ui.foot[2] = if (eff.len > 0) .{ .x0 = mx + 3, .x1 = mx + 3 + scr.strWidth(eff), .cmd = "effort" } else .{};
        const session_label = if (k.cfg.no_save) "ephemeral" else if (ui.s.sid.len > 0) oi.checkpoint.shortId(ui.s.sid) else "new session";
        left = ui.fmt("{s} · {s}", .{ left, session_label });
        var right = right_in;
        if (armed(ui.io, ui.ed.ctrl_c_at, 2000)) {
            right = "press ctrl+c again to exit";
        } else if (armed(ui.io, ui.ed.esc_at, 1000)) {
            right = if (ui.busy and ui.ed.draft.items.len == 0) "press esc again to cancel" else "press esc again to clear";
        } else if (ui.hint.items.len > 0 and armed(ui.io, ui.hint_at, 3000)) {
            right = ui.hint.items;
        } else if (right.len == 0 and ui.scroll > 0) {
            right = ui.fmt("↓ {d} more lines · pgdn", .{ui.scroll});
        } else if (right.len == 0 and ui.busy) {
            right = "ctrl+c cancel · ctrl+o detail";
        } else if (right.len == 0) {
            right = "/ commands · shift+tab mode · ctrl+o detail";
        }
        // The right side ends one column short of the edge, two columns clear of the
        // left; past two thirds of the bar it yields the row to the left.
        const rw = scr.strWidth(right);
        const show_right = rw + 3 < @divTrunc(W * 2, 3);
        const left_end = b.textW(x + 1, y, left, .{ .fg = scr.gray }, W - x - 1 - (if (show_right) rw + 3 else 0));
        if (show_right and left_end + 2 + rw <= W - 1) _ = b.text(W - 1 - rw, y, right, .{ .fg = scr.gray });
    }

    // ---- lifecycle --------------------------------------------------------------------

    fn screenEnter(ui: *Ui) void {
        term.write(ui.tty, "\x1b[?1049h\x1b[?7l\x1b[?25l\x1b[?2004h\x1b[?1002h\x1b[?1006h");
        ui.redraw = true;
    }

    fn screenLeave(ui: *Ui) void {
        term.write(ui.tty, "\x1b[?1006l\x1b[?1002l\x1b[?2004l\x1b[0m\x1b[?7h\x1b[?25h\x1b[?1049l");
    }

    fn deinit(ui: *Ui) void {
        if (ui.branch.len > 0) ui.gpa.free(ui.branch);
        for (ui.asks.items) |x| {
            ui.gpa.free(x.tool);
            ui.gpa.free(x.text);
            ui.gpa.free(x.rules);
        }
        ui.asks.deinit(ui.gpa);
        for (ui.q_asks.items) |d| d.deinit();
        ui.q_asks.deinit(ui.gpa);
        for (ui.images.items) |img| {
            ui.gpa.free(img.media_type);
            ui.gpa.free(img.data);
            if (img.name.len > 0) ui.gpa.free(img.name);
        }
        ui.images.deinit(ui.gpa);
        ui.agents.deinit();
        ui.clearEntries();
        ui.entries.deinit(ui.gpa);
        ui.row_owner.deinit(ui.gpa);
        ui.queued_arena.deinit();
        ui.gpa.free(ui.held);
        ui.title.deinit(ui.gpa);
        ui.hint.deinit(ui.gpa);
        ui.toast.deinit(ui.gpa);
        ui.key_buf.deinit(ui.gpa);
        ui.out_part.deinit(ui.gpa);
        ui.report.outcome_msg.deinit(ui.gpa);
        if (ui.report.sid) |x| ui.gpa.free(x);
        ui.cur.deinit(ui.gpa);
        ui.prev.deinit(ui.gpa);
        ui.keys.deinit();
        ui.ed.deinit();
        ui.loop_arena.deinit();
        ui.tick_arena.deinit();
        ui.owned.deinit();
    }
};

/// Human-readable elapsed duration: "0s", "45s", "1m5s", "1h2m3s", "1d2h".
/// When `tenths` is true, sub-minute durations keep one decimal place ("12.3s").
pub fn formatDuration(buf: []u8, ms_in: i64, tenths: bool) []const u8 {
    const ms: u64 = @intCast(@max(ms_in, 0));
    if (tenths) {
        const t = (ms + 50) / 100;
        if (t < 600) return std.fmt.bufPrint(buf, "{d}.{d}s", .{ t / 10, t % 10 }) catch "?";
        return formatWholeSeconds(buf, t / 10);
    }
    return formatWholeSeconds(buf, ms / 1000);
}

fn formatWholeSeconds(buf: []u8, secs: u64) []const u8 {
    const d = secs / 86400;
    const h = secs % 86400 / 3600;
    const m = secs % 3600 / 60;
    const s = secs % 60;
    return (if (d > 0)
        std.fmt.bufPrint(buf, "{d}d{d}h", .{ d, h })
    else if (h > 0)
        std.fmt.bufPrint(buf, "{d}h{d}m{d}s", .{ h, m, s })
    else if (m > 0)
        std.fmt.bufPrint(buf, "{d}m{d}s", .{ m, s })
    else
        std.fmt.bufPrint(buf, "{d}s", .{s})) catch "?";
}

/// " · 4.0k in / 49 out · 40% cached · $0.0087"
pub fn usageSuffix(buf: []u8, r: oi.agent.TurnResult) []const u8 {
    if (r.tokens_in == 0 and r.tokens_out == 0) return "";
    var w: Io.Writer = .fixed(buf);
    var b1: [16]u8 = undefined;
    var b2: [16]u8 = undefined;
    w.print(" · {s} in / {s} out", .{ util.humanTokens(&b1, r.tokens_in), util.humanTokens(&b2, r.tokens_out) }) catch {};
    if (r.cache_read > 0 and r.tokens_in > 0) w.print(" · {d}% cached", .{@divTrunc(r.cache_read * 100, r.tokens_in)}) catch {};
    if (r.cost_usd > 0) w.print(" · ${d:.4}", .{r.cost_usd}) catch {};
    return w.buffered();
}

pub const Options = struct {
    /// `OSC7577_TOKEN` from the environment ("" when the terminal set none).
    resume_token: []const u8 = "",
    /// The command that starts the UI again, without a session flag.
    resume_cmd: []const []const u8 = &.{},
};

/// Runs the interactive session; null when there is no terminal to use.
/// `line_sink` is the line-mode client, replaced while the UI runs.
pub fn run(k: *Kernel, s: *repl.Session, line_sink: u32, opts: Options) ?u8 {
    {
        var arena: std.heap.ArenaAllocator = .init(k.gpa);
        defer arena.deinit();
        if (theme.select(arena.allocator(), k.io, k.env, k.cfg.cwd, k.cfg.theme) == .unknown) {
            // The UI still starts; the header hint names the bad theme below.
            theme.active = "auto";
        }
    }
    const tty = term.open() orelse return null;
    const saved = term.raw(tty) orelse {
        term.close(tty);
        return null;
    };
    const gpa = k.gpa;
    const ui = gpa.create(Ui) catch return null;
    defer gpa.destroy(ui);
    s.tui = true;
    ui.* = .{
        .k = k,
        .gpa = gpa,
        .io = k.io,
        .s = s,
        .tty = tty,
        .saved = saved,
        .keys = .{ .tty = tty, .gpa = gpa },
        .ed = .{ .gpa = gpa, .io = k.io },
        .loop_arena = .init(gpa),
        .tick_arena = .init(gpa),
        .queued_arena = .init(gpa),
        .owned = .init(gpa),
        .agents = AgentStrip.Strip.init(gpa),
        .mode_seen = k.cfg.mode,
        .report = if (k.cfg.no_save) .{} else .{ .token = opts.resume_token, .cmd = opts.resume_cmd },
    };
    defer ui.deinit();
    ui.branch = vcs.branchName(gpa, k.io, k.cfg.cwd) orelse "";
    ui.ed.init(k);
    term.current = tty;
    defer term.current = null;

    // stdout and stderr feed the conversation while the screen is up
    if (std.heap.page_allocator.create(Captured)) |c| {
        c.* = .{ .io = k.io };
        if (c.cap.start()) {
            if (std.Thread.spawn(.{}, Captured.reader, .{c})) |t| {
                t.detach();
                ui.captured = c;
            } else |_| c.cap.stop();
        }
    } else |_| {}
    k.unsubscribe(line_sink);
    const sink_id = k.subscribe(.init(ui, Ui.sink));
    const old_asker = k.asker;
    const old_questioner = k.questioner;
    k.asker = .init(ui, Ui.ask, Ui.dismissAsk);
    k.questioner = .init(ui, Ui.askQuestion, Ui.dismissQuestion);
    k.tick_hook = .init(ui, Ui.tick);
    ui.screenEnter();
    if (s.sid.len > 0) ui.loadTranscript();

    var need_frame = true;
    var was_armed = false;
    while (!ui.quit) {
        _ = ui.loop_arena.reset(.{ .retain_with_limit = 256 * 1024 });
        // a turn the kernel started on its own (a background agent's report)
        // holds the session: queued prompts wait for it
        const session_busy = ui.s.sid.len > 0 and k.scopeOf(ui.s.sid) != null;
        // A prompt queued for this session starts as soon as nothing runs:
        // one per turn end, like the daemon's inbox.
        if (!ui.in_kernel and !session_busy) {
            var qa: std.heap.ArenaAllocator = .init(gpa);
            defer qa.deinit();
            if (ui.takeQueued(qa.allocator())) |text| {
                ui.runTurn(text);
                need_frame = true;
                continue;
            }
        }
        const sz_now = term.size();
        const resized = @as(i32, @intCast(sz_now.cols)) != ui.cur.w or @as(i32, @intCast(sz_now.rows)) != ui.cur.h or ui.redraw;
        const has_captured = if (ui.captured) |c| blk: {
            c.mu.lockUncancelable(ui.io);
            const has = c.buf.items.len > 0;
            c.mu.unlock(ui.io);
            break :blk has;
        } else false;
        const any_armed = armed(ui.io, ui.ed.ctrl_c_at, 2000) or armed(ui.io, ui.ed.esc_at, 1000) or armed(ui.io, ui.hint_at, 3000) or armed(ui.io, ui.toast_at, 2000);
        const bg_active = k.runningTurns() > 0 or k.agents.children.items.len > 0 or k.asks.items.len > 0 or k.question_asks.items.len > 0 or ui.s.mcp_state == .fetching or ui.s.login_pending != null or k.catalog_refreshing;
        if (need_frame or resized or has_captured or any_armed or was_armed or bg_active) {
            ui.frame();
            need_frame = false;
        }
        was_armed = any_armed;
        var timeout: i32 = 250;
        if (any_armed) timeout = 100;
        // background agents keep running while the prompt is idle
        if (bg_active) {
            k.pumpFor(20);
            timeout = 30;
        } else if (k.timerDueIn()) |ms| {
            // plugin timers fire while the prompt is idle
            if (ms == 0) {
                k.pumpFor(0);
                need_frame = true;
            }
            timeout = @min(timeout, @as(i32, @intCast(@max(@min(ms, timeout), 10))));
        }
        const key = ui.keys.next(timeout);
        if (key != .none) {
            ui.onKey(key);
            need_frame = true;
        }
    }

    k.tick_hook = null;
    k.asker = old_asker;
    k.questioner = old_questioner;
    k.unsubscribe(sink_id);
    ui.reportQuit();
    ui.screenLeave();
    term.restore(tty, &ui.saved);
    if (ui.captured) |c| c.cap.stop();
    term.close(tty);
    if (s.sid.len > 0) {
        if (k.cfg.no_save) {
            std.debug.print("\x1b[2mephemeral session (not saved)\x1b[0m\n", .{});
        } else {
            std.debug.print("\x1b[2msession {s} · resume with: oi -s {s}\x1b[0m\n", .{ s.sid, oi.checkpoint.shortId(s.sid) });
        }
    }
    return 0;
}

// ---- line-mode approval -----------------------------------------------------------------

/// One-key approval on the controlling terminal: 1/y yes, 2/a always,
/// 3/n/esc no; arrows move, enter confirms. Ctrl-C answers no and cancels
/// the turn. Null when the terminal cannot go raw.
pub fn askRaw(gpa: Allocator, k: *Kernel, tty: term.Tty, tool: []const u8, summary: []const u8) ?Kernel.AskAnswer {
    var saved = term.raw(tty) orelse return null;
    defer term.restore(tty, &saved);
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const cols: i32 = @intCast(term.size().cols);
    var head: Io.Writer.Allocating = .init(a);
    const w = &head.writer;
    w.writeAll("\x1b[1;33m?\x1b[0m allow " ++ bold) catch {};
    w.writeAll(tool) catch {};
    w.writeAll(reset ++ "  ") catch {};
    const prefix = std.fmt.allocPrint(a, "{s}: ", .{tool}) catch "";
    const sum = if (std.mem.startsWith(u8, summary, prefix)) summary[prefix.len..] else summary;
    _ = scr.writeFit(w, util.firstLine(sum, 400), cols - 10 - scr.strWidth(tool));
    w.writeAll("\r\n") catch {};
    term.write(tty, head.written());

    const labels = [3][]const u8{ "yes", std.fmt.allocPrint(a, "always allow {s}", .{tool}) catch "always", "no" };
    const answers = [3]Kernel.AskAnswer{ .yes, .always, .no };
    var sel: usize = 0;
    var kr: term.KeyReader = .{ .tty = tty, .gpa = gpa };
    defer kr.deinit();
    while (true) {
        var line_buf: [1024]u8 = undefined;
        var lw: Io.Writer = .fixed(&line_buf);
        lw.writeAll("\r\x1b[K  ") catch {};
        for (labels, 0..) |l, i| {
            if (i == sel) {
                lw.print(accent ++ bold ++ "› {d} {s}" ++ reset ++ "   ", .{ i + 1, l }) catch {};
            } else lw.print(dim ++ "  {d} {s}" ++ reset ++ "   ", .{ i + 1, l }) catch {};
        }
        lw.writeAll(dim ++ "enter confirm · esc deny" ++ reset) catch {};
        term.write(tty, lw.buffered());
        var pick: ?usize = null;
        switch (kr.next(-1)) {
            .rune => |r| switch (r) {
                '1', 'y', 'Y' => pick = 0,
                '2', 'a', 'A' => pick = 1,
                '3', 'n', 'N' => pick = 2,
                else => {},
            },
            .left, .up, .shift_tab => sel = (sel + 2) % 3,
            .right, .down, .tab => sel = (sel + 1) % 3,
            .enter => pick = sel,
            .esc, .eof => pick = 2,
            .ctrl_c => {
                pick = 2;
                k.requestCancel();
            },
            else => {},
        }
        if (pick) |p| {
            const done = [3][]const u8{ "\x1b[32m✓ allowed", std.fmt.allocPrint(a, "\x1b[32m✓ always allowed {s}", .{tool}) catch "", "\x1b[31m✗ denied" };
            term.write(tty, std.fmt.allocPrint(a, "\r\x1b[K  {s}" ++ reset ++ "\r\n", .{done[p]}) catch "");
            return answers[p];
        }
    }
}

test "draft layout" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const d = [_]u21{ 'a', 'b', 'c', '\n', 'd', 'e' };
    const lay = layoutDraft(arena.allocator(), &d, 5, 10);
    try std.testing.expectEqual(@as(usize, 2), lay.rows.len);
    try std.testing.expectEqual(@as(usize, 1), lay.crow);
    try std.testing.expectEqual(@as(i32, 1), lay.ccol);
    // "ab" | "c" | "de" | "" : a full last row puts the cursor on the next one
    const wrapped = layoutDraft(arena.allocator(), &d, 6, 2);
    try std.testing.expectEqual(@as(usize, 4), wrapped.rows.len);
    try std.testing.expectEqual(@as(usize, 3), wrapped.crow);
}

test formatDuration {
    var b: [32]u8 = undefined;
    try std.testing.expectEqualStrings("0s", formatDuration(&b, -500, false));
    try std.testing.expectEqualStrings("0s", formatDuration(&b, 999, false));
    try std.testing.expectEqualStrings("1s", formatDuration(&b, 1000, false));
    try std.testing.expectEqualStrings("59s", formatDuration(&b, 59_999, false));
    try std.testing.expectEqualStrings("1m0s", formatDuration(&b, 60_000, false));
    try std.testing.expectEqualStrings("2m5s", formatDuration(&b, 125_400, false));
    try std.testing.expectEqualStrings("59m59s", formatDuration(&b, 3_599_000, false));
    try std.testing.expectEqualStrings("1h0m0s", formatDuration(&b, 3_600_000, false));
    try std.testing.expectEqualStrings("1h2m3s", formatDuration(&b, 3_723_000, false));
    try std.testing.expectEqualStrings("1d2h", formatDuration(&b, 93_600_000, false));

    try std.testing.expectEqualStrings("0.0s", formatDuration(&b, 0, true));
    try std.testing.expectEqualStrings("1.2s", formatDuration(&b, 1_240, true));
    try std.testing.expectEqualStrings("59.9s", formatDuration(&b, 59_940, true));
    try std.testing.expectEqualStrings("1m0s", formatDuration(&b, 59_950, true));
    try std.testing.expectEqualStrings("2m15s", formatDuration(&b, 135_400, true));
    try std.testing.expectEqualStrings("1h2m3s", formatDuration(&b, 3_723_000, true));
}

test "editor history does not touch disk in no-save or :memory: mode" {
    var threaded: Io.Threaded = .init(std.testing.allocator, .{});
    defer threaded.deinit();
    const io = threaded.io();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    const root = try tmp.dir.realPathFileAlloc(io, ".", a);
    const db_path = try util.join(a, &.{ root, "oi.db" });
    const hist_path = try util.join(a, &.{ root, "history" });

    // no_save = true: keeps in-memory history for the session, never creates history file
    {
        var ed: Editor = .{ .gpa = std.testing.allocator, .io = io };
        defer ed.deinit();
        ed.initHistory(a, db_path, true);
        try std.testing.expectEqualStrings("", ed.hist_path);
        ed.historyAdd("ephemeral one");
        ed.historyAdd("ephemeral\ntwo");
        ed.historyAdd("ephemeral\ntwo"); // duplicate suppressed
        try std.testing.expectEqual(@as(usize, 2), ed.history.items.len);
        try std.testing.expectEqualStrings("ephemeral one", ed.history.items[0]);
        try std.testing.expectEqualStrings("ephemeral\ntwo", ed.history.items[1]);
        try std.testing.expect(!util.exists(io, hist_path));
    }

    // :memory: db_path also never touches disk
    {
        var ed: Editor = .{ .gpa = std.testing.allocator, .io = io };
        defer ed.deinit();
        ed.initHistory(a, ":memory:", false);
        try std.testing.expectEqualStrings("", ed.hist_path);
        ed.historyAdd("in memory");
        try std.testing.expectEqual(@as(usize, 1), ed.history.items.len);
        try std.testing.expect(!util.exists(io, hist_path));
    }

    // normal mode writes history to disk and reloads it
    {
        var ed: Editor = .{ .gpa = std.testing.allocator, .io = io };
        defer ed.deinit();
        ed.initHistory(a, db_path, false);
        ed.historyAdd("saved prompt");
        try std.testing.expect(util.exists(io, hist_path));
    }

    // no_save = true with an existing history file: starts fresh and leaves the file untouched
    {
        const before = util.readFile(a, io, hist_path, 4096).?;
        var ed: Editor = .{ .gpa = std.testing.allocator, .io = io };
        defer ed.deinit();
        ed.initHistory(a, db_path, true);
        try std.testing.expectEqual(@as(usize, 0), ed.history.items.len);
        ed.historyAdd("do not persist");
        try std.testing.expectEqual(@as(usize, 1), ed.history.items.len);
        const after = util.readFile(a, io, hist_path, 4096).?;
        try std.testing.expectEqualStrings(before, after);
    }
}

test "menu step skips section headers" {
    const items = [_]repl.Choice{
        .{ .label = "group a", .group = true },
        .{ .label = "a" },
        .{ .label = "group b", .group = true },
        .{ .label = "b" },
    };
    const m: Menu = .{ .items = @constCast(&items) };
    try std.testing.expectEqual(@as(usize, 1), Menu.step(&m, 0, 1));
    try std.testing.expectEqual(@as(usize, 1), Menu.step(&m, 3, 1));
    try std.testing.expectEqual(@as(usize, 3), Menu.step(&m, 1, 1));
    try std.testing.expectEqual(@as(usize, 3), Menu.step(&m, 1, -1));
    try std.testing.expectEqual(@as(usize, 1), Menu.step(&m, 3, -1));
}

test "composer mention ranges follow @tokens" {
    const gpa = std.testing.allocator;
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    var d: std.ArrayList(u21) = .empty;
    defer d.deinit(gpa);
    for ("read @src/main.zig and @\"two words.txt\" but not x@y") |ch| try d.append(gpa, ch);
    const ms = try mentionRanges(a, d.items);
    try std.testing.expectEqual(@as(usize, 2), ms.len);
    try std.testing.expectEqual(@as(usize, 5), ms[0].start);
    try std.testing.expectEqual(@as(usize, 18), ms[0].end);
    try std.testing.expectEqual(@as(usize, 23), ms[1].start);
    try std.testing.expectEqual(@as(usize, 39), ms[1].end);
    const ansi = highlightMentions(a, "see @a.txt now");
    try std.testing.expect(std.mem.find(u8, ansi, "\x1b[36m@a.txt\x1b[39m") != null);
}
