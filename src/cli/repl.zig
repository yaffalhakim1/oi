//! The interactive session shared by the line mode and the full-screen UI:
//! the slash-command registry with its argument pickers, fuzzy matching,
//! and running a command against the kernel.

const std = @import("std");
const builtin = @import("builtin");
const oi = @import("oi");
const commands = @import("commands.zig");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const Kernel = oi.Kernel;
const util = oi.util;
const json = oi.json;
const checkpoint = oi.checkpoint;
const qr = @import("qr.zig");
const worktree_cmd = @import("worktree_cmd.zig");
const session_cmd = @import("session_cmd.zig");
const vcs_cmd = @import("vcs_cmd.zig");
const project_cmd = @import("project_cmd.zig");
const daemon_cmd = @import("daemon_cmd.zig");
const theme = @import("theme.zig");
const PermissionMode = oi.config.PermissionMode;

/// The kernel whose turn Ctrl+C cancels, and whether one is running (read
/// by the signal handler).
pub var kernel: ?*Kernel = null;
pub var busy: std.atomic.Value(bool) = .init(false);

/// SIGINT: cancels a running turn; false means the process should exit.
pub fn sigintCancels() bool {
    if (kernel) |k| if (busy.load(.seq_cst)) {
        k.requestCancel();
        return true;
    };
    return false;
}

pub const Choice = struct {
    label: []const u8,
    desc: []const u8 = "",
    current: bool = false,
    /// A section header: drawn as a heading and skipped by the keyboard.
    group: bool = false,
};

pub const ChoicesFn = *const fn (s: *Session, a: Allocator, query: []const u8) Allocator.Error![]Choice;

pub const Command = struct {
    name: []const u8,
    aliases: []const []const u8 = &.{},
    args: []const u8 = "",
    desc: []const u8,
    /// Header of the argument picker.
    noun: []const u8 = "",
    /// Argument picker entries. `query` is what follows the command, so
    /// sources that are large by default (the model catalog) can widen with it.
    choices: ?ChoicesFn = null,
};

pub const list = [_]Command{
    .{ .name = "help", .desc = "Show commands and keyboard shortcuts" },
    .{ .name = "editor", .args = "[text]", .desc = "Open the draft in $VISUAL or $EDITOR" },
    .{ .name = "new", .aliases = &.{"clear"}, .desc = "Start a fresh session" },
    .{ .name = "resume", .args = "[session]", .desc = "Resume a session from this directory", .noun = "Sessions", .choices = sessionChoices },
    .{ .name = "sessions", .args = "[id|query]", .desc = "List recent sessions from every directory, or switch to one", .noun = "Sessions", .choices = sessionAllChoices },
    .{ .name = "provider", .args = "[provider]", .desc = "Choose a provider and connect it with an API key", .noun = "Providers", .choices = providerChoices },
    .{ .name = "login", .args = "[codex|grok]", .desc = "Sign in with a ChatGPT or SuperGrok subscription", .noun = "Subscriptions", .choices = loginChoices },
    .{ .name = "logout", .args = "[provider]", .desc = "Sign out of a subscription, or remove a provider's stored key", .noun = "Sign-ins and stored keys", .choices = logoutChoices },
    .{ .name = "usage", .args = "[codex]", .desc = "Show your subscription's usage limits" },
    .{ .name = "model", .args = "[provider/model]", .desc = "Choose a model, or pass provider/model", .noun = "Models", .choices = modelChoices },
    .{ .name = "theme", .args = "[name]", .desc = "Choose a color theme; theme files in <config>/themes add names", .noun = "Themes", .choices = themeChoices },
    .{ .name = "effort", .args = "[level]", .desc = "Set the reasoning effort for the current model", .noun = "Effort levels", .choices = effortChoices },
    .{ .name = "fast", .args = "[on|off]", .desc = "Toggle fast mode: faster output at premium pricing, where the model has it" },
    .{ .name = "mode", .args = "[ask|auto|yolo|read-only]", .desc = "Set the permission mode", .noun = "Permission modes", .choices = modeChoices },
    .{ .name = "agent", .args = "[name]", .desc = "Run prompts as an agent profile: its role, tools and limits (default: the root agent)", .noun = "Agent profiles", .choices = agentChoices },
    .{ .name = "rules", .args = "[list | add|remove <allow|ask|deny> <rule> [--project <dir>]]", .desc = "Show saved permission rules, or edit one (the HTTP API edits the same files)" },
    .{ .name = "status", .aliases = &.{"session"}, .desc = "Show the session, model, permissions and sandbox" },
    .{ .name = "pair", .desc = "Print a browser link and QR code for the web UI" },
    .{ .name = "tree", .desc = "Show this session's event tree" },
    .{ .name = "btw", .args = "<question>", .desc = "Ask a side question about the conversation, without adding it to the session" },
    .{ .name = "rewind", .args = "<event>", .desc = "Move the head back; the next message branches from there", .noun = "Events", .choices = eventChoices },
    .{ .name = "undo", .args = "[--force]", .desc = "Take back the last message and the work after it, and put it back in the composer" },
    .{ .name = "fork", .args = "[title]", .desc = "Copy this session up to its head into a new one, and switch to it" },
    .{ .name = "rename", .args = "<title>", .desc = "Rename the current session" },
    .{ .name = "archive", .args = "[session]", .desc = "Archive a session (default: the current one)" },
    .{ .name = "unarchive", .args = "<session>", .desc = "Unarchive a session" },
    .{ .name = "delete", .args = "[session] [--yes]", .desc = "Delete a session and its sub-agent sessions" },
    .{ .name = "move", .args = "<dir>", .desc = "Repoint this session and its children to another directory", .noun = "Directories", .choices = dirChoices },
    .{ .name = "worktree", .args = "[path]", .desc = "Open a worktree's newest session, or add and remove one", .noun = "Worktrees", .choices = worktreeChoices },
    .{ .name = "git", .aliases = &.{"vcs"}, .args = "[status | diff | branches | init]", .desc = "Show git status, diff and branches, or create a repository" },
    .{ .name = "project", .args = "[list | add <dir> | remove <dir>]", .desc = "List projects, or add and remove one" },
    .{ .name = "checkpoint", .args = "export [file] | import <file>", .desc = "Export this session as a checkpoint, or import one" },
    .{ .name = "tokens", .args = "[revoke <id>]", .desc = "List paired devices, or revoke one" },
    .{ .name = "tools", .desc = "List the tools the model can see right now" },
    .{ .name = "plugins", .desc = "List loaded plugins" },
    .{ .name = "agents", .args = "[stop <id|all>]", .desc = "List sub-agent types and this session's sub-agents, or stop running ones" },
    .{ .name = "family", .desc = "Show this session and every sub-agent session below it" },
    .{ .name = "reload", .desc = "Hot-reload plugins, agent profiles, commands and skills" },
    .{ .name = "shells", .args = "[run <command> | output <id> | kill <id>]", .desc = "List local and daemon shells, or run, read and stop one" },
    .{ .name = "skills", .desc = "List installed skills (run one with /<name>)" },
    .{ .name = "exit", .aliases = &.{"quit"}, .desc = "Exit oi" },
};

pub fn find(name: []const u8) ?*const Command {
    for (&list) |*c| {
        if (std.mem.eql(u8, c.name, name)) return c;
        for (c.aliases) |a| if (std.mem.eql(u8, a, name)) return c;
    }
    return null;
}

/// A slash command the kernel expands (custom commands, skills, /compact,
/// MCP prompts): sent to the agent as a prompt.
pub fn isKernelCommand(k: *Kernel, line: []const u8) bool {
    const sp = oi.commands.split(line);
    if (sp.name.len == 0) return false;
    return oi.commands.isBuiltin(sp.name) or k.commands.find(sp.name) != null or
        k.skills.find(sp.name) != null or (std.mem.startsWith(u8, sp.name, "mcp__") and k.ext != null);
}

pub fn is(c: ?*const Command, name: []const u8) bool {
    return if (c) |cc| std.mem.eql(u8, cc.name, name) else false;
}

pub const help_keys =
    \\
    \\  enter              send · alt+enter, ctrl+j, or \ then enter for a newline
    \\  /                  command menu: type to filter, ↑↓ move, tab complete, enter run
    \\  ↑ ↓                move between lines, then through earlier prompts
    \\  pgup pgdn, wheel   scroll the conversation          ctrl+o   open every block
    \\  ctrl+t             open or close the newest thinking block or tool call
    \\  shift+tab          cycle the permission mode: ask → auto → read-only
    \\  ctrl+c             clear the draft · cancel a running turn · twice to exit
    \\  esc esc            clear the draft, or cancel a running turn
    \\  ctrl+d             exit             ctrl+l   redraw             ctrl+z   suspend
    \\  ctrl+p             command menu          ctrl+x <key>   editor, undo, model, agent
    \\                     (change the leader keys in config.json "keys")
    \\  ! command          run it in the shell; ctrl+c cancels, esc leaves
    \\  during a turn      enter steers · ctrl+enter queues · slash waits
;

fn effortDesc(level: []const u8) []const u8 {
    const descs = [_]struct { []const u8, []const u8 }{
        .{ "none", "No reasoning" },           .{ "minimal", "Barely any reasoning" },
        .{ "low", "Fast, light reasoning" },   .{ "medium", "Balanced" },
        .{ "high", "Thorough (oi default)" },  .{ "xhigh", "More thorough, slower" },
        .{ "max", "Most reasoning, slowest" },
    };
    for (descs) |d| if (std.mem.eql(u8, d[0], level)) return d[1];
    return "";
}

/// `~/...` for paths under the home directory.
pub fn homePath(a: Allocator, env: *const std.process.Environ.Map, p: []const u8) []const u8 {
    const home = util.homeDir(env);
    if (home.len > 0 and std.mem.startsWith(u8, p, home)) return std.fmt.allocPrint(a, "~{s}", .{p[home.len..]}) catch p;
    return p;
}

// ---- the session ----------------------------------------------------------------------

