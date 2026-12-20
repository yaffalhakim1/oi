//! Kernel-level tests of the asynchronous loop and sub-agents, against the
//! scripted mock provider: concurrent turns, scope narrowing, parallel
//! children, cancellation, the concurrency queue and approvals.

const std = @import("std");
const testing = std.testing;
const Io = std.Io;
const json = @import("json.zig");
const agent = @import("agent.zig");
const config = @import("config.zig");
const rules = @import("rules.zig");
const dispatch = @import("dispatch.zig");
const Kernel = @import("Kernel.zig");
const Scope = @import("Scope.zig");
const Store = @import("Store.zig");
const inbox = @import("inbox.zig");
const Turn = @import("Turn.zig");

const TestKernel = struct {
    threaded: Io.Threaded,
    env: std.process.Environ.Map,
    k: *Kernel,
    tmp: std.testing.TmpDir,
    cwd: [:0]const u8,
    arena: std.heap.ArenaAllocator,

    fn init(t: *TestKernel, script: []const u8, cfg: Opts) !void {
        t.threaded = .init(testing.allocator, .{});
        const io = t.threaded.io();
        t.env = .init(testing.allocator);
        t.tmp = std.testing.tmpDir(.{});
        t.arena = .init(testing.allocator);
        t.cwd = try t.tmp.dir.realPathFileAlloc(io, ".", testing.allocator);
        try t.env.put("XDG_CONFIG_HOME", t.cwd);
        try t.env.put("HOME", t.cwd);
        try t.env.put("OI_OFFLINE", "1");
        try t.tmp.dir.writeFile(io, .{ .sub_path = "mock.jsonl", .data = script });
        const path = try std.fs.path.join(t.arena.allocator(), &.{ t.cwd, "mock.jsonl" });
        if (cfg.record) try t.env.put("OI_MOCK_RECORD", try std.fs.path.join(t.arena.allocator(), &.{ t.cwd, "mock.rec" }));
        var diag: Kernel.Diagnostic = .{};
        t.k = Kernel.open(testing.allocator, io, &t.env, .{
            .cwd = t.cwd,
            .data_dir = t.cwd,
            .db_path = ":memory:",
            .provider = "mock",
            .mock_script = path,
            .mode = cfg.mode,
            .no_plugins = true,
            .sandbox = .off,
            .subagent_max_parallel = cfg.max_parallel,
        }, &diag) catch |e| {
            std.debug.print("kernel open failed: {s}\n", .{diag.message()});
            return e;
        };
    }

    const Opts = struct { mode: config.PermissionMode = .yolo, max_parallel: u32 = 6, record: bool = false };

    fn deinit(t: *TestKernel) void {
        t.k.close();
        t.env.deinit();
        testing.allocator.free(t.cwd);
        t.arena.deinit();
        t.tmp.cleanup();
        t.threaded.deinit();
    }

    fn a(t: *TestKernel) std.mem.Allocator {
        return t.arena.allocator();
    }

    /// Payloads of a session's events of one kind, in order.
    fn payloads(t: *TestKernel, sid: []const u8, kind: []const u8) ![]const []const u8 {
        var out: std.ArrayList([]const u8) = .empty;
        for (try t.k.store.allEvents(t.a(), sid)) |ev| {
            if (std.mem.eql(u8, ev.kind, kind)) try out.append(t.a(), ev.payload);
        }
        return out.items;
    }
};

const Done = struct {
    n: usize = 0,
    order: [8]u8 = undefined,
    fn hit(d: *Done, tag: u8) void {
        d.order[d.n] = tag;
        d.n += 1;
    }
};

test "two root turns interleave on one pump" {
    var t: TestKernel = undefined;
    // each turn's single model call takes 300 ms; run serially they would take 600
    try t.init(
        \\{"text":"one","delay_ms":300}
        \\{"text":"two","delay_ms":300}
    , .{});
    defer t.deinit();
    const k = t.k;
    const s1 = try k.newSession(t.a());
    const s2 = try k.newSession(t.a());
    const Ctx = struct {
        done: *Done,
        tag: u8,
        turn: ?*Turn = null,
        fn finished(c: *@This(), _: *Kernel, _: Kernel.Result) void {
            c.done.hit(c.tag);
            c.turn.?.destroy();
        }
    };
    var done: Done = .{};
    var c1: Ctx = .{ .done = &done, .tag = '1' };
    var c2: Ctx = .{ .done = &done, .tag = '2' };
    const t0 = @import("util.zig").monoMs(k.io);
    c1.turn = try agent.startPrompt(k, .{ .sid = s1, .text = "a" }, .init(&c1, Ctx.finished));
    c2.turn = try agent.startPrompt(k, .{ .sid = s2, .text = "b" }, .init(&c2, Ctx.finished));
    try testing.expectError(error.Busy, agent.startPrompt(k, .{ .sid = s1, .text = "again" }, .none));
    try testing.expectEqual(@as(usize, 2), k.runningTurns());
    while (done.n < 2) k.pumpFor(20);
    const elapsed = @import("util.zig").monoMs(k.io) - t0;
    try testing.expect(elapsed < 550);
    try testing.expectEqual(@as(usize, 1), (try t.payloads(s1, "assistant")).len);
    try testing.expectEqual(@as(usize, 1), (try t.payloads(s2, "assistant")).len);
    try testing.expectEqual(@as(usize, 0), k.runningTurns());
}

