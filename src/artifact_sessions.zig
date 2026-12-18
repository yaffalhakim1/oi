//! Root-session lookup for artifacts. Child sessions collapse to the root so
//! artifact lists and permission scope follow the spawn tree.

const std = @import("std");
const Allocator = std.mem.Allocator;
const sqlite = @import("sqlite.zig");

pub const Error = error{ NotFound, Sqlite, OutOfMemory };

// ---- sessions -----------------------------------------------------------------

/// The root session of `sid` (follows parent_session up the spawn chain).
pub fn root(db: sqlite.Db, a: Allocator, sid: []const u8) Error![]const u8 {
    if (sid.len == 0) return error.NotFound;
    var cur = try a.dupe(u8, sid);
    var depth: usize = 0;
    while (depth < 32) : (depth += 1) {
        var st = try db.prepare("SELECT parent_session FROM sessions WHERE id = ?", .{cur});
        defer st.deinit();
        if (!try st.step()) return error.NotFound;
        const parent = st.text(0);
        if (parent.len == 0) return cur;
        cur = try a.dupe(u8, parent);
    }
    return cur;
}

