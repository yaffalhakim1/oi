//! Named color themes for the terminal UI. A theme remaps the eight base ANSI
//! colors the UI paints with, so no drawing code asks which theme is active:
//! `screen.zig` applies the palette when it writes an SGR run.
//!
//! Built-ins are `auto` (the terminal's own palette), `system` (the same),
//! `dark`, `light` and `mono`. A custom theme is a JSON file named after the
//! theme in `<config>/themes/` or `<cwd>/.oi/themes/`; the project file wins.

const std = @import("std");
const oi = @import("oi");
const util = oi.util;
const json = oi.json;
const Io = std.Io;
const Allocator = std.mem.Allocator;

pub const builtin = [_][]const u8{ "auto", "system", "dark", "light", "mono" };

/// The roles a theme sets, in the order of `index`.
const Role = enum { accent, success, err, warn, steer, muted, text };
const keys = [_][]const u8{ "accent", "success", "error", "warn", "steer", "muted", "text" };
const role_count = keys.len;
const text_role = 6;
/// Style colour values are SGR offsets plus one: cyan is 7, red is 2, bright
/// black is 9 and white is 8. The roles map to those ANSI colours.
const index = [_]u8{ 7, 3, 2, 4, 6, 9, 8 };
comptime {
    if (index.len != role_count) @compileError("a theme role needs one ANSI index");
}

/// Surface roles use values above the 256-color range. `map` turns them into
/// the concrete colours below, so drawing code never hard-codes a dark grey.
pub const role_bar: u32 = 0x101;
pub const role_selection: u32 = 0x102;
pub const role_border: u32 = 0x103;
pub const role_scroll: u32 = 0x104;
pub const role_scroll_active: u32 = 0x105;
pub const role_on_surface: u32 = 0x106;
pub const role_on_color: u32 = 0x107;
const surface_keys = [_][]const u8{ "bar", "selection", "border", "scroll", "scroll_active" };
const surface_count = surface_keys.len;
/// The 256-color values `auto` used before themes learned surfaces.
const surface_fallback = [_]u32{ 236, 237, 241, 244, 250 };

/// Tokyo-night style dark and light palettes. Each set covers every role so a
/// built-in theme never inherits a color from another theme.
const dark = [role_count]u32{ 0x7aa2f7, 0x9ece6a, 0xf7768e, 0xe0af68, 0xbb9af7, 0x8993b5, 0xc0caf5 };
const light = [role_count]u32{ 0x2e5fb0, 0x2f7d32, 0xb3261e, 0x8a5a00, 0x7b3fa0, 0x6b7280, 0x1f2328 };
const dark_surfaces = [surface_count]u32{ 0x1f2335, 0x283457, 0x3b4261, 0x3b4261, 0x7aa2f7 };
const light_surfaces = [surface_count]u32{ 0xe9edf3, 0xd8e2f2, 0xc2c9d4, 0xc2c9d4, 0x2e5fb0 };

pub const Status = enum { ok, unknown };

pub var mono: bool = false;
pub var active: []const u8 = "auto";

var palette: [16]u32 = identity();
var surfaces: [surface_count]u32 = surface_fallback;
var default_fg: u32 = 0;
/// Text drawn on an explicit surface (header bar, selected row, ask badge).
var on_surface: u32 = 8;
/// Text drawn on a bright role badge (auto, yolo, read-only).
var on_color: u32 = 17;

fn identity() [16]u32 {
    var p: [16]u32 = undefined;
    for (&p, 1..) |*v, i| v.* = @intCast(i);
    return p;
}

fn reset() void {
    palette = identity();
    surfaces = surface_fallback;
    default_fg = 0;
    on_surface = 8;
    on_color = 17;
    mono = false;
    active = "auto";
}

fn rgb(v: u32) u32 {
    return 1 << 24 | v;
}

/// The color a stored ANSI index or surface role paints as. Values outside
/// 1..16 (24-bit colors and default) pass through.
pub fn map(v: u32) u32 {
    if (v >= 1 and v <= 16) return palette[v - 1];
    return switch (v) {
        role_bar => surfaces[0],
        role_selection => surfaces[1],
        role_border => surfaces[2],
        role_scroll => surfaces[3],
        role_scroll_active => surfaces[4],
        role_on_surface => on_surface,
        role_on_color => on_color,
        else => v,
    };
}