test "scope policy only narrows" {
    var t: TestKernel = undefined;
    try t.init("", .{ .mode = .ask });
    defer t.deinit();
    const k = t.k;
    const root = try Scope.create(k, .{ .sid = "s_root" });
    defer root.release();
    const child = try Scope.create(k, .{ .sid = "s_child", .parent = root, .policy = .{ .ceiling = .auto, .tools = &.{ "read", "mcp__gh__*" }, .write_roots = &.{} } });
    defer child.release();
    const grandchild = try Scope.create(k, .{ .sid = "s_gc", .parent = child, .policy = .{ .tools = &.{ "read", "bash" } } });
    defer grandchild.release();
    // a child's "auto" ceiling cannot lift the root's ask mode
    try testing.expectEqual(config.PermissionMode.ask, child.mode());
    k.cfg.mode = .read_only;
    try testing.expectEqual(config.PermissionMode.read_only, child.mode());
    k.cfg.mode = .auto;
    try testing.expectEqual(config.PermissionMode.auto, child.mode());
    // allowlists intersect down the chain
    try testing.expect(child.allows("read") and child.allows("mcp__gh__issues"));
    try testing.expect(!child.allows("bash") and !child.allows("write"));
    try testing.expect(grandchild.allows("read") and !grandchild.allows("bash"));
    // an empty write-root list means no writes at all
    try testing.expectEqual(@as(usize, 0), (try child.writeRoots(t.a())).len);
    try testing.expect((try root.writeRoots(t.a())).len >= 1);
    // a child's cancel follows its parent; a parent's does not follow its child
    child.cancel.set();
    try testing.expect(grandchild.cancel.requested() and !root.cancel.requested());
    child.cancel.reset();
    root.cancel.set();
    try testing.expect(grandchild.cancel.requested());
    // the gate: a read-only child cannot write, whatever the mode above
    root.cancel.reset();
    const ro = try Scope.create(k, .{ .sid = "s_ro", .parent = root, .policy = .{ .ceiling = .read_only, .write_roots = &.{} } });
    defer ro.release();
    const v = try @import("gate.zig").check(k, t.a(), ro, .write, "write", try json.parse(t.a(), "{\"path\":\"x.txt\"}"));
    try testing.expectEqual(@import("gate.zig").Decision.deny, v.decision);
}

test "auto mode sends risky calls to the reviewer" {
    var t: TestKernel = undefined;
    try t.init("", .{ .mode = .auto });
    defer t.deinit();
    const k = t.k;
    const gate = @import("gate.zig");
    const root = try Scope.create(k, .{ .sid = "s_root" });
    defer root.release();
    const decide = struct {
        fn f(tk: *TestKernel, s: *const Scope, class: gate.ToolClass, name: []const u8, input: []const u8) !gate.Decision {
            return (try gate.check(tk.k, tk.a(), s, class, name, try json.parse(tk.a(), input))).decision;
        }
    }.f;
    try testing.expectEqual(gate.Decision.allow, try decide(&t, root, .read, "read", "{\"path\":\"x.txt\"}"));
    try testing.expectEqual(gate.Decision.allow, try decide(&t, root, .write, "write", "{\"path\":\"x.txt\"}"));
    try testing.expectEqual(gate.Decision.review, try decide(&t, root, .write, "write", "{\"path\":\".oi/config.json\"}"));
    try testing.expectEqual(gate.Decision.review, try decide(&t, root, .shell, "bash", "{\"command\":\"ls\"}"));
    try testing.expectEqual(gate.Decision.review, try decide(&t, root, .net, "web_fetch", "{\"url\":\"https://example.com\"}"));
    // a broad allow rule doesn't skip the review; a narrow one does; deny still wins
    try k.cfg.permissions.add(t.a(), try rules.parse(.allow, "bash(*)"));
    try testing.expectEqual(gate.Decision.review, try decide(&t, root, .shell, "bash", "{\"command\":\"ls\"}"));
    try k.cfg.permissions.add(t.a(), try rules.parse(.allow, "bash(zig build *)"));
    try testing.expectEqual(gate.Decision.allow, try decide(&t, root, .shell, "bash", "{\"command\":\"zig build test\"}"));
    try k.cfg.permissions.add(t.a(), try rules.parse(.deny, "bash(rm *)"));
    try testing.expectEqual(gate.Decision.deny, try decide(&t, root, .shell, "bash", "{\"command\":\"rm x\"}"));
    // yolo runs it all; in ask mode the broad rule allows as written
    k.cfg.mode = .yolo;
    try testing.expectEqual(gate.Decision.allow, try decide(&t, root, .shell, "bash", "{\"command\":\"ls\"}"));
    k.cfg.mode = .ask;
    try testing.expectEqual(gate.Decision.allow, try decide(&t, root, .shell, "bash", "{\"command\":\"ls\"}"));
    try testing.expectEqual(gate.Decision.ask, try decide(&t, root, .net, "web_fetch", "{\"url\":\"https://example.com\"}"));
}