/// State the commands share across a session.
pub const Session = struct {
    k: *Kernel,
    /// The current session ("" = created by the first message); kernel arena.
    sid: []const u8 = "",
    /// Agent profile the next prompts run as ("" = the root agent).
    agent: []const u8 = "",
    /// Set by /provider when a key must be entered.
    need_key: []const u8 = "",
    /// Set by a command to open the composer with this draft, e.g. /provider
    /// leaves "/model <provider>/" so the model picker shows that provider.
    next_draft: []const u8 = "",
    /// True while the full-screen UI runs. The UI turns a chosen provider
    /// into a second picker; line mode lists the model names to type.
    tui: bool = false,
    keyed: []const []const u8 = &.{},
    keyed_arena: ?std.heap.ArenaAllocator = null,
    keyed_at: i64 = 0,
    /// MCP prompts as menu entries (label = command name, `current` = takes
    /// arguments); kernel arena. Listed on demand.
    mcp_commands: []Choice = &.{},
    mcp_state: enum { idle, fetching, done } = .idle,
    /// A /login waiting for the browser.
    login_pending: ?*oi.subscription.Pending = null,
    /// The /worktree picker's rows: the UI rebuilds its menu on every key
    /// press, and each first read costs a git pass.
    worktree_cache: ?worktree_cmd.Cache = null,

    /// Lists MCP prompts for the command menu (asynchronously).
    pub fn fetchMcpCommands(s: *Session) void {
        const e = s.k.ext orelse {
            s.mcp_state = .done;
            return;
        };
        s.mcp_state = .fetching;
        e.vtable.list_commands(e.ptr, .{ .cwd = s.k.cfg.cwd }, .init(s, struct {
            fn done(ss: *Session, k: *Kernel, r: Kernel.Result) void {
                ss.mcp_state = .done;
                const a = k.arena.allocator();
                const v = json.parseOrNull(a, r.text) orelse return;
                var out: std.ArrayList(Choice) = .empty;
                for (json.arr(v, "commands")) |c| {
                    const hint = json.str(c, "argument_hint");
                    const desc = if (hint.len > 0) std.fmt.allocPrint(a, "mcp · {s}  {s}", .{ util.firstLine(json.str(c, "description"), 100), hint }) catch "" else std.fmt.allocPrint(a, "mcp · {s}", .{util.firstLine(json.str(c, "description"), 100)}) catch "";
                    out.append(a, .{ .label = a.dupe(u8, json.str(c, "name")) catch continue, .desc = desc, .current = hint.len > 0 }) catch {};
                }
                ss.mcp_commands = out.items;
            }
        }.done));
    }

    pub fn deinit(s: *Session) void {
        if (s.keyed_arena) |*ar| ar.deinit();
        if (s.worktree_cache) |*c| c.deinit();
    }

    fn keep(s: *Session, v: []const u8) []const u8 {
        return s.k.arena.allocator().dupe(u8, v) catch v;
    }

    /// Makes `info` the current session and adopts its stored selection, so a
    /// resumed conversation continues with the model, effort, fast mode and
    /// agent that later prompts on the session use.
    fn switchTo(s: *Session, a: Allocator, info: oi.Store.SessionInfo) !void {
        s.setSid(info.id);
        const k = s.k;
        if (k.mock == null) {
            const last = if (info.model.len > 0) info.model else k.sessionLastModel(a, info.id);
            if (last.len > 0 and !std.mem.eql(u8, last, k.cfg.model)) {
                var d: Kernel.Diagnostic = .{};
                k.setModel(last, &d) catch {};
            }
        }
        if (info.effort.len > 0) {
            for (oi.config.effort_levels) |l| {
                if (std.mem.eql(u8, l, info.effort)) {
                    k.cfg.effort = s.keep(info.effort);
                    break;
                }
            }
        }
        if (info.fast) |f| k.cfg.fast = f;
        s.agent = if (info.agent_sel.len > 0 and k.agents.find(info.agent_sel) != null) s.keep(info.agent_sel) else "";
    }

    /// Saves the current selection on the session row, so other clients see
    /// the same model, effort, fast mode and agent choice.
    pub fn persistSelection(s: *Session) void {
        if (s.sid.len == 0) return;
        const k = s.k;
        _ = k.store.setSessionModel(s.sid, k.cfg.model);
        _ = k.store.setSessionEffort(s.sid, k.cfg.effort, k.cfg.fast);
        _ = k.store.setSessionAgent(s.sid, s.agent);
    }

    pub fn setAgent(s: *Session, name: []const u8) void {
        s.agent = s.keep(name);
    }

    /// The profile the next prompts run as, if one is chosen.
    pub fn agentProfile(s: *Session, k: *Kernel) ?*const oi.subagent.Profile {
        if (s.agent.len == 0) return null;
        return k.agents.find(s.agent);
    }

    pub fn setSid(s: *Session, sid: []const u8) void {
        s.sid = s.keep(sid);
    }

    /// Keychain accounts, refreshed at most every 10 s: menus rebuild per key press.
    pub fn keychainCached(s: *Session) []const []const u8 {
        const now = util.monoMs(s.k.io);
        if (s.keyed_at == 0 or now - s.keyed_at > 10_000) {
            if (s.keyed_arena) |*ar| ar.deinit();
            s.keyed_arena = .init(s.k.gpa);
            s.keyed = oi.secrets.keychainAccounts(s.keyed_arena.?.allocator(), s.k.io);
            s.keyed_at = now;
        }
        return s.keyed;
    }

    pub fn keychainInvalidate(s: *Session) void {
        s.keyed_at = 0;
    }

    pub fn takeNeedKey(s: *Session) []const u8 {
        defer s.need_key = "";
        return s.need_key;
    }

    pub fn takeNextDraft(s: *Session) []const u8 {
        defer s.next_draft = "";
        return s.next_draft;
    }

    /// Writes a setting the user just chose to their config so later runs
    /// start with it, and returns a note for the confirmation line.
    pub fn saveSetting(s: *Session, a: Allocator, key: []const u8, value: []const u8) []const u8 {
        const k = s.k;
        const path = oi.config.set(a, k.io, k.env, k.cfg.cwd, key, value) catch |e| {
            return std.fmt.allocPrint(a, " · not saved: {s}", .{switch (e) {
                error.NotAnObject => "the config file is not a JSON object",
                error.WriteFailed => "cannot write the config file",
                error.OutOfMemory => "out of memory",
            }}) catch "";
        };
        return std.fmt.allocPrint(a, " · saved to {s}", .{homePath(a, k.env, path)}) catch "";
    }

    /// Runs a slash command, writing its output to `w`. Returns true when
    /// the session should exit.
    pub fn run(s: *Session, a: Allocator, w: *Io.Writer, line: []const u8) bool {
        return s.runInner(a, w, line) catch false;
    }

    /// `/pair`: a browser link to the running daemon, with the QR code
    /// a phone can scan. Talks to the daemon this machine recorded; it never
    /// starts one, because a turn is not the place to spawn a service.
    fn pair(s: *Session, a: Allocator, w: *Io.Writer) !void {
        const k = s.k;
        const daemon = oi.api.daemon;
        const info = daemon.read(a, k.io, k.cfg.data_dir) orelse {
            try w.writeAll("web UI: no daemon is running. Start one with `oi service start`, then run /pair again.\n");
            return;
        };
        if (!daemon.alive(k.io, info.port) or !daemon.ours(a, k.io, info)) {
            try w.writeAll("web UI: the daemon record is stale or another oi daemon holds the port. Start one with `oi service start`, then run /pair again.\n");
            return;
        }
        const res = daemon.request(a, k.io, info.port, "POST", "/v1/pair", info.token, "") orelse {
            try w.print("web UI: the daemon is not answering on port {d}\n", .{info.port});
            return;
        };
        if (res.status == 401) {
            try w.print("web UI: the daemon on port {d} refused the token in serve.json; another oi daemon holds the port\n", .{info.port});
            return;
        }
        if (res.status != 200) {
            try w.print("web UI: pairing failed with HTTP {d}\n", .{res.status});
            return;
        }
        const v = json.parseOrNull(a, res.body) orelse {
            try w.writeAll("web UI: unexpected reply from the daemon\n");
            return;
        };
        const links = pairLinks(a, v);
        if (links.len > 0) return pairPrintLinks(a, w, v, links);
        return pairPrintLegacy(s, a, w, v, info.port, info.token);
    }

    /// `/undo`: drop the newest user message and the work after it, then put its
    /// text back in the composer. The head moves to that message's parent, so
    /// the next prompt branches from before it.
    fn undo(s: *Session, a: Allocator, w: *Io.Writer, force: bool) !void {
        const k = s.k;
        if (s.sid.len == 0) {
            try w.writeAll("nothing to undo: this session has no messages\n");
            return;
        }
        const ev = (k.store.lastEventOfKind(a, s.sid, "user") catch null) orelse {
            try w.writeAll("nothing to undo\n");
            return;
        };
        // A first message has no parent: "" means the session's start, which
        // rewinds the files along the whole path and clears the transcript.
        const doc = json.parseOrNull(a, ev.payload) orelse json.emptyObject();
        const text = json.str(doc, "text");
        const res = oi.rewind.rewind(k, a, s.sid, ev.parent_id, .{ .force = force }) catch |e| {
            try w.print("cannot undo: {s}\n", .{@errorName(e)});
            return;
        };
        if (res.summary.len > 0) try w.print("{s}\n", .{res.summary});
        if (res.outcome.conflicts.len > 0) {
            try w.writeAll("files you changed by hand were left alone; /undo --force drops them too\n");
        }
        s.next_draft = k.arena.allocator().dupe(u8, text) catch "";
        try w.print("undid {s}. The prompt is back in the composer.\n", .{checkpoint.shortId(ev.id)});
    }

    /// `/worktree`: no argument lists the checkouts here, a path opens the
    /// newest session that ran in one, and add or remove pass through to the
    /// CLI's own code.
    fn worktree(s: *Session, a: Allocator, w: *Io.Writer, rest: []const u8) !void {
        const k = s.k;
        var parts: std.ArrayList([]const u8) = .empty;
        var it = std.mem.tokenizeAny(u8, rest, " \t\r\n");
        while (it.next()) |word| try parts.append(a, word);
        const verb = if (parts.items.len > 0) parts.items[0] else "";
        if (rest.len == 0 or std.mem.eql(u8, verb, "list") or std.mem.eql(u8, verb, "ls")) {
            return worktree_cmd.listCmd(k, a, w);
        }
        if (std.mem.eql(u8, verb, "add")) {
            defer s.invalidateWorktrees();
            return worktree_cmd.addCmd(k, a, w, parts.items[1..]);
        }
        if (std.mem.eql(u8, verb, "remove") or std.mem.eql(u8, verb, "rm")) {
            defer s.invalidateWorktrees();
            return worktree_cmd.removeCmd(k, a, w, parts.items[1..]);
        }
        if (std.mem.eql(u8, verb, "help") or std.mem.eql(u8, verb, "--help") or std.mem.eql(u8, verb, "-h")) {
            return w.writeAll(worktree_cmd.usage);
        }
        try s.openWorktree(a, w, rest);
    }

    /// Picking a checkout resumes the newest session that ran there. The
    /// session keeps its own folder for tools, writes and the transcript, so
    /// /move, which relabels one conversation, would tell the wrong story.
    fn openWorktree(s: *Session, a: Allocator, w: *Io.Writer, raw: []const u8) !void {
        const k = s.k;
        if (k.scopeOf(s.sid) != null) {
            try w.writeAll("the session is busy; wait for the turn to end\n");
            return;
        }
        const dir = absDir(a, k.env, raw) catch {
            try w.writeAll("the directory must be absolute (or start with ~)\n");
            return;
        };
        var d = Io.Dir.cwd().openDir(k.io, dir, .{}) catch {
            try w.print("not a directory: {s}\n", .{try worktree_cmd.tildePath(a, k.env, dir)});
            return;
        };
        d.close(k.io);
        const pick = worktree_cmd.latest(k, a, dir) orelse {
            try w.print("no session has run in {s}; run oi in it to start one\n", .{try worktree_cmd.tildePath(a, k.env, dir)});
            return;
        };
        try switchTo(s, a, pick.info);
        try w.print("resumed {s} · {d} events · {s} · {s}\n", .{
            pick.info.id,
            pick.info.n_events,
            util.firstLine(pick.info.title, 60),
            try worktree_cmd.tildePath(a, k.env, pick.info.cwd),
        });
    }

    fn invalidateWorktrees(s: *Session) void {
        if (s.worktree_cache) |*c| c.invalidate();
    }

    fn runInner(s: *Session, a: Allocator, w: *Io.Writer, line: []const u8) !bool {
        const k = s.k;
        const eql = std.mem.eql;
        var words = std.mem.tokenizeAny(u8, line, " \t\r\n");
        const first = words.next() orelse return false;
        const cmd = find(first[1..]) orelse {
            try w.print("unknown command {s} (/help lists them)\n", .{first});
            return false;
        };
        const arg = words.next() orelse "";
        const name = cmd.name;
        if (eql(u8, name, "exit")) return true;
        if (eql(u8, name, "help")) {
            try w.writeAll("\x1b[1mcommands\x1b[0m\n");
            for (list) |c| {
                const n = try std.fmt.allocPrint(a, "/{s} {s}", .{ c.name, c.args });
                try w.print("  \x1b[36m{s: <28}\x1b[0m {s}\n", .{ n, c.desc });
            }
            try w.writeAll("\x1b[1magent commands\x1b[0m\n");
            for (oi.commands.builtin) |c| {
                const n = try std.fmt.allocPrint(a, "/{s} {s}", .{ c.name, c.args });
                try w.print("  \x1b[36m{s: <28}\x1b[0m {s}\n", .{ n, c.description });
            }
            for (k.commands.list.items) |c| {
                const n = try std.fmt.allocPrint(a, "/{s} {s}", .{ c.name, c.argument_hint });
                try w.print("  \x1b[36m{s: <28}\x1b[0m {s}\n", .{ n, util.firstLine(c.description, 100) });
            }
            for (k.skills.list.items) |sk| {
                const n = try std.fmt.allocPrint(a, "/{s} [task]", .{sk.name});
                try w.print("  \x1b[36m{s: <28}\x1b[0m skill: {s}\n", .{ n, util.firstLine(sk.description, 90) });
            }
            try w.writeAll("  \x1b[2m@path attaches a file (@path:10-20 a range); ctrl+v pastes an image\x1b[0m\n");
            try w.print("\x1b[1mkeys\x1b[0m\x1b[2m{s}\x1b[0m\n", .{help_keys});
        } else if (eql(u8, name, "editor")) {
            try w.writeAll("in the full-screen UI, ctrl+x e opens the draft in the editor\n");
        } else if (eql(u8, name, "shells")) {
            const rest = util.trimSpace(line[first.len..]);
            if (std.mem.startsWith(u8, rest, "run ")) {
                try daemon_cmd.shellRun(k, a, w, util.trimSpace(rest[4..]));
                return false;
            }
            if (std.mem.startsWith(u8, rest, "output ")) {
                try daemon_cmd.shellOutput(k, a, w, util.trimSpace(rest[7..]));
                return false;
            }
            if (std.mem.startsWith(u8, rest, "kill")) {
                const id = util.trimSpace(rest[4..]);
                if (k.shells.find(id) == null and try daemon_cmd.shellKill(k, a, w, id)) return false;
                const v = try json.object(a, .{ .id = id });
                const out = oi.shells.kill(k, a, "", v);
                try w.print("{s}\n", .{out.content});
                return false;
            }
            const list_text = oi.shells.describe(k, a);
            const dtext = daemon_cmd.shellListText(k, a);
            if (list_text.len > 0) try w.writeAll(list_text);
            if (dtext) |text| try w.writeAll(text);
            if (list_text.len == 0 and dtext == null) try w.writeAll("no background shells\n");
        } else if (eql(u8, name, "skills")) {
            if (k.skills.list.items.len == 0) {
                try w.writeAll("no skills installed (add folders with a SKILL.md to .oi/skills or ~/.config/oi/skills)\n");
                return false;
            }
            for (k.skills.list.items) |sk| try w.print("  \x1b[36m{s}\x1b[0m  {s}\n  \x1b[2m{s}\x1b[0m\n", .{ sk.name, util.firstLine(sk.description, 120), sk.path });
        } else if (eql(u8, name, "tree")) {
            if (s.sid.len == 0) {
                try w.writeAll("no session yet\n");
                return false;
            }
            checkpoint.renderTree(k, a, s.sid, w) catch |e| try w.print("{s}\n", .{@errorName(e)});
        } else if (eql(u8, name, "checkpoint")) {
            if (try session_cmd.checkpointCmd(k, a, w, s.sid, util.trimSpace(line[first.len..]))) |new_sid| {
                if (k.store.getSession(a, new_sid) catch null) |info| try switchTo(s, a, info);
            }
        } else if (eql(u8, name, "tokens")) {
            try daemon_cmd.tokensCmd(k, a, w, util.trimSpace(line[first.len..]));
        } else if (eql(u8, name, "btw")) {
            const reply = oi.btw.answer(k, a, s.sid, util.trimSpace(line[first.len..])) catch {
                try w.writeAll("out of memory\n");
                return false;
            };
            try w.writeAll(reply);
        } else if (eql(u8, name, "rewind")) {
            var target: []const u8 = "";
            var opts: oi.rewind.Options = .{};
            var rw = std.mem.tokenizeAny(u8, line[first.len..], " \t\r\n");
            while (rw.next()) |word| {
                if (eql(u8, word, "--no-files")) {
                    opts.files = false;
                } else if (eql(u8, word, "--force")) {
                    opts.force = true;
                } else target = word;
            }
            if (target.len == 0 or s.sid.len == 0) {
                try w.writeAll("usage: /rewind <event-id> [--no-files] [--force]\n");
                return false;
            }
            const ev = (k.store.getEvent(a, target) catch null) orelse {
                try w.print("no event {s} in this session\n", .{target});
                return false;
            };
            if (!eql(u8, ev.session_id, s.sid)) {
                try w.print("no event {s} in this session\n", .{target});
                return false;
            }
            const res = oi.rewind.rewind(k, a, s.sid, ev.id, opts) catch |e| {
                try w.print("{s}\n", .{@errorName(e)});
                return false;
            };
            try w.print("head → {s} ({s}). The next message starts a new branch.\n", .{ checkpoint.shortId(ev.id), ev.kind });
            if (res.summary.len > 0) try w.print("{s}\n", .{res.summary});
        } else if (eql(u8, name, "undo")) {
            try s.undo(a, w, eql(u8, arg, "--force"));
        } else if (eql(u8, name, "new")) {
            s.sid = "";
            try w.writeAll("new session\n");
        } else if (eql(u8, name, "rename")) {
            try session_cmd.renameCmd(k, a, w, s.sid, util.trimSpace(line[first.len..]));
        } else if (eql(u8, name, "archive")) {
            if (try session_cmd.archiveCmd(k, a, w, arg, s.sid, true)) s.sid = "";
        } else if (eql(u8, name, "unarchive")) {
            _ = try session_cmd.archiveCmd(k, a, w, arg, s.sid, false);
        } else if (eql(u8, name, "delete")) {
            var which: []const u8 = "";
            var confirmed = false;
            var del_words = std.mem.tokenizeAny(u8, line[first.len..], " \t\r\n");
            while (del_words.next()) |word| {
                if (eql(u8, word, "--yes") or eql(u8, word, "-y")) {
                    confirmed = true;
                } else if (which.len == 0) which = word;
            }
            if (try session_cmd.deleteCmd(k, a, w, which, s.sid, confirmed)) s.sid = "";
        } else if (eql(u8, name, "family")) {
            try session_cmd.familyCmd(k, a, w, s.sid);
        } else if (eql(u8, name, "sessions")) {
            if (eql(u8, arg, "archived") or eql(u8, arg, "--archived")) {
                const all = k.store.listSessionsArchived(a, 50) catch &.{};
                if (all.len == 0) {
                    try w.writeAll("no archived sessions\n");
                    return false;
                }
                for (all) |info| try w.print("  {s}  {d: >4}  {s}\n", .{
                    info.id, @as(u64, @intCast(info.n_events)), if (info.title.len > 0) util.firstLine(info.title, 60) else "(untitled)",
                });
                try w.writeAll("restore with /unarchive <id>\n");
                return false;
            }
            if (arg.len == 0) {
                const all = k.store.listSessions(a, 50) catch &.{};
                if (all.len == 0) {
                    try w.writeAll("no sessions yet\n");
                    return false;
                }
                var projects: std.ArrayList([]const u8) = .empty;
                for (all) |info| {
                    var seen = false;
                    for (projects.items) |p| if (eql(u8, p, info.cwd)) {
                        seen = true;
                        break;
                    };
                    if (!seen) try projects.append(a, info.cwd);
                }
                const now = util.nowNs(k.io);
                for (projects.items) |cwd| {
                    var count: usize = 0;
                    for (all) |info| if (eql(u8, info.cwd, cwd)) {
                        count += 1;
                    };
                    try w.print("\n{s}  ({d} session{s})\n", .{ homePath(a, k.env, cwd), count, if (count == 1) "" else "s" });
                    var days: std.ArrayList([]const u8) = .empty;
                    for (all) |info| {
                        if (!eql(u8, info.cwd, cwd)) continue;
                        const label = dayLabel(a, now, info.created_ns);
                        var seen = false;
                        for (days.items) |d| if (eql(u8, d, label)) {
                            seen = true;
                            break;
                        };
                        if (!seen) try days.append(a, label);
                    }
                    for (days.items) |day| {
                        try w.print("  {s}\n", .{day});
                        for (all) |info| {
                            if (!eql(u8, info.cwd, cwd)) continue;
                            if (!eql(u8, dayLabel(a, now, info.created_ns), day)) continue;
                            const title = if (info.title.len > 0) util.firstLine(info.title, 40) else "(untitled)";
                            try w.print("    {s} {s}  {d: >4}  {s}\n", .{
                                if (eql(u8, info.id, s.sid)) "●" else " ",
                                info.id,
                                @as(u64, @intCast(info.n_events)),
                                title,
                            });
                        }
                    }
                }
                try w.writeAll("\nswitch with /sessions <id>, or type /sessions and a space to pick one\n");
                return false;
            }
            const info = (k.store.getSession(a, arg) catch null) orelse {
                try w.print("no session {s} (try /sessions for the list)\n", .{arg});
                return false;
            };
            try switchTo(s, a, info);
            try w.print("resumed {s} · {d} events · {s} · {s}\n", .{ info.id, info.n_events, util.firstLine(info.title, 60), homePath(a, k.env, info.cwd) });
        } else if (eql(u8, name, "resume")) {
            if (arg.len == 0) {
                try w.writeAll("usage: /resume <session>  (type /resume and a space to pick one)\n");
                return false;
            }
            const info = (k.store.getSession(a, arg) catch null) orelse {
                try w.print("no session {s}\n", .{arg});
                return false;
            };
            try switchTo(s, a, info);
            try w.print("resumed {s} · {d} events · {s} · {s}\n", .{ info.id, info.n_events, util.firstLine(info.title, 60), k.cfg.model });
        } else if (eql(u8, name, "status")) {
            const m = k.model;
            var b1: [16]u8 = undefined;
            var b2: [16]u8 = undefined;
            var sb: [128]u8 = undefined;
            try w.print("session   {s}{s}\n", .{
                if (s.sid.len > 0) s.sid else "(new; created by the first message)",
                if (k.cfg.no_save) " (ephemeral)" else "",
            });
            try w.print("model     {s} · {s} · context {s} · max out {s}{s}\n", .{ k.cfg.model, m.api.name(), util.humanTokens(&b1, m.context_window), util.humanTokens(&b2, m.max_output), if (m.reasoning) " · reasoning" else "" });
            const eff = m.effort(k.cfg.effort);
            if (eff.len > 0) try w.print("effort    {s}\n", .{eff});
            if (k.cfg.fast) try w.print("fast      {s}\n", .{if (m.fastMode() != .none) "on" else "on (this model has no fast mode)"});
            try w.print("mode      {s}\n", .{k.cfg.mode.name()});
            try w.print("agent     {s}\n", .{if (s.agent.len > 0) s.agent else "default"});
            try w.print("sandbox   {s}{s}\n", .{ if (k.cfg.sandbox == .off) "off" else oi.sandbox.describe(&sb), if (k.cfg.network) "" else " · no network" });
            try w.print("cwd       {s}\n", .{k.cfg.cwd});
        } else if (eql(u8, name, "pair")) {
            try s.pair(a, w);
        } else if (eql(u8, name, "provider")) {
            try s.provider(a, w, arg);
        } else if (eql(u8, name, "login")) {
            const kind = oi.subscription.Kind.parse(if (arg.len > 0) arg else k.model.provider) orelse {
                try w.writeAll("usage: /login codex|grok  (ChatGPT or SuperGrok / X Premium subscription)\n");
                return false;
            };
            try s.login(w, kind);
        } else if (eql(u8, name, "usage")) {
            const kind = oi.subscription.Kind.parse(arg) orelse oi.subscription.Kind.of(k.model.provider) orelse .codex;
            if (oi.subscription.usage(k, a, kind, w, false)) |e| try w.print("{s}\n", .{e});
        } else if (eql(u8, name, "logout")) {
            const id = if (arg.len > 0) arg else k.model.provider;
            if (oi.subscription.Kind.parse(id)) |kind| {
                if (oi.subscription.logout(k, a, kind)) {
                    s.keychainInvalidate();
                    try w.print("signed out of {s}\n", .{kind.info().name});
                } else try w.print("not signed in to {s}\n", .{kind.info().name});
                return false;
            }
            const store = oi.secrets.storeOf(a, k.io, id);
            if (oi.secrets.keychainDelete(a, k.io, id)) {
                s.keychainInvalidate();
                k.creds.clearRetainingCapacity();
                try w.print("removed the {s} key from {s}\n", .{ id, store });
            } else try w.print("no stored {s} key (keys from environment variables or config stay)\n", .{id});
        } else if (eql(u8, name, "model")) {
            if (arg.len == 0) {
                const m = k.model;
                try w.print("{s} · {s} · {s} · context {d} · max out {d}{s}\n", .{ k.cfg.model, m.api.name(), m.base_url, m.context_window, m.max_output, if (m.reasoning) " · reasoning" else "" });
                return false;
            }
            // A provider on its own (or with the picker's trailing slash)
            // opens that provider's models first.
            const bare_provider = std.mem.findScalar(u8, arg, '/') == null and k.catalog.get(arg) != null;
            if (std.mem.endsWith(u8, arg, "/") and arg.len > 1) {
                return s.pickProviderModel(w, arg[0 .. arg.len - 1]);
            }
            if (bare_provider) return s.pickProviderModel(w, arg);
            var d: Kernel.Diagnostic = .{};
            k.setModel(arg, &d) catch {
                try w.print("{s}\n", .{d.message()});
                return false;
            };
            if (s.sid.len > 0) _ = k.store.setSessionModel(s.sid, k.cfg.model);
            try w.print("model → {s} ({s}){s}\n", .{ k.cfg.model, k.model.api.name(), s.saveSetting(a, "model", k.cfg.model) });
        } else if (eql(u8, name, "theme")) {
            if (theme.select(a, k.io, k.env, k.cfg.cwd, k.cfg.theme) == .unknown) {
                // A config name that no file provides falls back to auto.
                try w.print("the configured theme {s} was not found; using auto\n", .{k.cfg.theme});
            }
            if (arg.len == 0) {
                try w.print("theme {s}\n", .{theme.active});
                return false;
            }
            if (theme.select(a, k.io, k.env, k.cfg.cwd, arg) == .unknown) {
                try w.print("unknown theme {s} · /theme lists the names\n", .{arg});
                return false;
            }
            k.cfg.theme = s.keep(arg);
            try w.print("theme → {s}{s}\n", .{ theme.active, s.saveSetting(a, "theme", arg) });
        } else if (eql(u8, name, "effort")) {
            if (arg.len == 0) {
                const eff = k.model.effort(k.cfg.effort);
                try w.print("effort: {s}\n", .{if (eff.len > 0) eff else "(this model does not reason)"});
                return false;
            }
            const known = for (oi.config.effort_levels) |l| {
                if (eql(u8, l, arg)) break true;
            } else false;
            if (!known) {
                try w.writeAll("usage: /effort none|minimal|low|medium|high|xhigh|max\n");
                return false;
            }
            k.cfg.effort = s.keep(arg);
            if (s.sid.len > 0) {
                const cur_fast: ?bool = if (k.store.getSession(a, s.sid) catch null) |si| si.fast else null;
                _ = k.store.setSessionEffort(s.sid, k.cfg.effort, cur_fast);
            }
            const eff = k.model.effort(k.cfg.effort);
            const saved = s.saveSetting(a, "effort", arg);
            if (eff.len == 0) {
                try w.print("effort → {s} ({s} does not reason; applies when you switch models){s}\n", .{ arg, k.cfg.model, saved });
            } else if (!eql(u8, eff, arg)) {
                try w.print("effort → {s} ({s} accepts {s}){s}\n", .{ arg, k.cfg.model, eff, saved });
            } else try w.print("effort → {s}{s}\n", .{ eff, saved });
        } else if (eql(u8, name, "fast")) {
            const on = if (arg.len == 0) !k.cfg.fast else if (eql(u8, arg, "on")) true else if (eql(u8, arg, "off")) false else {
                try w.writeAll("usage: /fast [on|off]\n");
                return false;
            };
            k.cfg.fast = on;
            if (s.sid.len > 0) {
                var cur_effort: []const u8 = "";
                if (k.store.getSession(a, s.sid) catch null) |si| cur_effort = si.effort;
                _ = k.store.setSessionEffort(s.sid, cur_effort, on);
            }
            const saved = s.saveSetting(a, "fast", if (on) "on" else "off");
            if (!on) {
                try w.print("fast mode off{s}\n", .{saved});
            } else if (k.model.fastMode() == .none) {
                try w.print("fast mode on ({s} has none; applies to models that do){s}\n", .{ k.cfg.model, saved });
            } else try w.print("fast mode on: faster output at premium pricing{s}\n", .{saved});
        } else if (eql(u8, name, "mode")) {
            if (arg.len == 0) {
                try w.print("permission mode: {s}\n", .{k.cfg.mode.name()});
                return false;
            }
            const m = PermissionMode.parse(arg) orelse {
                try w.writeAll("usage: /mode ask|auto|yolo|read-only\n");
                return false;
            };
            k.cfg.mode = m;
            k.cfg.mode_by_user = true;
            try w.print("permission mode → {s}\n", .{m.name()});
        } else if (eql(u8, name, "agent")) {
            if (arg.len == 0) {
                try w.print("agent     {s}\n", .{if (s.agent.len > 0) s.agent else "default (the root agent)"});
                try w.writeAll("profiles  default");
                for (k.agents.profiles.items) |p| try w.print(", {s}", .{p.name});
                try w.writeAll("\n");
                return false;
            }
            if (eql(u8, arg, "default") or eql(u8, arg, "none")) {
                s.agent = "";
                if (s.sid.len > 0) _ = k.store.setSessionAgent(s.sid, "");
                try w.writeAll("agent → default (the root agent)\n");
                return false;
            }
            const p = k.agents.find(arg) orelse {
                try w.print("no agent {s} (/agent and a space lists them)\n", .{arg});
                return false;
            };
            s.agent = s.keep(p.name);
            if (s.sid.len > 0) _ = k.store.setSessionAgent(s.sid, s.agent);
            try w.print("agent → {s} · {s}\n", .{ p.name, p.description });
        } else if (eql(u8, name, "fork")) {
            if (s.sid.len == 0) {
                try w.writeAll("no session yet (send a message first)\n");
                return false;
            }
            if (k.scopeOf(s.sid) != null) {
                try w.writeAll("the session is busy; wait for the turn to end\n");
                return false;
            }
            const head = (k.store.getSessionHead(a, s.sid) catch null) orelse {
                try w.writeAll("no such session\n");
                return false;
            };
            const new_sid = k.store.forkSession(a, s.sid, head.head, arg) catch |e| {
                try w.print("fork failed: {s}\n", .{@errorName(e)});
                return false;
            };
            const from = s.sid;
            s.setSid(new_sid);
            try w.print("forked {s} → {s}; the next message continues the copy\n", .{ checkpoint.shortId(from), new_sid });
        } else if (eql(u8, name, "move")) {
            if (arg.len == 0 or s.sid.len == 0) {
                try w.writeAll("usage: /move <dir>  (type /move and a space to pick a project)\n");
                return false;
            }
            if (k.scopeOf(s.sid) != null) {
                try w.writeAll("the session is busy; wait for the turn to end\n");
                return false;
            }
            const dir = absDir(a, k.env, arg) catch {
                try w.writeAll("the directory must be absolute (or start with ~)\n");
                return false;
            };
            var d = Io.Dir.cwd().openDir(k.io, dir, .{}) catch {
                try w.print("not a directory: {s}\n", .{dir});
                return false;
            };
            d.close(k.io);
            const n = k.store.moveSession(a, s.sid, dir) catch |e| {
                try w.print("move failed: {s}\n", .{@errorName(e)});
                return false;
            };
            try w.print("moved {d} session{s} to {s}\n", .{ n, if (n == 1) "" else "s", dir });
        } else if (eql(u8, name, "worktree")) {
            try s.worktree(a, w, util.trimSpace(line[first.len..]));
        } else if (eql(u8, name, "git")) {
            try vcs_cmd.run(k, a, w, util.trimSpace(line[first.len..]));
        } else if (eql(u8, name, "project")) {
            try project_cmd.run(k, a, w, util.trimSpace(line[first.len..]));
        } else if (eql(u8, name, "rules")) {
            const rest = util.trimSpace(line[first.len..]);
            if (rest.len == 0 or eql(u8, rest, "list")) {
                const items = k.cfg.permissions.rules.items;
                if (items.len == 0) {
                    try w.writeAll("no permission rules (/rules add <allow|ask|deny> <rule>)\n");
                    return false;
                }
                for (items) |r| try w.print("{s: <5} {s}{s}\n", .{
                    @tagName(r.effect),
                    r.text,
                    if (r.trusted) "" else "  (repository config: cannot approve)",
                });
                return false;
            }
            var rule_parts: std.ArrayList([]const u8) = .empty;
            var wit = std.mem.tokenizeAny(u8, rest, " \t\r\n");
            while (wit.next()) |x| try rule_parts.append(a, x);
            if (rule_parts.items.len < 3) {
                try w.writeAll("usage: /rules add|remove <allow|ask|deny> <rule> [--project <dir>]\n");
                return false;
            }
            const verb = rule_parts.items[0];
            if (!eql(u8, verb, "add") and !eql(u8, verb, "remove")) {
                try w.writeAll("usage: /rules add|remove <allow|ask|deny> <rule> [--project <dir>]\n");
                return false;
            }
            const effect_name = rule_parts.items[1];
            const effect: oi.rules.Effect = if (eql(u8, effect_name, "allow"))
                .allow
            else if (eql(u8, effect_name, "ask"))
                .ask
            else if (eql(u8, effect_name, "deny"))
                .deny
            else {
                try w.writeAll("effect must be allow, ask or deny\n");
                return false;
            };
            var rule_words: std.ArrayList([]const u8) = .empty;
            var project: []const u8 = "";
            var i: usize = 2;
            while (i < rule_parts.items.len) : (i += 1) {
                if (eql(u8, rule_parts.items[i], "--project") and i + 1 < rule_parts.items.len) {
                    i += 1;
                    project = rule_parts.items[i];
                    continue;
                }
                try rule_words.append(a, rule_parts.items[i]);
            }
            if (rule_words.items.len == 0) {
                try w.writeAll("the rule text is missing\n");
                return false;
            }
            const raw = try std.mem.join(a, " ", rule_words.items);
            var project_path: []const u8 = "";
            if (project.len > 0) project_path = absDir(a, k.env, project) catch {
                try w.writeAll("--project must be absolute (or start with ~)\n");
                return false;
            };
            const text = if (project_path.len > 0) try oi.rules.absolutize(a, raw, project_path) else raw;
            _ = oi.rules.parse(effect, text) catch {
                try w.print("invalid rule \"{s}\" (use tool or tool(pattern))\n", .{raw});
                return false;
            };
            const mode: oi.config.RuleMode = if (eql(u8, verb, "add")) .add else .remove;
            const edit = if (project_path.len > 0)
                oi.config.editProjectRule(a, k.io, k.env, project_path, effect_name, raw, text, mode)
            else
                oi.config.editUserRule(a, k.io, k.env, effect_name, raw, text, mode);
            const done = edit catch |e| {
                try w.print("could not save the rule: {s}\n", .{@errorName(e)});
                return false;
            };
            // Keep the live set in step with the file. The set outlives this
            // arena, so the text is copied into the kernel's.
            const ka = k.arena.allocator();
            if (mode == .add) {
                const owned = ka.dupe(u8, text) catch {
                    try w.writeAll("out of memory\n");
                    return false;
                };
                var live = oi.rules.parse(effect, owned) catch {
                    try w.writeAll("invalid rule\n");
                    return false;
                };
                live.trusted = true;
                k.cfg.permissions.add(ka, live) catch {};
            } else {
                _ = k.cfg.permissions.remove(effect, text);
            }
            if (done.changed) {
                try w.print("{s} {s} {s} → {s}\n", .{ verb, effect_name, raw, done.path });
            } else {
                try w.print("{s}: {s} {s} (already {s})\n", .{ effect_name, raw, done.path, if (mode == .add) "present" else "absent" });
            }
        } else if (eql(u8, name, "agents")) {
            if (std.mem.startsWith(u8, arg, "stop")) {
                const which = util.trimSpace(arg[4..]);
                var n: usize = 0;
                for (k.agents.children.items) |c| {
                    if (!std.mem.eql(u8, c.parent_sid, s.sid)) continue;
                    if (which.len > 0 and !std.mem.eql(u8, which, "all") and !std.mem.startsWith(u8, c.id, which)) continue;
                    c.scope.cancel.set();
                    n += 1;
                }
                try w.print("stopping {d} sub-agent{s}\n", .{ n, if (n == 1) "" else "s" });
                return false;
            }
            try listAgents(k, a, w, s.sid);
        } else if (eql(u8, name, "tools")) {
            const path = if (s.sid.len > 0) k.store.headPath(a, s.sid) catch &.{} else &.{};
            const scope = try oi.Scope.create(k, .{ .sid = s.sid });
            defer scope.release();
            const tools = try oi.agent.activeTools(k, a, scope, path);
            for (json.items(tools)) |t| {
                try w.print("  {s: <28} {s}\n", .{ json.str(t, "name"), util.firstLine(json.str(t, "description"), 70) });
            }
        } else if (eql(u8, name, "plugins")) {
            try oi.plane.listPlugins(k, w);
        } else if (eql(u8, name, "reload")) {
            var d: Kernel.Diagnostic = .{};
            oi.plane.reload(k, s.sid, &d) catch try w.print("reload failed: {s}\n", .{d.message()});
        }
        return false;
    }

    fn listAgents(k: *Kernel, a: Allocator, w: *Io.Writer, sid: []const u8) !void {
        try w.writeAll("agent types:\n");
        for (k.agents.profiles.items) |p| {
            try w.print("  {s: <12} {s}  \x1b[2m({s})\x1b[0m\n", .{ p.name, util.firstLine(p.description, 70), p.source });
        }
        if (sid.len == 0) return;
        const kids = k.store.children(a, sid) catch &.{};
        if (kids.len == 0) return w.writeAll("no sub-agents in this session yet\n");
        try w.writeAll("this session's sub-agents:\n");
        for (kids) |c| {
            var state: []const u8 = "done";
            for (k.agents.children.items) |live| if (std.mem.eql(u8, live.id, c.id)) {
                state = @tagName(live.state);
            };
            try w.print("  {s}  {s: <10} {s: <8} {s}\n", .{ c.id, c.agent, state, util.firstLine(c.title, 60) });
        }
    }

    /// A provider was chosen: reopen the composer on that provider's models.
    /// The UI continues the picker there; line mode lists the refs to type.
    fn pickProviderModel(s: *Session, w: *Io.Writer, pid: []const u8) !bool {
        const k = s.k;
        const p = k.catalog.get(pid) orelse {
            try w.print("unknown provider {s} (`oi models --refresh` updates the catalog)\n", .{pid});
            return false;
        };
        s.next_draft = std.fmt.allocPrint(k.arena.allocator(), "/model {s}/", .{p.id}) catch "";
        if (s.tui) return false;
        try w.print("models of {s}:\n", .{if (p.name.len > 0) p.name else p.id});
        for (p.models.values()) |m| try w.print("  /model {s}/{s}\n", .{ p.id, m.id });
        return false;
    }

    fn provider(s: *Session, a: Allocator, w: *Io.Writer, id: []const u8) !void {
        const k = s.k;
        if (id.len == 0) {
            const st: commands.ProviderStatus = if (k.catalog.get(k.model.provider)) |p| commands.providerStatus(a, k.env, p, s.keychainCached()) else .{};
            if (st.connected) {
                try w.print("provider: {s} · connected via {s}\n", .{ k.model.provider, st.how });
            } else try w.print("provider: {s} · not connected\n", .{k.model.provider});
            try w.writeAll("type /provider and a space to pick another\n");
            return;
        }
        const p = k.catalog.get(id);
        if (p == null or p.?.api == .unsupported) {
            try w.print("unknown provider {s} (`oi models --refresh` updates the catalog)\n", .{id});
            return;
        }
        const pp = p.?;
        const name = if (pp.name.len > 0) pp.name else pp.id;
        if (oi.subscription.Kind.of(pp.id)) |kind| {
            // a subscription connects by signing in
            if (!oi.subscription.signedIn(a, k.io, kind, s.keychainCached())) return s.login(w, kind);
            try w.print("{s} is connected via oi login {s}\n", .{ name, kind.info().id });
            s.next_draft = try std.fmt.allocPrint(k.arena.allocator(), "/model {s}/", .{pp.id});
            return;
        }
        var st = commands.providerStatus(a, k.env, pp, s.keychainCached());
        if (!st.connected and builtin.os.tag.isDarwin()) {
            if (oi.secrets.keychainGet(a, k.io, pp.id) != null) st = .{ .connected = true, .how = "stored key" };
        }
        if (st.connected) {
            try w.print("{s} is connected via {s}\n", .{ name, st.how });
        } else if (pp.api_key.env.len > 0) {
            try w.print("{s}: your config reads the key from ${s}; set it and restart oi\n", .{ name, pp.api_key.env });
            return;
        } else {
            s.need_key = s.keep(pp.id); // the UI asks for the key, then calls saveKey
            return;
        }
        s.next_draft = try std.fmt.allocPrint(k.arena.allocator(), "/model {s}/", .{pp.id}); // open the model picker on this provider
    }

    /// Starts a browser sign-in: the URL is printed now, and a notice
    /// reports the outcome once the browser redirects back.
    fn login(s: *Session, w: *Io.Writer, kind: oi.subscription.Kind) !void {
        const k = s.k;
        if (s.login_pending != null) {
            try w.writeAll("a sign-in is already waiting for the browser (it gives up after 5 minutes)\n");
            return;
        }
        const p = switch (oi.subscription.begin(k, kind)) {
            .ok => |p| p,
            .err => |e| {
                try w.print("{s} sign-in failed: {s}\n", .{ kind.info().name, e });
                return;
            },
        };
        s.login_pending = p;
        try w.print("Sign in to {s} in the browser ({s} plan). If it did not open, visit:\n\n  {s}\n\n", .{ kind.info().name, kind.info().plans, p.url });
        if (util.getenv(k.env, "OI_NO_BROWSER").len == 0) oi.oauth.openBrowser(k.io, p.url);
        k.spawn(.init(s, loginDone), loginJob, LoginJob{ .k = k, .p = p });
    }

    const LoginJob = struct { k: *Kernel, p: *oi.subscription.Pending };

    fn loginJob(a: Allocator, j: LoginJob) Kernel.Result {
        return switch (oi.subscription.finish(j.k, a, j.p)) {
            .ok => |l| .success(l.describe(a)),
            .err => |e| .failure(e),
        };
    }

    fn loginDone(s: *Session, k: *Kernel, r: Kernel.Result) void {
        const p = s.login_pending orelse return;
        s.login_pending = null;
        const kind = p.kind;
        p.destroy(k.io);
        const name = kind.info().name;
        if (!r.ok) return k.notice("", "{s} sign-in failed: {s}", .{ name, r.text });
        s.keychainInvalidate();
        k.creds.clearRetainingCapacity();
        oi.subscription.loadModels(&k.catalog, k.arena.allocator(), k.io, k.env);
        k.notice("", "signed in to {s}{s}{s}{s} · /model {s}/ picks a model", .{ name, if (r.text.len > 0) " (" else "", r.text, if (r.text.len > 0) ")" else "", kind.info().id });
    }

    pub fn keyHint(s: *Session, a: Allocator, id: []const u8) []const u8 {
        const p = s.k.catalog.get(id) orelse return "";
        var hint = std.fmt.allocPrint(a, "stored in the OS keychain as \"{s}\" (or a private file without one)", .{p.id}) catch return "";
        if (p.env.len > 0) hint = std.fmt.allocPrint(a, "{s}; or set {s} instead", .{ hint, std.mem.join(a, " or ", p.env) catch "" }) catch hint;
        if (std.mem.eql(u8, p.id, "opencode")) hint = std.fmt.allocPrint(a, "{s} · free models work without one", .{hint}) catch hint;
        return hint;
    }

    pub fn providerName(s: *Session, id: []const u8) []const u8 {
        const p = s.k.catalog.get(id) orelse return id;
        return if (p.name.len > 0) p.name else p.id;
    }

    /// Stores an API key typed into the UI.
    pub fn saveKey(s: *Session, a: Allocator, w: *Io.Writer, id: []const u8, key: []const u8) void {
        const k = s.k;
        const p = k.catalog.get(id);
        const name = s.providerName(id);
        if (!oi.secrets.keychainSet(a, k.io, id, key)) {
            const alt = if (p != null and p.?.env.len > 0) std.fmt.allocPrint(a, "; set {s} instead", .{p.?.env[0]}) catch "" else "";
            w.print("could not store the key: the OS keychain refused it and the fallback file is not writable{s}\n", .{alt}) catch {};
            return;
        }
        s.keychainInvalidate();
        k.creds.clearRetainingCapacity();
        w.print("{s} connected · key stored in {s}\n", .{ name, oi.secrets.storeOf(a, k.io, id) }) catch {};
        s.next_draft = std.fmt.allocPrint(k.arena.allocator(), "/model {s}/", .{id}) catch "";
    }
};

