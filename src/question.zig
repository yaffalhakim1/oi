//! The `question` tool: the agent asks the user one or more multiple-choice
//! questions and waits for the answers. The client owns the dialog; this
//! module validates the call, hands it to the kernel's Questioner, and turns
//! the client's answer document into the one line the model reads.

const std = @import("std");
const Allocator = std.mem.Allocator;
const json = @import("json.zig");
const util = @import("util.zig");
const Kernel = @import("Kernel.zig");
const dispatch = @import("dispatch.zig");

pub const name = "question";

/// The refusal when the kernel has no client that can show the dialog.
pub const no_client = Kernel.no_question_client;

pub const schema =
    \\{"name":"question","description":"Ask the user one or more multiple-choice questions and wait for the answers. Use it when a decision is theirs to make: which framework, which file, which direction to take. A free-form answer is always available in addition to the listed options, so never list an option that only says the user may type their own answer. Set multiple to true to allow more than one choice. Several questions are asked in order; if the user dismisses them, stop and ask again only if you must.","input_schema":{"type":"object","properties":{"questions":{"type":"array","minItems":1,"items":{"type":"object","properties":{"header":{"type":"string","description":"very short label, at most 30 characters"},"question":{"type":"string","description":"the complete question"},"options":{"type":"array","items":{"type":"object","properties":{"label":{"type":"string","description":"display text, 1-5 words"},"description":{"type":"string","description":"explanation of the choice"}},"required":["label","description"]}},"multiple":{"type":"boolean","description":"allow selecting multiple choices"}},"required":["header","question","options"]}},"required":["questions"]}}}
;

/// The tool call's one-line preview next to the call in a transcript.
pub fn preview(a: Allocator, input: json.Value) []const u8 {
    const list = json.arr(input, "questions");
    if (list.len == 0) return "";
    const header = json.str(list[0], "header");
    const text = util.firstLine(json.str(list[0], "question"), 120);
    return std.fmt.allocPrint(a, "{s} · {s}{s}", .{ header, text, if (list.len > 1) " (+)" else "" }) catch text;
}

const Invalid = error{Invalid};

/// Copies the call's questions into `a`, so they outlive the tool input.
fn parseQuestions(a: Allocator, input: json.Value) error{ Invalid, OutOfMemory }![]const Kernel.Question {
    const raw = json.arr(input, "questions");
    if (raw.len == 0) return error.Invalid;
    const out = try a.alloc(Kernel.Question, raw.len);
    for (raw, 0..) |r, i| {
        const header = json.str(r, "header");
        const text = json.str(r, "question");
        if (header.len == 0 or text.len == 0) return error.Invalid;
        const opts = try a.alloc(Kernel.QuestionOption, json.arr(r, "options").len);
        for (json.arr(r, "options"), 0..) |o, j| {
            const label = json.str(o, "label");
            if (label.len == 0) return error.Invalid;
            opts[j] = .{
                .label = try a.dupe(u8, label),
                .description = try a.dupe(u8, json.str(o, "description")),
            };
        }
        out[i] = .{
            .header = try a.dupe(u8, header),
            .question = try a.dupe(u8, text),
            .options = opts,
            .multiple = json.boolean(r, "multiple"),
        };
    }
    return out;
}

/// "answers" from the client's document: one string list per question.
fn parseAnswers(a: Allocator, v: json.Value, n: usize) Allocator.Error![]const []const []const u8 {
    const raw = json.arr(v, "answers");
    const out = try a.alloc([]const []const u8, n);
    for (out, 0..) |*slot, i| {
        slot.* = &.{};
        if (i >= raw.len) continue;
        const inner = json.items(raw[i]);
        const list = try a.alloc([]const u8, inner.len);
        var len: usize = 0;
        for (inner) |x| {
            const s = json.asStr(x) orelse continue;
            if (s.len == 0) continue;
            list[len] = s;
            len += 1;
        }
        slot.* = list[0..len];
    }
    return out;
}

/// The model-facing line for `answers` (mirrors OpenCode's wording).
/// A question with no answer reads `Unanswered`.
pub fn answerLine(a: Allocator, questions: []const Kernel.Question, answers: []const []const []const u8) Allocator.Error![]const u8 {
    var b: std.ArrayList(u8) = .empty;
    try b.appendSlice(a, "User has answered your questions: ");
    for (questions, 0..) |q, i| {
        if (i > 0) try b.appendSlice(a, ", ");
        const got: []const []const u8 = if (i < answers.len) answers[i] else &.{};
        try b.print(a, "\"{s}\"=\"", .{q.question});
        if (got.len == 0) {
            try b.appendSlice(a, "Unanswered");
        } else {
            for (got, 0..) |x, j| {
                if (j > 0) try b.appendSlice(a, ", ");
                try b.appendSlice(a, x);
            }
        }
        try b.append(a, '"');
    }
    try b.appendSlice(a, ". You can now continue with the user's answers in mind.");
    return b.toOwnedSlice(a);
}