test "writes outside the write roots follow the permission mode" {
    var t: TestKernel = undefined;
    try t.init("", .{ .mode = .auto });
    defer t.deinit();
    const k = t.k;
    const gate = @import("gate.zig");
    const root = try Scope.create(k, .{ .sid = "s_root" });
    defer root.release();
    const check = struct {
        fn f(tk: *TestKernel, s: *const Scope, class: gate.ToolClass, name: []const u8, input: []const u8) !gate.Verdict {
            return gate.check(tk.k, tk.a(), s, class, name, try json.parse(tk.a(), input));
        }
    }.f;
    const out_write = "{\"path\":\"/opt/oi-test-out/x.txt\"}";
    const out_bash = "{\"command\":\"cp a /opt/oi-test-out/\",\"write_paths\":[\"/opt/oi-test-out\"]}";
    // auto: the reviewer judges, even when an allow rule covers the command
    try testing.expectEqual(gate.Decision.review, (try check(&t, root, .write, "write", out_write)).decision);
    try k.cfg.permissions.add(t.a(), try rules.parse(.allow, "bash(cp *)"));
    try testing.expectEqual(gate.Decision.allow, (try check(&t, root, .shell, "bash", "{\"command\":\"cp a b\"}")).decision);
    try testing.expectEqual(gate.Decision.review, (try check(&t, root, .shell, "bash", out_bash)).decision);
    // write_paths inside the workspace or the temp dir add nothing
    try testing.expectEqual(gate.Decision.allow, (try check(&t, root, .shell, "bash", "{\"command\":\"cp a b\",\"write_paths\":[\"sub\"]}")).decision);
    // a root that would cover a credential store or oi's config is denied
    try testing.expectEqual(gate.Decision.deny, (try check(&t, root, .shell, "bash", "{\"command\":\"cp a b\",\"write_paths\":[\"/\"]}")).decision);
    // ask: the user decides; "always" saves the command and the directory
    k.cfg.mode = .ask;
    try testing.expectEqual(gate.Decision.ask, (try check(&t, root, .write, "write", out_write)).decision);
    const v = try check(&t, root, .shell, "bash", out_bash);
    try testing.expectEqual(gate.Decision.ask, v.decision);
    try testing.expectEqual(@as(usize, 1), v.suggest.len);
    // The suggested rule is absolute, so the text differs per platform. The
    // behavior it encodes is checked below by applying it.
    try testing.expect(std.mem.startsWith(u8, v.suggest[0], "edit("));
    try testing.expect(std.mem.endsWith(u8, v.suggest[0], "/**)"));
    try k.cfg.permissions.add(t.a(), try rules.parse(.allow, v.suggest[0]));
    try testing.expectEqual(gate.Decision.allow, (try check(&t, root, .write, "write", out_write)).decision);
    try testing.expectEqual(gate.Decision.allow, (try check(&t, root, .shell, "bash", out_bash)).decision);
    // yolo runs it; read-only and a sub-agent's own roots stay hard limits
    k.cfg.mode = .yolo;
    try testing.expectEqual(gate.Decision.allow, (try check(&t, root, .write, "write", "{\"path\":\"/opt/oi-other/x\"}")).decision);
    const wt = try Scope.create(k, .{ .sid = "s_wt", .parent = root, .policy = .{ .write_roots = &.{t.cwd} } });
    defer wt.release();
    try testing.expectEqual(gate.Decision.deny, (try check(&t, wt, .write, "write", out_write)).decision);
    try testing.expectEqual(gate.Decision.deny, (try check(&t, wt, .shell, "bash", out_bash)).decision);
    k.cfg.mode = .read_only;
    try testing.expectEqual(gate.Decision.deny, (try check(&t, root, .shell, "bash", out_bash)).decision);
}

test "parallel sub-agents: results in request order, usage rolled up" {
    var t: TestKernel = undefined;
    try t.init(
        \\{"tools":[{"name":"agent","input":{"task":"slow","type":"explore"}},{"name":"agent","input":{"task":"fast"}}]}
        \\{"agent":"explore","text":"slow report","delay_ms":250}
        \\{"agent":"general","text":"fast report"}
        \\{"text":"done"}
    , .{});
    defer t.deinit();
    const k = t.k;
    const sid = try k.newSession(t.a());
    const res = agent.prompt(k, t.a(), sid, "go");
    try testing.expectEqualStrings("end_turn", res.stop_reason);
    const results = try t.payloads(sid, "tool_result");
    try testing.expectEqual(@as(usize, 2), results.len);
    try testing.expect(std.mem.find(u8, results[0], "slow report") != null);
    try testing.expect(std.mem.find(u8, results[1], "fast report") != null);
    // 2 root steps + 2 child steps of usage
    var child_in: i64 = 0;
    for (try k.store.children(t.a(), sid)) |c| {
        for (try k.store.allEvents(t.a(), c.id)) |ev| child_in += ev.tokens_in;
    }
    var root_in: i64 = 0;
    for (try k.store.allEvents(t.a(), sid)) |ev| root_in += ev.tokens_in;
    try testing.expectEqual(root_in + child_in, res.tokens_in);
    try testing.expectEqual(@as(usize, 2), (try k.store.children(t.a(), sid)).len);
}