/// The foreground a cell with no explicit color paints as. Built-in and custom
/// themes set it from their `text` role; `auto` keeps the terminal default.
pub fn defaultFg() u32 {
    return default_fg;
}

/// Applies a theme by name. A name that is neither built in nor a readable
/// file leaves `auto` active and answers `.unknown`.
pub fn select(a: Allocator, io: Io, env: *const std.process.Environ.Map, cwd: []const u8, name: []const u8) Status {
    reset();
    if (name.len == 0 or std.mem.eql(u8, name, "auto") or std.mem.eql(u8, name, "system")) return .ok;
    if (std.mem.eql(u8, name, "mono")) {
        mono = true;
        active = "mono";
        return .ok;
    }
    if (std.mem.eql(u8, name, "dark")) return applyBuiltin(name, &dark, &dark_surfaces);
    if (std.mem.eql(u8, name, "light")) return applyBuiltin(name, &light, &light_surfaces);

    const cfg_home = util.configHome(a, env) catch return .unknown;
    var found = false;
    // The global file first, so a project theme overrides only the roles it sets.
    for ([_][]const u8{ cfg_home, util.join(a, &.{ cwd, ".oi" }) catch return .unknown }) |root| {
        const dir = util.join(a, &.{ root, "themes" }) catch return .unknown;
        if (loadFile(a, io, dir, name)) found = true;
    }
    if (!found) return .unknown;
    active = name;
    return .ok;
}

fn applyBuiltin(name: []const u8, colors: *const [role_count]u32, surface_colors: *const [surface_count]u32) Status {
    for (colors, 0..) |color, i| palette[index[i] - 1] = rgb(color);
    for (surface_colors, 0..) |color, i| surfaces[i] = rgb(color);
    default_fg = rgb(colors[text_role]);
    on_surface = default_fg;
    on_color = rgb(if (std.mem.eql(u8, name, "light")) 0xf4f6fb else 0x1f2335);
    active = name;
    return .ok;
}

fn loadFile(a: Allocator, io: Io, dir: []const u8, name: []const u8) bool {
    const file = std.fmt.allocPrint(a, "{s}.json", .{name}) catch return false;
    const path = util.join(a, &.{ dir, file }) catch return false;
    const text = util.readFile(a, io, path, 64 * 1024) orelse return false;
    const root = json.parseOrNull(a, text) orelse return false;
    const colors = json.get(root, "colors") orelse root;
    for (keys, index, 0..) |role_key, ansi, role_index| {
        const raw = json.str(colors, role_key);
        if (raw.len == 0) continue;
        const color = parseHex(raw) orelse continue;
        palette[ansi - 1] = rgb(color);
        if (role_index == text_role) default_fg = rgb(color);
    }
    var surface_set: [surface_count]bool = @splat(false);
    for (surface_keys, 0..) |key, i| {
        const raw = json.str(colors, key);
        if (raw.len == 0) continue;
        const color = parseHex(raw) orelse continue;
        surfaces[i] = rgb(color);
        surface_set[i] = true;
    }
    // A file that sets the text color but no surfaces gets the matching dark or
    // light surface set from the text brightness.
    if (default_fg != 0) {
        const use_light = luminance(default_fg) < 0.5;
        for (&surfaces, 0..) |*s, i| {
            if (surface_set[i]) continue;
            const preset = if (use_light) &light_surfaces else &dark_surfaces;
            s.* = rgb(preset[i]);
        }
        on_surface = default_fg;
        on_color = rgb(if (use_light) 0xf4f6fb else 0x1f2335);
    }
    return true;
}

fn luminance(color: u32) f32 {
    const r = @as(f32, @floatFromInt((color >> 16) & 255)) / 255.0;
    const g = @as(f32, @floatFromInt((color >> 8) & 255)) / 255.0;
    const b = @as(f32, @floatFromInt(color & 255)) / 255.0;
    return 0.2126 * r + 0.7152 * g + 0.0722 * b;
}

/// `#rrggbb` or `rrggbb`.
pub fn parseHex(s: []const u8) ?u32 {
    const t = std.mem.trim(u8, s, " ");
    const h = if (t.len > 0 and t[0] == '#') t[1..] else t;
    if (h.len != 6) return null;
    return std.fmt.parseInt(u32, h, 16) catch null;
}