// ---- pairing links ---------------------------------------------------------------------

/// One reachable address and the code that address accepts. Per-link codes
/// bound new daemons to the link's host; the shared top-level code stays
/// unbound for older daemons and the QR payload.
const PairLink = struct {
    url: []const u8,
    code: []const u8,
};

fn pairLinks(a: Allocator, v: json.Value) []PairLink {
    const shared = json.str(v, "code");
    var out: std.ArrayList(PairLink) = .empty;
    for (json.arr(v, "links")) |l| {
        const url = std.mem.trimEnd(u8, json.str(l, "url"), "/");
        if (url.len == 0) continue;
        const own = json.str(l, "code");
        out.append(a, .{ .url = url, .code = if (own.len > 0) own else shared }) catch {};
    }
    return out.items;
}

fn loopbackUrl(url: []const u8) bool {
    return std.mem.startsWith(u8, url, "http://127.0.0.1") or
        std.mem.startsWith(u8, url, "http://localhost") or
        std.mem.startsWith(u8, url, "http://[::1]");
}

fn pairPrintLinks(a: Allocator, w: *Io.Writer, v: json.Value, links: []const PairLink) !void {
    try w.writeAll("Open one of these links to connect. Each link has its own code and works for 5 minutes.\n\n");
    try pairPrintGroup(w, links, true);
    try pairPrintGroup(w, links, false);
    try pairPrintQr(a, w, v, pairQrLink(links) orelse return);
}