test "cancelling the parent cancels its foreground children" {
    var t: TestKernel = undefined;
    try t.init(
        \\{"tools":[{"name":"agent","input":{"task":"a"}},{"name":"agent","input":{"task":"b"}}]}
        \\{"agent":"general","text":"never seen","delay_ms":5000}
        \\{"agent":"general","text":"never seen","delay_ms":5000}
    , .{});
    defer t.deinit();
    const k = t.k;
    const sid = try k.newSession(t.a());
    const Ctx = struct {
        turn: ?*Turn = null,
        done: bool = false,
        fn finished(c: *@This(), _: *Kernel, _: Kernel.Result) void {
            c.done = true;
        }
    };
    var c: Ctx = .{};
    c.turn = try agent.startPrompt(k, .{ .sid = sid, .text = "go" }, .init(&c, Ctx.finished));
    // wait until both children run
    var spins: usize = 0;
    while (k.agents.running < 2 and spins < 200) : (spins += 1) k.pumpFor(10);
    try testing.expectEqual(@as(u32, 2), k.agents.running);
    const t0 = @import("util.zig").monoMs(k.io);
    try testing.expect(k.cancelSession(sid));
    while (!c.done) k.pumpFor(10);
    try testing.expect(@import("util.zig").monoMs(k.io) - t0 < 2000);
    try testing.expectEqualStrings("cancelled", c.turn.?.result.stop_reason);
    c.turn.?.destroy();
    try testing.expectEqual(@as(u32, 0), k.agents.running);
    try testing.expectEqual(@as(usize, 0), k.agents.children.items.len);
}

test "subagent_max_parallel queues the rest" {
    var t: TestKernel = undefined;
    try t.init(
        \\{"tools":[{"name":"agent","input":{"task":"a"}},{"name":"agent","input":{"task":"b"}},{"name":"agent","input":{"task":"c"}}]}
        \\{"agent":"general","text":"ra","delay_ms":50}
        \\{"agent":"general","text":"rb","delay_ms":50}
        \\{"agent":"general","text":"rc","delay_ms":50}
        \\{"text":"done"}
    , .{ .max_parallel = 1 });
    defer t.deinit();
    const k = t.k;
    const Peak = struct {
        var max: u32 = 0;
        fn sink(k2: *Kernel, _: Kernel.Update) void {
            max = @max(max, k2.agents.running);
        }
    };
    Peak.max = 0;
    const id = k.subscribe(.init(k, Peak.sink));
    defer k.unsubscribe(id);
    const sid = try k.newSession(t.a());
    const res = agent.prompt(k, t.a(), sid, "go");
    try testing.expectEqualStrings("end_turn", res.stop_reason);
    try testing.expectEqual(@as(u32, 1), Peak.max);
    try testing.expectEqual(@as(usize, 3), (try t.payloads(sid, "tool_result")).len);
}

test "approvals are asynchronous: other agents keep running while one asks" {
    var t: TestKernel = undefined;
    try t.init(
        \\{"tools":[{"name":"agent","input":{"task":"writes"}},{"name":"agent","input":{"task":"talks"}}]}
        \\{"agent":"general","tool":"write","input":{"path":"out.txt","content":"x"}}
        \\{"agent":"general","text":"talked"}
        \\{"agent":"general","text":"wrote"}
        \\{"text":"done"}
    , .{ .mode = .ask });
    defer t.deinit();
    const k = t.k;
    const Client = struct {
        pending: ?u32 = null,
        agent: [32]u8 = undefined,
        agent_len: usize = 0,
        fn ask(c: *@This(), _: *Kernel, q: Kernel.Ask) void {
            c.pending = q.id;
            c.agent_len = @min(q.agent.len, 32);
            @memcpy(c.agent[0..c.agent_len], q.agent[0..c.agent_len]);
        }
    };
    var client: Client = .{};
    k.asker = .init(&client, Client.ask, null);
    const sid = try k.newSession(t.a());
    const Ctx = struct {
        turn: ?*Turn = null,
        done: bool = false,
        fn finished(c: *@This(), _: *Kernel, _: Kernel.Result) void {
            c.done = true;
        }
    };
    var c: Ctx = .{};
    c.turn = try agent.startPrompt(k, .{ .sid = sid, .text = "go" }, .init(&c, Ctx.finished));
    var spins: usize = 0;
    while (client.pending == null and spins < 300) : (spins += 1) k.pumpFor(10);
    try testing.expect(client.pending != null);
    try testing.expectEqualStrings("general", client.agent[0..client.agent_len]);
    // the other child finishes while the approval waits
    spins = 0;
    while (k.agents.running > 1 and spins < 300) : (spins += 1) k.pumpFor(10);
    try testing.expectEqual(@as(u32, 1), k.agents.running);
    try testing.expect(k.askPending(client.pending.?));
    k.answer(client.pending.?, .yes);
    while (!c.done) k.pumpFor(10);
    c.turn.?.destroy();
    var buf: [8]u8 = undefined;
    const got = try t.tmp.dir.readFile(k.io, "out.txt", &buf);
    try testing.expectEqualStrings("x", got);
}

