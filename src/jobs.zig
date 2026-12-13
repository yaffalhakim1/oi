//! Durable background job records.
//!
//! A shell started with `bash run_in_background` is written to the store when
//! it starts and closed when its reader finishes. If the process dies first, the
//! next kernel to open the store finds the row, notices the pid is gone, and
//! appends a `<background-result status="interrupted">` notice to the session.
//! The process itself cannot be recovered; the point is that it is never lost
//! silently.
//!
//! A row owned by a pid that is still alive is left alone: a terminal and the
//! daemon share the database, and neither may declare the other's work dead.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Kernel = @import("Kernel.zig");
const platform = @import("platform.zig");
const util = @import("util.zig");
const json = @import("json.zig");

/// Records a running job. `id` is namespaced by the caller, e.g. "shell:sh_3".
pub fn start(k: *Kernel, kind: []const u8, id: []const u8, sid: []const u8, summary: []const u8) void {
    k.store.jobStart(.{
        .id = id,
        .kind = kind,
        .session_id = sid,
        .summary = summary,
        .pid = @intCast(@max(0, platform.pid())),
        .started_ns = util.nowNs(k.io),
    }) catch {};
}

/// Marks a job finished with a short outcome ("exited", "killed", "failed").
pub fn finish(k: *Kernel, id: []const u8, outcome: []const u8) void {
    k.store.jobEnd(id, outcome);
}

/// Reports jobs whose process is gone, then closes their rows.
pub fn recover(k: *Kernel, a: Allocator) void {
    const rows = k.store.jobsRunning(a) catch return;
    const me: u32 = @intCast(@max(0, platform.pid()));
    for (rows) |j| {
        if (j.pid == me) {
            // A row left by this same pid belongs to a crashed earlier run of
            // this process id; there is nothing to wait for.
            k.store.jobEnd(j.id, "interrupted");
            continue;
        }
        if (j.pid != 0 and platform.pidAlive(j.pid)) continue;
        if (j.session_id.len > 0 and (k.store.getSession(a, j.session_id) catch null) != null) {
            var text: std.ArrayList(u8) = .empty;
            defer text.deinit(a);
            text.print(a, "<background-result id=\"{s}\" kind=\"{s}\" status=\"interrupted\">\nThe {s} started by this session did not survive a restart: {s}\n</background-result>", .{
                j.id, j.kind, j.kind, util.firstLine(j.summary, 200),
            }) catch {
                k.store.jobEnd(j.id, "interrupted");
                continue;
            };
            var payload = json.emptyObject();
            payload.object.put(a, "text", .{ .string = text.items }) catch {};
            payload.object.put(a, "source", .{ .string = "jobs" }) catch {};
            _ = k.store.append(a, j.session_id, "context", json.stringify(a, payload) catch "", .{}) catch {};
        }
        k.store.jobEnd(j.id, "interrupted");
    }
}