/// One heading per kind of address, and only when a link of that kind exists.
fn pairPrintGroup(w: *Io.Writer, links: []const PairLink, local: bool) !void {
    var printed = false;
    for (links) |l| {
        if (loopbackUrl(l.url) != local) continue;
        if (!printed) try w.writeAll(if (local) "  This machine (open this link here):\n" else "\n  Another device:\n");
        printed = true;
        try w.print("    {s}/auth/connect/{s}\n", .{ l.url, l.code });
    }
}

/// The QR should open from a phone when possible, so a public address wins.
fn pairQrLink(links: []const PairLink) ?PairLink {
    for (links) |l| if (!loopbackUrl(l.url)) return l;
    return links[0];
}

fn pairPrintQr(a: Allocator, w: *Io.Writer, v: json.Value, link: PairLink) !void {
    // The QR carries the unbound top-level code so a client may try every
    // listed address; per-link codes in `links` are bound to their host.
    const shared = json.str(v, "code");
    const qr_code = if (shared.len > 0) shared else link.code;
    var urls = json.emptyArray(a);
    try urls.array.append(.{ .string = link.url });
    var obj = json.emptyObject();
    try obj.object.put(a, "code", .{ .string = qr_code });
    try obj.object.put(a, "urls", urls);
    const name = json.str(v, "name");
    if (name.len > 0) try obj.object.put(a, "name", .{ .string = name });
    const payload = try json.stringify(a, obj);
    const art = qr.unicode(a, payload, 2) catch {
        try w.writeAll("\n(no QR code; the link above still works)\n");
        return;
    };
    try w.print("\nScan this with your phone camera. The QR code carries {s}:\n\n", .{link.url});
    try w.writeAll(art);
    try w.writeAll("\n");
}