test "dispatch coerces stringified tool parameters before gate.check" {
    var t: TestKernel = undefined;
    try t.init(
        \\{"tool":"bash","input":{"command":"echo hi","write_paths":"[\"/\"]"}}
        \\{"tool":"write","input":{"path":"data.json","content":"{\"keep\":\"string\"}"}}
        \\{"tool":"agent","input":{"task":"summarize","output_schema":"{\"type\":\"object\",\"properties\":{\"ok\":{\"type\":\"boolean\"}}}"}}
        \\{"agent":"general","text":"{\"ok\":true}"}
        \\{"text":"done"}
    , .{ .mode = .yolo });
    defer t.deinit();
    const k = t.k;
    const sid = try k.newSession(t.a());
    const res = agent.prompt(k, t.a(), sid, "go");
    try testing.expectEqualStrings("end_turn", res.stop_reason);

    const results = try t.payloads(sid, "tool_result");
    try testing.expectEqual(@as(usize, 3), results.len);
    // 1) bash write_paths "/" was coerced from a JSON string to an array BEFORE gate.check,
    //    so gate.check caught and denied it as covering a guarded root.
    const r0 = try json.parse(t.a(), results[0]);
    try testing.expect(json.boolean(r0, "is_error"));
    try testing.expect(std.mem.find(u8, json.str(r0, "content"), "write_paths") != null);
    // 2) write.content remained an unaltered JSON string.
    const r1 = try json.parse(t.a(), results[1]);
    try testing.expect(!json.boolean(r1, "is_error"));
    var buf: [64]u8 = undefined;
    const written = try t.tmp.dir.readFile(k.io, "data.json", &buf);
    try testing.expectEqualStrings("{\"keep\":\"string\"}", written);
    // 3) agent.output_schema was coerced from a JSON string to an object, not double-encoded.
    const r2 = try json.parse(t.a(), results[2]);
    try testing.expect(!json.boolean(r2, "is_error"));
    const children = try k.store.children(t.a(), sid);
    try testing.expectEqual(@as(usize, 1), children.len);
    const agent_schema = dispatch.toolSchema(k, t.a(), "agent", .{}).?;
    const agent_coerced = try dispatch.coerceInput(t.a(), agent_schema, try json.parse(t.a(), "{\"task\":\"t\",\"output_schema\":\"{\\\"type\\\":\\\"object\\\"}\"}"));
    try testing.expect(agent_coerced.changed);
    try testing.expect(json.get(agent_coerced.value, "output_schema").? == .object);
}

test "the question tool asks the client and returns its answers" {
    var t: TestKernel = undefined;
    try t.init(
        \\{"tool":"question","input":{"questions":[{"header":"Framework","question":"Which router should I use?","options":[{"label":"Add router","description":"Install and wire it"},{"label":"File router","description":"Keep routes in files"}],"multiple":false}]}}
        \\{"text":"done"}
    , .{});
    defer t.deinit();
    const k = t.k;
    const Client = struct {
        got: bool = false,
        header: [32]u8 = undefined,
        header_len: usize = 0,
        option: [32]u8 = undefined,
        option_len: usize = 0,
        fn ask(c: *@This(), kk: *Kernel, q: Kernel.AskQuestion) void {
            c.got = true;
            const item = q.questions[0];
            c.header_len = @min(item.header.len, c.header.len);
            @memcpy(c.header[0..c.header_len], item.header[0..c.header_len]);
            const label = item.options[0].label;
            c.option_len = @min(label.len, c.option.len);
            @memcpy(c.option[0..c.option_len], label[0..c.option_len]);
            // a blocking client answers from inside the callback
            kk.answerQuestion(q.id, "{\"answers\":[[\"Add router\"]]}");
        }
    };
    var client: Client = .{};
    k.questioner = .init(&client, Client.ask, null);
    const sid = try k.newSession(t.a());
    const res = agent.prompt(k, t.a(), sid, "go");
    try testing.expectEqualStrings("end_turn", res.stop_reason);
    try testing.expect(client.got);
    try testing.expectEqualStrings("Framework", client.header[0..client.header_len]);
    try testing.expectEqualStrings("Add router", client.option[0..client.option_len]);
    try testing.expectEqual(@as(usize, 0), k.question_asks.items.len);
    try testing.expect(!k.questionPending(1));

    const results = try t.payloads(sid, "tool_result");
    try testing.expectEqual(@as(usize, 1), results.len);
    const r0 = try json.parse(t.a(), results[0]);
    try testing.expect(!json.boolean(r0, "is_error"));
    try testing.expectEqualStrings(
        "User has answered your questions: \"Which router should I use?\"=\"Add router\". You can now continue with the user's answers in mind.",
        json.str(r0, "content"),
    );
}