/// Every selectable name: the built-ins, then `.json` files from the global and
/// the project theme folders.
pub fn names(a: Allocator, io: Io, env: *const std.process.Environ.Map, cwd: []const u8) Allocator.Error![][]const u8 {
    var out: std.ArrayList([]const u8) = .empty;
    for (builtin) |b| try out.append(a, b);
    const cfg_home = util.configHome(a, env) catch return out.items;
    for ([_][]const u8{ cfg_home, try util.join(a, &.{ cwd, ".oi" }) }) |root| {
        const dir = try util.join(a, &.{ root, "themes" });
        var d = Io.Dir.cwd().openDir(io, dir, .{ .iterate = true }) catch continue;
        defer d.close(io);
        var it = d.iterate();
        while (it.next(io) catch null) |e| {
            if (e.kind == .directory) continue;
            if (!std.mem.endsWith(u8, e.name, ".json")) continue;
            const name = e.name[0 .. e.name.len - 5];
            if (name.len == 0) continue;
            var seen = false;
            for (out.items) |have| {
                if (std.mem.eql(u8, have, name)) seen = true;
            }
            if (!seen) try out.append(a, try a.dupe(u8, name));
        }
    }
    return out.items;
}

test "a hex color accepts both spellings" {
    try std.testing.expectEqual(@as(?u32, 0x7aa2f7), parseHex("#7aa2f7"));
    try std.testing.expectEqual(@as(?u32, 0x7aa2f7), parseHex("7aa2f7"));
    try std.testing.expectEqual(@as(?u32, null), parseHex("#7aa2"));
    try std.testing.expectEqual(@as(?u32, null), parseHex("nope"));
}

test "auto maps every color to itself" {
    reset();
    try std.testing.expectEqual(@as(u32, 6), map(6));
    try std.testing.expectEqual(@as(u32, 1 << 24 | 0x123456), map(1 << 24 | 0x123456));
    try std.testing.expectEqual(@as(u32, 236), map(role_bar));
    try std.testing.expectEqual(@as(u32, 0), defaultFg());
}

test "the dark theme recolors the accent and keeps mono off" {
    reset();
    _ = applyBuiltin("dark", &dark, &dark_surfaces);
    // Style values: cyan 7, red 2, green 3, bright black 9.
    try std.testing.expectEqual(rgb(0x7aa2f7), map(7));
    try std.testing.expectEqual(rgb(0xf7768e), map(2));
    try std.testing.expectEqual(rgb(0x9ece6a), map(3));
    try std.testing.expectEqual(rgb(0x8993b5), map(9));
    try std.testing.expectEqual(rgb(0xc0caf5), defaultFg());
    try std.testing.expectEqual(rgb(0x1f2335), map(role_bar));
    try std.testing.expectEqual(rgb(0xc0caf5), map(role_on_surface));
    try std.testing.expectEqual(rgb(0x1f2335), map(role_on_color));
    try std.testing.expect(!mono);
}

test "a theme file overrides only the roles it sets" {
    const gpa = std.testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var threaded: Io.Threaded = .init(gpa, .{});
    defer threaded.deinit();
    const io = threaded.io();
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const root = try tmp.dir.realPathFileAlloc(io, ".", a);
    var env: std.process.Environ.Map = .init(gpa);
    defer env.deinit();
    try env.put("XDG_CONFIG_HOME", root);
    const path = try util.join(a, &.{ root, "oi", "themes", "mine.json" });
    try util.writeFile(io, path, "{\"colors\":{\"accent\":\"#112233\",\"text\":\"#1f2328\"}}");
    try std.testing.expectEqual(Status.ok, select(a, io, &env, root, "mine"));
    try std.testing.expectEqual(rgb(0x112233), map(7));
    try std.testing.expectEqual(rgb(0x1f2328), defaultFg());
    // A role the file leaves out keeps the terminal color.
    try std.testing.expectEqual(@as(u32, 2), map(2));
    // Dark text picks the light surfaces when the file sets no surface role.
    try std.testing.expectEqual(rgb(0xe9edf3), map(role_bar));
}