/// A daemon that reports no links issues one code for every address it knows.
fn pairPrintLegacy(s: *Session, a: Allocator, w: *Io.Writer, v: json.Value, port: u16, token: []const u8) !void {
    const code = json.str(v, "code");
    if (code.len == 0) {
        try w.writeAll("web UI: the daemon returned no code\n");
        return;
    }
    try w.writeAll("Open one of these links to connect. An older daemon reports one code, so every link below shares it; each works for 5 minutes.\n\n");
    try w.print("  This machine (open this link here):\n    http://127.0.0.1:{d}/auth/connect/{s}\n", .{ port, code });
    const remotes = try pairRemoteUrls(s, a, v, port, token, code);
    if (remotes.items.len > 0) try w.writeAll("\n  Another device:\n");
    for (remotes.items) |l| try w.print("    {s}/auth/connect/{s}\n", .{ l.url, l.code });
    try w.print("\nthe web UI lives at http://127.0.0.1:{d}/\n", .{port});
    if (remotes.items.len > 0) try pairPrintQr(a, w, v, remotes.items[0]);
}

/// Public addresses from the pair reply, then from /v1/info for daemons that
/// only report them there. A phone cannot use a loopback address.
fn pairRemoteUrls(s: *Session, a: Allocator, v: json.Value, port: u16, token: []const u8, code: []const u8) !std.ArrayList(PairLink) {
    const daemon = oi.api.daemon;
    var out: std.ArrayList(PairLink) = .empty;
    try pairAddRemote(a, &out, v, code);
    if (out.items.len > 0) return out;
    const res = daemon.request(a, s.k.io, port, "GET", "/v1/info", token, "") orelse return out;
    if (res.status != 200) return out;
    const iv = json.parseOrNull(a, res.body) orelse return out;
    try pairAddRemote(a, &out, iv, code);
    return out;
}