test "the question tool refuses when no client can answer" {
    var t: TestKernel = undefined;
    try t.init(
        \\{"tool":"question","input":{"questions":[{"header":"Framework","question":"Which router should I use?","options":[{"label":"Add router","description":"Install and wire it"}]}]}}
        \\{"text":"done"}
    , .{});
    defer t.deinit();
    const k = t.k;
    try testing.expect(k.questioner == null);
    const sid = try k.newSession(t.a());
    const res = agent.prompt(k, t.a(), sid, "go");
    // no dialog and no wait: the call fails, the turn carries on
    try testing.expectEqualStrings("end_turn", res.stop_reason);
    const results = try t.payloads(sid, "tool_result");
    try testing.expectEqual(@as(usize, 1), results.len);
    const r0 = try json.parse(t.a(), results[0]);
    try testing.expect(json.boolean(r0, "is_error"));
    try testing.expectEqualStrings("no client can answer questions in this mode", json.str(r0, "content"));
    try testing.expectEqual(@as(usize, 0), k.question_asks.items.len);
}

test "a steer reaches the running turn's next request" {
    var t: TestKernel = undefined;
    // the first answer takes 250 ms: the steer lands while it is in flight
    try t.init(
        \\{"text":"starting","tool":"bash","input":{"command":"echo hi"},"delay_ms":250}
        \\{"text":"done"}
    , .{ .record = true });
    defer t.deinit();
    const k = t.k;
    const sid = try k.newSession(t.a());
    const Ctx = struct {
        turn: ?*Turn = null,
        done: bool = false,
        fn finished(c: *@This(), _: *Kernel, _: Kernel.Result) void {
            c.done = true;
            c.turn.?.destroy();
        }
    };
    var ctx: Ctx = .{};
    ctx.turn = try agent.startPrompt(k, .{ .sid = sid, .text = "first message" }, .init(&ctx, Ctx.finished));
    k.pumpFor(80);
    try testing.expect(k.runningTurns() == 1);
    try testing.expect(Kernel.steer(k, t.a(), sid, "also check the tests", .null));
    _ = k.pumpUntil(&ctx.done);
    try testing.expectEqual(@as(usize, 0), k.runningTurns());

    // one prompt, one steer, two assistant steps: no second turn
    try testing.expectEqual(@as(usize, 1), (try t.payloads(sid, "user")).len);
    try testing.expectEqual(@as(usize, 1), (try t.payloads(sid, "steer")).len);
    try testing.expectEqual(@as(usize, 2), (try t.payloads(sid, "assistant")).len);
    const st = try json.parse(t.a(), (try t.payloads(sid, "steer"))[0]);
    try testing.expectEqualStrings("also check the tests", json.str(st, "text"));

    // the second request carries the steer, the first one cannot
    const rec = @import("util.zig").readFile(t.a(), k.io, try std.fs.path.join(t.a(), &.{ t.cwd, "mock.rec" }), 1 << 20) orelse return error.NoRecord;
    var it = std.mem.splitScalar(u8, std.mem.trimEnd(u8, rec, "\n"), '\n');
    const first = it.next() orelse return error.NoRecord;
    const second = it.next() orelse return error.NoRecord;
    try testing.expect(std.mem.find(u8, first, "also check the tests") == null);
    try testing.expect(std.mem.find(u8, second, "also check the tests") != null);
    // the steer is not a prompt of its own
    try testing.expect(std.mem.find(u8, second, "first message") != null);

    // the turn is over: there is nothing left to steer
    try testing.expect(!Kernel.steer(k, t.a(), sid, "too late", .null));
}

test "a steered inbox row is promoted at the next step boundary" {
    var t: TestKernel = undefined;
    try t.init(
        \\{"text":"starting","tool":"bash","input":{"command":"echo hi"},"delay_ms":250}
        \\{"text":"done"}
    , .{ .record = true });
    defer t.deinit();
    const k = t.k;
    const sid = try k.newSession(t.a());
    const Ctx = struct {
        turn: ?*Turn = null,
        done: bool = false,
        fn finished(c: *@This(), _: *Kernel, _: Kernel.Result) void {
            c.done = true;
            c.turn.?.destroy();
        }
    };
    var ctx: Ctx = .{};
    ctx.turn = try agent.startPrompt(k, .{ .sid = sid, .text = "first message" }, .init(&ctx, Ctx.finished));
    k.pumpFor(80);
    try testing.expect(k.runningTurns() == 1);
    // Pending steer: no steer event until the boundary.
    _ = try inbox.add(k.io, k.store.db, t.a(), sid, "", "steer", "{\"text\":\"from the inbox\"}", 1);
    try testing.expectEqual(@as(usize, 0), (try t.payloads(sid, "steer")).len);
    _ = k.pumpUntil(&ctx.done);
    try testing.expectEqual(@as(usize, 0), k.runningTurns());
    // Delivered once, at the boundary after the tool result, not as a new turn.
    const kinds = try k.store.allEvents(t.a(), sid);
    var order: [16][]const u8 = undefined;
    var n: usize = 0;
    for (kinds) |ev| {
        if (n < order.len) {
            order[n] = ev.kind;
            n += 1;
        }
    }
    try testing.expect(n >= 5);
    try testing.expectEqualStrings("user", order[0]);
    try testing.expectEqualStrings("steer", order[n - 2]);
    try testing.expectEqualStrings("assistant", order[n - 1]);
    try testing.expectEqual(@as(usize, 1), (try t.payloads(sid, "user")).len);
    try testing.expectEqual(@as(usize, 1), (try t.payloads(sid, "steer")).len);
    try testing.expectEqual(@as(usize, 0), (try inbox.list(k.store.db, t.a(), sid)).len);
    const st = try json.parse(t.a(), (try t.payloads(sid, "steer"))[0]);
    try testing.expectEqualStrings("from the inbox", json.str(st, "text"));
    const rec = @import("util.zig").readFile(t.a(), k.io, try std.fs.path.join(t.a(), &.{ t.cwd, "mock.rec" }), 1 << 20) orelse return error.NoRecord;
    var it = std.mem.splitScalar(u8, std.mem.trimEnd(u8, rec, "\n"), '\n');
    const first = it.next() orelse return error.NoRecord;
    const second = it.next() orelse return error.NoRecord;
    try testing.expect(std.mem.find(u8, first, "from the inbox") == null);
    try testing.expect(std.mem.find(u8, second, "from the inbox") != null);
}

