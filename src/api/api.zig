//! Modules behind the versioned HTTP API (`/v1`).
//!
//! Rules for everything in this folder (see docs/api-internals.md):
//! standard library imports only, except `json.zig` for escaping; no kernel
//! imports; each module owns its tests.

pub const messages = @import("messages.zig");
pub const auth = @import("auth.zig");
pub const fs = @import("fs.zig");
pub const vcs = @import("vcs.zig");
pub const daemon = @import("daemon.zig");
pub const shell = @import("shell.zig");
pub const worktree = @import("worktree.zig");
pub const tokens = @import("tokens.zig");

test {
    _ = @import("messages.zig");
    _ = @import("auth.zig");
    _ = @import("fs.zig");
    _ = @import("vcs.zig");
    _ = @import("daemon.zig");
    _ = @import("shell.zig");
    _ = @import("worktree.zig");
    _ = @import("tokens.zig");
}