fn pairAddRemote(a: Allocator, out: *std.ArrayList(PairLink), doc: json.Value, code: []const u8) !void {
    for (json.arr(doc, "urls")) |u| {
        const url = std.mem.trimEnd(u8, json.asStr(u) orelse continue, "/");
        if (loopbackUrl(url)) continue;
        try out.append(a, .{ .url = url, .code = code });
    }
}

// ---- pickers --------------------------------------------------------------------------

const ProviderRow = struct { p: *oi.catalog.Provider, st: commands.ProviderStatus };

/// Providers the pickers can offer: connected ones first, then first-party
/// and the main gateways, then the rest.
fn providerRows(s: *Session, a: Allocator) Allocator.Error![]ProviderRow {
    // The model picker reads the catalog each time it opens; a refresh from
    // another process is visible without restarting the TUI.
    s.k.refreshCatalogIfChanged();
    const k = s.k;
    k.refreshCatalogInBackground();
    const keyed = s.keychainCached();
    var rows: std.ArrayList(ProviderRow) = .empty;
    for (k.catalog.providers.values()) |p| {
        if (p.api == .unsupported or (p.models.count() == 0 and !oi.llm.isLocalUrl(p.base_url))) continue;
        try rows.append(a, .{ .p = p, .st = commands.providerStatus(a, k.env, p, keyed) });
    }
    std.mem.sort(ProviderRow, rows.items, {}, struct {
        fn less(_: void, x: ProviderRow, y: ProviderRow) bool {
            if (x.st.connected != y.st.connected) return x.st.connected;
            const rx = commands.providerRank(x.p.id);
            const ry = commands.providerRank(y.p.id);
            if (rx != ry) return rx < ry;
            return std.mem.order(u8, x.p.id, y.p.id) == .lt;
        }
    }.less);
    return rows.items;
}