test "a steer appended while tools run keeps the tool results first" {
    // A steer lands after the assistant turn and before its results; providers
    // want tool_result blocks first in a user message.
    const events = [_]Store.Event{
        .{ .id = "e1", .session_id = "s1", .kind = "user", .payload = "{\"text\":\"go\"}" },
        .{ .id = "e2", .parent_id = "e1", .session_id = "s1", .kind = "assistant", .payload = "{\"content\":[{\"type\":\"tool_use\",\"id\":\"t1\",\"name\":\"bash\",\"input\":{}}],\"stop_reason\":\"tool_use\",\"model\":\"mock\"}" },
        .{ .id = "e3", .parent_id = "e2", .session_id = "s1", .kind = "steer", .payload = "{\"text\":\"ALSO: use the tests\"}" },
        .{ .id = "e4", .parent_id = "e3", .session_id = "s1", .kind = "tool_result", .payload = "{\"tool_use_id\":\"t1\",\"name\":\"bash\",\"content\":\"ok\"}" },
    };
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const msgs = try agent.buildMessages(a, &events);
    const items = json.items(msgs);
    try testing.expectEqual(@as(usize, 3), items.len);
    const last = items[2];
    try testing.expectEqualStrings("user", json.str(last, "role"));
    const blocks = json.arr(last, "content");
    try testing.expectEqualStrings("tool_result", json.str(blocks[0], "type"));
    const all = try json.stringify(a, last);
    try testing.expect(std.mem.find(u8, all, "ALSO: use the tests") != null);
}

test "purposeOf takes the first clause of a description" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try testing.expectEqualStrings("Count words in text", try dispatch.purposeOf(a, "Count words in text. Extra detail."));
    try testing.expectEqualStrings("Run async JS in an isolated sandbox", try dispatch.purposeOf(a, "Run async JS in an isolated sandbox (no fs/net)."));
    for (dispatch.deferred_core) |d| {
        const def = try json.parse(a, d.schema);
        const desc = json.str(def, "description");
        try testing.expect(desc.len > 0);
        const purpose = try dispatch.purposeOf(a, desc);
        try testing.expect(purpose.len > 0 and purpose.len <= dispatch.max_purpose + 3);
    }
}

test "the system prompt lists every active tool; plugins, MCP and shell readers are in the list" {
    var t: TestKernel = undefined;
    try t.init("{\"text\":\"ok\"}\n", .{});
    defer t.deinit();
    const k = t.k;
    const a = t.a();
    var diag: Kernel.Diagnostic = .{};
    try @import("plane/plane.zig").start(k, &diag);
    const sid = try k.newSession(a);
    const scope = try Scope.create(k, .{ .sid = sid });
    defer scope.release();
    const prompt = try agent.systemPrompt(k, a, scope);
    const head = std.mem.find(u8, prompt, "Tools in this request (call them directly):") orelse return error.NoToolCatalog;
    const tail = std.mem.findPos(u8, prompt, head, "\n\nMCP tools are listed").?;
    const catalog = prompt[head..tail];
    const list = try agent.activeTools(k, a, scope, &.{});
    const has = struct {
        fn f(items: []const json.Value, name: []const u8) bool {
            for (items) |item| if (std.mem.eql(u8, json.str(item, "name"), name)) return true;
            return false;
        }
    }.f;
    for (json.items(list)) |item| {
        const name = json.str(item, "name");
        try testing.expect(has(json.items(list), name));
        try testing.expect(std.mem.find(u8, catalog, name) != null);
    }
    for (dispatch.inline_core) |d| try testing.expect(has(json.items(list), d.name));
    for (dispatch.deferred_core) |d| try testing.expect(has(json.items(list), d.name));
}