/// One question call between its start and the client's answer.
const Pending = struct {
    cont: Kernel.Cont,
    arena: std.heap.ArenaAllocator,
    sid: []const u8 = "",
    questions: []const Kernel.Question = &.{},
};

/// Runs a `question` call. The turn pauses until the client answers; a kernel
/// without a questioner fails the call at once (no dialog, no answer).
pub fn start(k: *Kernel, dc: dispatch.Ctx, input: json.Value, cont: Kernel.Cont) void {
    if (k.questioner == null) return k.complete(cont, .failure(no_client));
    const st = k.gpa.create(Pending) catch return k.complete(cont, .failure("out of memory"));
    st.* = .{ .cont = cont, .arena = .init(k.gpa) };
    const a = st.arena.allocator();
    st.questions = parseQuestions(a, input) catch |e| {
        st.arena.deinit();
        k.gpa.destroy(st);
        return k.complete(cont, .failure(switch (e) {
            error.Invalid => "questions must be a non-empty array of {header, question, options}",
            error.OutOfMemory => "out of memory",
        }));
    };
    st.sid = a.dupe(u8, dc.scope.sid) catch "";
    k.requestQuestion(dc.scope, dc.call_id, st.questions, .init(st, answered));
}

fn answered(st: *Pending, k: *Kernel, r: Kernel.Result) void {
    var scratch: std.heap.ArenaAllocator = .init(k.gpa);
    defer scratch.deinit();
    const a = scratch.allocator();
    const cont = st.cont;
    const questions = st.questions;
    const sid = st.sid;
    defer {
        st.arena.deinit();
        k.gpa.destroy(st);
    }
    if (!r.ok) return cont.run(k, .failure(r.text));
    const v = json.parseOrNull(a, r.text) orelse json.emptyObject();
    if (json.boolean(v, "dismiss")) {
        const msg = json.str(v, "message");
        // A dismissal with feedback is ordinary model-facing input; a silent
        // one ends the step, so the agent stops instead of guessing.
        if (msg.len > 0) return cont.run(k, .failure(msg));
        _ = k.cancelSession(sid);
        return cont.run(k, .failure("the user dismissed the question"));
    }
    const answers = parseAnswers(a, v, questions.len) catch return cont.run(k, .failure("out of memory"));
    const line = answerLine(a, questions, answers) catch return cont.run(k, .failure("out of memory"));
    cont.run(k, .success(line));
}

test answerLine {
    const a = std.testing.allocator;
    const qs = [_]Kernel.Question{
        .{ .header = "Framework", .question = "Which router should I use?", .options = &.{} },
    };
    const one = [_][]const []const u8{&.{"Add router"}};
    const line = try answerLine(a, &qs, &one);
    defer a.free(line);
    try std.testing.expectEqualStrings(
        "User has answered your questions: \"Which router should I use?\"=\"Add router\". You can now continue with the user's answers in mind.",
        line,
    );

    // several questions: pairs joined with ", ", an empty answer reads Unanswered
    const two = [_]Kernel.Question{
        .{ .header = "A", .question = "First?", .options = &.{} },
        .{ .header = "B", .question = "Second?", .options = &.{}, .multiple = true },
    };
    const both = [_][]const []const u8{ &.{ "x", "y" }, &.{} };
    const line2 = try answerLine(a, &two, &both);
    defer a.free(line2);
    try std.testing.expectEqualStrings(
        "User has answered your questions: \"First?\"=\"x, y\", \"Second?\"=\"Unanswered\". You can now continue with the user's answers in mind.",
        line2,
    );
}

test "parseQuestions rejects a bad list" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try std.testing.expectError(error.Invalid, parseQuestions(a, try json.parse(a, "{\"questions\":[]}")));
    try std.testing.expectError(error.Invalid, parseQuestions(a, try json.parse(a, "{\"questions\":[{\"header\":\"\",\"question\":\"hi\",\"options\":[]}]}")));
    try std.testing.expectError(error.Invalid, parseQuestions(a, try json.parse(a, "{\"questions\":[{\"header\":\"H\",\"question\":\"\",\"options\":[]}]}")));

    const got = try parseQuestions(a, try json.parse(a,
        \\{"questions":[{"header":"Framework","question":"Which router should I use?","options":[{"label":"Add router","description":"Install and wire it"}],"multiple":false}]}
    ));
    try std.testing.expectEqual(@as(usize, 1), got.len);
    try std.testing.expectEqualStrings("Framework", got[0].header);
    try std.testing.expectEqualStrings("Add router", got[0].options[0].label);
    try std.testing.expectEqualStrings("Install and wire it", got[0].options[0].description);
    try std.testing.expect(!got[0].multiple);
}

test "the tool definition parses" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const def = try json.parse(a, schema);
    try std.testing.expectEqualStrings(name, json.str(def, "name"));
    try std.testing.expect(json.get(def, "input_schema") != null);
}