fn providerChoices(s: *Session, a: Allocator, query: []const u8) Allocator.Error![]Choice {
    _ = query;
    const k = s.k;
    var out: std.ArrayList(Choice) = .empty;
    for (try providerRows(s, a)) |r| {
        var how = if (r.st.how.len > 0) r.st.how else "not connected · enter to add a key";
        if (r.st.connected) how = try std.fmt.allocPrint(a, "connected · {s}", .{r.st.how});
        const name = if (r.p.name.len > 0) r.p.name else r.p.id;
        const n = r.p.models.count();
        try out.append(a, .{
            .label = r.p.id,
            .desc = try std.fmt.allocPrint(a, "{s} · {d} model{s} · {s}", .{ name, n, if (n == 1) "" else "s", how }),
            .current = std.mem.eql(u8, r.p.id, k.model.provider),
        });
    }
    return out.items;
}

fn loginChoices(s: *Session, a: Allocator, query: []const u8) Allocator.Error![]Choice {
    _ = query;
    var out: std.ArrayList(Choice) = .empty;
    for (oi.subscription.all) |kind| {
        const in = oi.subscription.signedIn(a, s.k.io, kind, s.keychainCached());
        try out.append(a, .{
            .label = kind.info().id,
            .desc = try std.fmt.allocPrint(a, "{s} · {s}{s}", .{ kind.info().name, kind.info().plans, if (in) " · signed in" else "" }),
            .current = std.mem.eql(u8, kind.info().id, s.k.model.provider),
        });
    }
    return out.items;
}

fn logoutChoices(s: *Session, a: Allocator, query: []const u8) Allocator.Error![]Choice {
    _ = query;
    var out: std.ArrayList(Choice) = .empty;
    for (oi.subscription.all) |kind| if (oi.subscription.signedIn(a, s.k.io, kind, s.keychainCached())) {
        try out.append(a, .{
            .label = kind.info().id,
            .desc = try std.fmt.allocPrint(a, "{s} · signed in with oi login", .{kind.info().name}),
            .current = std.mem.eql(u8, kind.info().id, s.k.model.provider),
        });
    };
    for (s.keychainCached()) |acct| {
        if (s.k.catalog.get(acct)) |p| {
            try out.append(a, .{
                .label = acct,
                .desc = try std.fmt.allocPrint(a, "{s} · stored key", .{if (p.name.len > 0) p.name else acct}),
                .current = std.mem.eql(u8, acct, s.k.model.provider),
            });
        }
    }
    return out.items;
}

/// `~/...` and absolute paths, resolved. Used by commands that take a directory.
fn absDir(a: Allocator, env: *const std.process.Environ.Map, raw: []const u8) error{ NotAbsolute, OutOfMemory }![]const u8 {
    const t = util.trimSpace(raw);
    const home = util.homeDir(env);
    const full = if (std.mem.eql(u8, t, "~"))
        home
    else if (std.mem.startsWith(u8, t, "~/") or std.mem.startsWith(u8, t, "~\\"))
        try util.join(a, &.{ home, t[2..] })
    else
        t;
    if (full.len == 0 or !std.fs.path.isAbsolute(full)) return error.NotAbsolute;
    return std.fs.path.resolveAlloc(a, &.{full});
}

fn agentChoices(s: *Session, a: Allocator, query: []const u8) Allocator.Error![]Choice {
    var out: std.ArrayList(Choice) = .empty;
    try out.append(a, .{ .label = "default", .desc = "the root agent: full tools and permissions", .current = s.agent.len == 0 });
    for (s.k.agents.profiles.items) |p| {
        if (query.len > 0 and
            std.mem.indexOf(u8, p.name, query) == null and
            std.mem.indexOf(u8, p.description, query) == null) continue;
        try out.append(a, .{ .label = p.name, .desc = p.description, .current = std.mem.eql(u8, s.agent, p.name) });
    }
    return out.toOwnedSlice(a);
}

fn dirChoices(s: *Session, a: Allocator, query: []const u8) Allocator.Error![]Choice {
    var out: std.ArrayList(Choice) = .empty;
    try out.append(a, .{ .label = s.k.cfg.cwd, .desc = "current project", .current = true });
    const projects = s.k.store.listProjects(a) catch return out.toOwnedSlice(a);
    for (projects) |p| {
        if (std.mem.eql(u8, p.path, s.k.cfg.cwd)) continue;
        if (query.len > 0 and std.mem.indexOf(u8, p.path, query) == null) continue;
        try out.append(a, .{ .label = p.path, .desc = "project" });
    }
    return out.toOwnedSlice(a);
}

fn worktreeChoices(s: *Session, a: Allocator, query: []const u8) Allocator.Error![]Choice {
    _ = query;
    const k = s.k;
    if (s.worktree_cache == null) s.worktree_cache = worktree_cmd.Cache.init(k.gpa);
    const rows = switch (s.worktree_cache.?.get(k)) {
        .rows => |r| r,
        .failed => return &.{}, // enter prints why there are none
    };
    var out: std.ArrayList(Choice) = .empty;
    for (rows) |r| {
        const branch = if (r.branch.len > 0) r.branch else if (r.bare) "(bare)" else "(detached)";
        try out.append(a, .{
            .label = try worktree_cmd.tildePath(a, k.env, r.path),
            .desc = try std.fmt.allocPrint(a, "{s} · {d} session{s}", .{ branch, r.sessions, if (r.sessions == 1) "" else "s" }),
            .current = r.current,
        });
    }
    return out.items;
}

/// The models a provider offers, the current one first. This is the second
/// step of the picker: `/model <provider>/` opens it.
fn modelsOfProvider(s: *Session, a: Allocator, pid: []const u8) Allocator.Error![]Choice {
    const k = s.k;
    const p = k.catalog.get(pid) orelse return &.{};
    const cred = commands.isProviderConnected(k.env, p, s.keychainCached());
    var out: std.ArrayList(Choice) = .empty;
    for (p.models.values()) |m| {
        if (m.api == .unsupported) continue;
        const ref = try std.fmt.allocPrint(a, "{s}/{s}", .{ p.id, m.id });
        var b: [16]u8 = undefined;
        const is_cur = std.mem.eql(u8, ref, k.cfg.model);
        try out.append(a, .{
            .label = ref,
            .desc = try std.fmt.allocPrint(a, "{s} · {s} ctx{s}{s}", .{
                if (m.name.len > 0) m.name else m.id,
                util.humanTokens(&b, m.context_window),
                if (m.reasoning) " · reasoning" else "",
                if (cred or is_cur) "" else " · no key",
            }),
            .current = is_cur,
        });
    }
    std.mem.sort(Choice, out.items, {}, struct {
        fn less(_: void, x: Choice, y: Choice) bool {
            if (x.current != y.current) return x.current;
            return std.mem.order(u8, x.label, y.label) == .lt;
        }
    }.less);
    return out.items;
}

/// `/model` asks for the provider first. Typed text that names a provider
/// filters that list; anything else searches every model, as it did before.
fn themeChoices(s: *Session, a: Allocator, query: []const u8) Allocator.Error![]Choice {
    const k = s.k;
    _ = theme.select(a, k.io, k.env, k.cfg.cwd, k.cfg.theme);
    const all = try theme.names(a, k.io, k.env, k.cfg.cwd);
    var out: std.ArrayList(Choice) = .empty;
    for (all) |name| {
        if (query.len > 0 and std.ascii.findIgnoreCase(name, query) == null) continue;
        try out.append(a, .{
            .label = name,
            .desc = themeDesc(name),
            .current = std.mem.eql(u8, name, theme.active),
        });
    }
    return out.items;
}

fn themeDesc(name: []const u8) []const u8 {
    const eql = std.mem.eql;
    if (eql(u8, name, "auto")) return "the terminal's own palette";
    if (eql(u8, name, "system")) return "follow the terminal (same as auto)";
    if (eql(u8, name, "mono")) return "no color, bold and dim only";
    if (eql(u8, name, "dark")) return "built-in dark palette";
    if (eql(u8, name, "light")) return "built-in light palette";
    return "theme file";
}

fn modelChoices(s: *Session, a: Allocator, query: []const u8) Allocator.Error![]Choice {
    const k = s.k;
    k.refreshCatalogInBackground();
    if (std.mem.findScalar(u8, query, '/')) |slash| return modelsOfProvider(s, a, query[0..slash]);
    const rows = try providerRows(s, a);
    if (query.len > 0 and !providerRowsMatch(rows, query)) return allModelChoices(s, a);
    var out: std.ArrayList(Choice) = .empty;
    try out.append(a, .{ .label = "Providers", .desc = "connected first · ✓ marks the current one", .group = true });
    for (rows) |r| {
        if (query.len > 0 and std.ascii.findIgnoreCase(r.p.id, query) == null and std.ascii.findIgnoreCase(r.p.name, query) == null) continue;
        const name = if (r.p.name.len > 0) r.p.name else r.p.id;
        const n = r.p.models.count();
        const current = std.mem.eql(u8, r.p.id, k.model.provider);
        const how = if (r.st.connected) try std.fmt.allocPrint(a, "connected · {s}", .{r.st.how}) else if (r.st.how.len > 0) r.st.how else "not connected";
        try out.append(a, .{
            .label = try std.fmt.allocPrint(a, "{s}/", .{r.p.id}),
            .desc = try std.fmt.allocPrint(a, "{s}{s} · {d} model{s} · {s}", .{ if (current) "current provider · " else "", name, n, if (n == 1) "" else "s", how }),
            .current = current,
        });
    }
    return out.items;
}