test "activeTools drops tools the scope allowlist, read-only mode or network setting blocks" {
    var t: TestKernel = undefined;
    try t.init("{\"text\":\"ok\"}\n", .{});
    defer t.deinit();
    const k = t.k;
    const a = t.a();
    var diag: Kernel.Diagnostic = .{};
    try @import("plane/plane.zig").start(k, &diag);
    const sid = try k.newSession(a);
    const names = struct {
        fn f(items: []const json.Value, name: []const u8) bool {
            for (items) |item| if (std.mem.eql(u8, json.str(item, "name"), name)) return true;
            return false;
        }
    }.f;

    const allow: []const []const u8 = &.{ "read", "write", "web_fetch", "bash_output", "grep" };
    const restricted = try Scope.create(k, .{ .sid = sid, .policy = .{ .tools = allow } });
    defer restricted.release();
    const rlist = try agent.activeTools(k, a, restricted, &.{});
    for ([_][]const u8{ "read", "write", "web_fetch", "bash_output", "grep" }) |n| try testing.expect(names(json.items(rlist), n));
    for ([_][]const u8{ "edit", "bash", "glob", "question" }) |n| try testing.expect(!names(json.items(rlist), n));

    const read_only = try Scope.create(k, .{ .sid = sid, .policy = .{ .ceiling = .read_only } });
    defer read_only.release();
    const ro = try agent.activeTools(k, a, read_only, &.{});
    try testing.expect(names(json.items(ro), "read"));
    try testing.expect(!names(json.items(ro), "write"));
    try testing.expect(!names(json.items(ro), "bash"));

    const offline = try Scope.create(k, .{ .sid = sid, .policy = .{ .network = false } });
    defer offline.release();
    const off = try agent.activeTools(k, a, offline, &.{});
    try testing.expect(!names(json.items(off), "web_fetch"));
    try testing.expect(!names(json.items(off), "web_search"));
    try testing.expect(names(json.items(off), "read"));
}

test "skill and session_rename run through dispatch; a deny rule blocks the skill" {
    var t: TestKernel = undefined;
    try t.init("{\"text\":\"ok\"}\n", .{});
    defer t.deinit();
    const k = t.k;
    const a = t.a();
    const io = t.threaded.io();

    const sk = ".oi/skills/demo/SKILL.md";
    try t.tmp.dir.createDirPath(io, ".oi/skills/demo");
    try t.tmp.dir.writeFile(io, .{ .sub_path = sk, .data = "---\nname: demo\ndescription: test skill\n---\nSECRET SKILL BODY\n" });
    k.skills.load(k);
    try testing.expect(k.skills.find("demo") != null);
    try testing.expect(!dispatch.isDeferredCore("skill"));
    try testing.expect(!dispatch.isDeferredCore("session_rename"));
    try testing.expect(dispatch.isDeferredCore("bash_output"));

    const sid = try k.newSession(a);
    const scope = try Scope.create(k, .{ .sid = sid });
    defer scope.release();

    const Got = struct {
        done: bool = false,
        ok: bool = false,
        buf: [2048]u8 = undefined,
        len: usize = 0,

        fn f(g: *@This(), _: *Kernel, r: Kernel.Result) void {
            g.ok = r.ok;
            g.len = @min(r.text.len, g.buf.len);
            @memcpy(g.buf[0..g.len], r.text[0..g.len]);
            g.done = true;
        }
        fn text(g: *const @This()) []const u8 {
            return g.buf[0..g.len];
        }
    };

    // a deny rule is decided before the skill is read
    try k.cfg.permissions.add(a, try rules.parse(.deny, "skill(demo)"));
    var denied: Got = .{};
    dispatch.start(k, .{ .scope = scope }, "skill", try json.parse(a, "{\"name\":\"demo\"}"), .init(&denied, Got.f));
    try testing.expect(k.pumpUntil(&denied.done));
    const dv = try json.parse(a, denied.text());
    try testing.expect(json.boolean(dv, "is_error"));
    try testing.expect(std.mem.find(u8, json.str(dv, "content"), "permission denied") != null);
    try testing.expect(std.mem.find(u8, json.str(dv, "content"), "SECRET SKILL BODY") == null);

    try testing.expect(k.cfg.permissions.remove(.deny, "skill(demo)"));
    var loaded: Got = .{};
    dispatch.start(k, .{ .scope = scope }, "skill", try json.parse(a, "{\"name\":\"demo\"}"), .init(&loaded, Got.f));
    try testing.expect(k.pumpUntil(&loaded.done));
    const lv = try json.parse(a, loaded.text());
    try testing.expect(!json.boolean(lv, "is_error"));
    try testing.expect(std.mem.find(u8, json.str(lv, "content"), "Loaded skill \"demo\".") != null);
    try testing.expect(std.mem.find(u8, json.str(lv, "content"), "SECRET SKILL BODY") != null);

    var renamed: Got = .{};
    dispatch.start(k, .{ .scope = scope }, "session_rename", try json.parse(a, "{\"title\":\"Dispatched\"}"), .init(&renamed, Got.f));
    try testing.expect(k.pumpUntil(&renamed.done));
    const rv = try json.parse(a, renamed.text());
    try testing.expect(!json.boolean(rv, "is_error"));
    try testing.expect(std.mem.find(u8, json.str(rv, "content"), "Renamed session") != null);
    try testing.expectEqualStrings("Dispatched", (try k.store.getSession(a, sid)).?.title);
}