fn providerRowsMatch(rows: []const ProviderRow, query: []const u8) bool {
    for (rows) |r| {
        if (std.ascii.findIgnoreCase(r.p.id, query) != null) return true;
        if (std.ascii.findIgnoreCase(r.p.name, query) != null) return true;
    }
    return false;
}

/// Every model from every provider, for a typed search such as "gpt".
fn allModelChoices(s: *Session, a: Allocator) Allocator.Error![]Choice {
    const k = s.k;
    const rows = try commands.modelRows(k, a, "", true, s.keychainCached());
    var out: std.ArrayList(Choice) = .empty;
    var cur: ?usize = null;
    for (rows) |r| {
        var b: [16]u8 = undefined;
        const is_cur = std.mem.eql(u8, r.ref, k.cfg.model);
        if (is_cur) cur = out.items.len;
        try out.append(a, .{
            .label = r.ref,
            .desc = try std.fmt.allocPrint(a, "{s} · {s} ctx{s}{s}", .{
                if (r.m.name.len > 0) r.m.name else r.m.id,
                util.humanTokens(&b, r.m.context_window),
                if (r.m.reasoning) " · reasoning" else "",
                if (r.cred) "" else if (oi.subscription.Kind.of(r.m.provider) != null) " · not signed in" else " · no key",
            }),
            .current = is_cur,
        });
    }
    if (cur) |ci| {
        if (ci > 0) {
            const c = out.orderedRemove(ci);
            try out.insert(a, 0, c);
        }
    }
    return out.items;
}

fn effortChoices(s: *Session, a: Allocator, query: []const u8) Allocator.Error![]Choice {
    _ = query;
    const k = s.k;
    const default_levels = [_][]const u8{ "low", "medium", "high", "xhigh", "max" };
    const levels: []const []const u8 = if (k.model.efforts.len > 0) k.model.efforts else &default_levels;
    const cur = k.model.effort(k.cfg.effort);
    var out: std.ArrayList(Choice) = .empty;
    for (levels) |l| try out.append(a, .{ .label = l, .desc = effortDesc(l), .current = std.mem.eql(u8, l, cur) });
    return out.items;
}

fn modeChoices(s: *Session, a: Allocator, query: []const u8) Allocator.Error![]Choice {
    _ = query;
    const m = s.k.cfg.mode;
    return a.dupe(Choice, &.{
        .{ .label = "ask", .desc = "Reads run; writes, shell and MCP ask first", .current = m == .ask },
        .{ .label = "auto", .desc = "A reviewer model checks shell, MCP and web calls first", .current = m == .auto },
        .{ .label = "yolo", .desc = "Approve every call, unreviewed", .current = m == .yolo },
        .{ .label = "read-only", .desc = "Deny writes, shell and MCP", .current = m == .read_only },
    });
}

fn sessionChoices(s: *Session, a: Allocator, query: []const u8) Allocator.Error![]Choice {
    _ = query;
    const k = s.k;
    var out: std.ArrayList(Choice) = .empty;
    const sessions = k.store.listSessions(a, 50) catch return out.items;
    for (sessions) |info| {
        if (!std.mem.eql(u8, info.cwd, k.cfg.cwd)) continue;
        var day: [10]u8 = undefined;
        const title = if (info.title.len > 0) util.firstLine(info.title, 60) else "(untitled)";
        try out.append(a, .{
            .label = info.id,
            .desc = try std.fmt.allocPrint(a, "{s} · {s} · {d} events", .{ commands.formatDate(&day, info.created_ns), title, info.n_events }),
            .current = std.mem.eql(u8, info.id, s.sid),
        });
    }
    return out.items;
}

/// "Today", "Yesterday", or the session's UTC date, for the date groups.
fn dayLabel(a: Allocator, now_ns: i64, when_ns: i64) []const u8 {
    var today_buf: [10]u8 = undefined;
    var yest_buf: [10]u8 = undefined;
    var when_buf: [10]u8 = undefined;
    const today = commands.formatDate(&today_buf, now_ns);
    const yesterday = commands.formatDate(&yest_buf, now_ns - 24 * std.time.ns_per_hour);
    const when = commands.formatDate(&when_buf, when_ns);
    if (std.mem.eql(u8, when, today)) return "Today";
    if (std.mem.eql(u8, when, yesterday)) return "Yesterday";
    return a.dupe(u8, when) catch "";
}

fn sessionAllChoices(s: *Session, a: Allocator, query: []const u8) Allocator.Error![]Choice {
    const k = s.k;
    var out: std.ArrayList(Choice) = .empty;
    const sessions = k.store.listSessions(a, 100) catch return out.items;
    const now = util.nowNs(k.io);
    const matches = struct {
        fn f(info: oi.Store.SessionInfo, q: []const u8) bool {
            if (q.len == 0) return true;
            return std.mem.indexOf(u8, info.cwd, q) != null or
                std.mem.indexOf(u8, info.title, q) != null or
                std.mem.indexOf(u8, info.id, q) != null;
        }
    }.f;
    // One group per project (newest session first), and one heading per day
    // under it, like OpenCode's "Today" / date categories.
    var projects: std.ArrayList([]const u8) = .empty;
    for (sessions) |info| {
        if (!matches(info, query)) continue;
        var seen = false;
        for (projects.items) |p| if (std.mem.eql(u8, p, info.cwd)) {
            seen = true;
            break;
        };
        if (!seen) try projects.append(a, info.cwd);
    }
    for (projects.items) |cwd| {
        var count: usize = 0;
        for (sessions) |info| {
            if (std.mem.eql(u8, info.cwd, cwd) and matches(info, query)) count += 1;
        }
        try out.append(a, .{
            .label = homePath(a, k.env, cwd),
            .desc = try std.fmt.allocPrint(a, "{d} session{s}", .{ count, if (count == 1) "" else "s" }),
            .group = true,
        });
        var days: std.ArrayList([]const u8) = .empty;
        for (sessions) |info| {
            if (!std.mem.eql(u8, info.cwd, cwd) or !matches(info, query)) continue;
            const label = dayLabel(a, now, info.created_ns);
            var seen = false;
            for (days.items) |d| if (std.mem.eql(u8, d, label)) {
                seen = true;
                break;
            };
            if (!seen) try days.append(a, label);
        }
        for (days.items) |day| {
            var day_count: usize = 0;
            for (sessions) |info| {
                if (!std.mem.eql(u8, info.cwd, cwd) or !matches(info, query)) continue;
                if (std.mem.eql(u8, dayLabel(a, now, info.created_ns), day)) day_count += 1;
            }
            try out.append(a, .{
                .label = try std.fmt.allocPrint(a, "  {s}", .{day}),
                .desc = try std.fmt.allocPrint(a, "{d}", .{day_count}),
                .group = true,
            });
            for (sessions) |info| {
                if (!std.mem.eql(u8, info.cwd, cwd) or !matches(info, query)) continue;
                if (!std.mem.eql(u8, dayLabel(a, now, info.created_ns), day)) continue;
                const title = if (info.title.len > 0) util.firstLine(info.title, 60) else "(untitled)";
                try out.append(a, .{
                    .label = info.id,
                    .desc = try std.fmt.allocPrint(a, "{s} · {d} events", .{ title, info.n_events }),
                    .current = std.mem.eql(u8, info.id, s.sid),
                });
            }
        }
    }
    return out.items;
}

fn eventChoices(s: *Session, a: Allocator, query: []const u8) Allocator.Error![]Choice {
    _ = query;
    if (s.sid.len == 0) return &.{};
    const k = s.k;
    const info = (k.store.getSession(a, s.sid) catch null) orelse return &.{};
    const path = k.store.path(a, info.head) catch return &.{};
    var out: std.ArrayList(Choice) = .empty;
    var i = path.len;
    while (i > 0) {
        i -= 1;
        const ev = path[i];
        try out.append(a, .{
            .label = checkpoint.shortId(ev.id),
            .desc = try std.fmt.allocPrint(a, "{s: <11} {s}", .{ ev.kind, checkpoint.eventSummary(a, ev, 70) }),
            .current = std.mem.eql(u8, ev.id, info.head),
        });
    }
    return out.items;
}

// ---- matching -------------------------------------------------------------------------

/// 0 exact, 1 prefix, 2 substring, 3 letters in order; null no match.
/// `q` is lower case.
pub fn matchRank(s: []const u8, q: []const u8) ?u8 {
    if (q.len == 0) return 3;
    if (s.len == q.len and std.ascii.eqlIgnoreCase(s, q)) return 0;
    if (s.len >= q.len and std.ascii.eqlIgnoreCase(s[0..q.len], q)) return 1;
    if (std.ascii.findIgnoreCase(s, q) != null) return 2;
    var rest = q;
    for (s) |ch| {
        if (rest.len == 0) break;
        if (std.ascii.toLower(ch) == rest[0]) rest = rest[1..];
    }
    return if (rest.len == 0) 3 else null;
}

test matchRank {
    try std.testing.expectEqual(@as(?u8, 0), matchRank("model", "model"));
    try std.testing.expectEqual(@as(?u8, 1), matchRank("model", "mo"));
    try std.testing.expectEqual(@as(?u8, 2), matchRank("model", "ode"));
    try std.testing.expectEqual(@as(?u8, 3), matchRank("model", "mdl"));
    try std.testing.expectEqual(@as(?u8, null), matchRank("model", "x"));
}

test "day labels" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const now: i64 = 1_797_000_000_000_000_000;
    try std.testing.expectEqualStrings("Today", dayLabel(a, now, now));
    try std.testing.expectEqualStrings("Yesterday", dayLabel(a, now, now - 24 * std.time.ns_per_hour));
    const old = dayLabel(a, now, now - 40 * 24 * std.time.ns_per_hour);
    try std.testing.expectEqual(@as(usize, 10), old.len);
    try std.testing.expect(std.mem.eql(u8, old[4..5], "-"));
}
