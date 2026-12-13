//! Flowchart syntax: the fenced text becomes a node/edge graph.
//!
//! Parsing lives apart from layout so a change to one cannot break the other.
//! The graph borrows its label slices from the fence body, which must outlive
//! it; `mermaid.zig` keeps that body alive for the whole render.

const std = @import("std");
const m = @import("mermaid.zig");
const Allocator = std.mem.Allocator;

/// One node. A node is created by its first mention, so `A` alone is legal and
/// a later `A[Label]` refines it.
pub const Node = m.Node;
pub const Edge = m.Edge;

pub const Graph = struct {
    a: Allocator,
    dir: m.Dir = .td,
    nodes: std.ArrayList(Node) = .empty,
    edges: std.ArrayList(Edge) = .empty,

    fn nodeIndex(g: *Graph, id: []const u8) Allocator.Error!u16 {
        for (g.nodes.items, 0..) |n, i| {
            if (std.mem.eql(u8, n.id, id)) return @intCast(i);
        }
        try g.nodes.append(g.a, .{ .id = id, .label = id });
        return @intCast(g.nodes.items.len - 1);
    }
};

/// Layer assignment plus the node order inside each layer.
pub const Plan = struct {
    layers: []std.ArrayList(u16),
    layer_of: []u16,
};

const Statement = struct {
    style: m.Style,
    op: []const u8,
};

fn parseDir(header: []const u8) m.Dir {
    var it = std.mem.tokenizeAny(u8, header, " \t;");
    _ = it.next() orelse return .td;
    const dir = it.next() orelse return .td;
    if (std.mem.eql(u8, dir, "LR")) return .lr;
    if (std.mem.eql(u8, dir, "RL")) return .rl;
    if (std.mem.eql(u8, dir, "TB")) return .tb;
    return .td;
}

fn isDirective(line: []const u8) bool {
    const words = [_][]const u8{
        "subgraph",  "end",   "direction", "style",    "classDef", "class",
        "linkStyle", "click", "link",      "acctitle", "accTitle", "accDescr",
    };
    var it = std.mem.tokenizeAny(u8, line, " \t");
    const first = it.next() orelse return true;
    for (words) |w| {
        if (std.mem.eql(u8, first, w)) return true;
    }
    return false;
}

fn isIdChar(c: u8) bool {
    return std.ascii.isAlphanumeric(c) or c == '_' or c == '.';
}

fn skipSpace(s: []const u8, i: *usize) void {
    while (i.* < s.len and (s[i.*] == ' ' or s[i.*] == '\t')) i.* += 1;
}

fn parseArrow(s: []const u8, i: *usize) ?Statement {
    const table = [_]Statement{
        .{ .op = "-.->", .style = .dotted },
        .{ .op = "==>", .style = .thick },
        .{ .op = "-->", .style = .solid },
        .{ .op = "---", .style = .plain },
        .{ .op = "--", .style = .plain },
    };
    for (table) |t| {
        if (std.mem.startsWith(u8, s[i.*..], t.op)) {
            i.* += t.op.len;
            return t;
        }
    }
    return null;
}

fn parseNode(g: *Graph, s: []const u8, i: *usize) Allocator.Error!?u16 {
    skipSpace(s, i);
    const start = i.*;
    while (i.* < s.len and isIdChar(s[i.*])) i.* += 1;
    if (i.* == start) return null;
    const idx = try g.nodeIndex(s[start..i.*]);
    if (i.* < s.len) {
        const open = s[i.*];
        const close: u8 = switch (open) {
            '[' => ']',
            '(' => ')',
            '{' => '}',
            else => 0,
        };
        if (close != 0) {
            const end = std.mem.findScalarPos(u8, s, i.* + 1, close) orelse return idx;
            const label = std.mem.trim(u8, s[i.* + 1 .. end], " \t\"'");
            if (label.len > 0) {
                g.nodes.items[idx].label = label;
                g.nodes.items[idx].shape = switch (open) {
                    '(' => .round,
                    '{' => .diamond,
                    else => .rect,
                };
            }
            i.* = end + 1;
        }
    }
    return idx;
}

fn parseStatement(g: *Graph, s: []const u8) Allocator.Error!void {
    var i: usize = 0;
    const first = (try parseNode(g, s, &i)) orelse return;
    var from = first;
    while (true) {
        skipSpace(s, &i);
        if (i >= s.len) break;
        const st = parseArrow(s, &i) orelse break;
        var style = st.style;
        var label: []const u8 = "";
        skipSpace(s, &i);
        if (i < s.len and s[i] == '|') {
            const end = std.mem.findScalarPos(u8, s, i + 1, '|') orelse break;
            label = std.mem.trim(u8, s[i + 1 .. end], " \t");
            i = end + 1;
        } else if (std.mem.eql(u8, st.op, "--")) {
            // `A -- text --> B`: the text sits inside the arrow.
            const end = std.mem.find(u8, s[i..], "-->") orelse break;
            label = std.mem.trim(u8, s[i .. i + end], " \t");
            style = .solid;
            i += end + 3;
        }
        skipSpace(s, &i);
        const to = (try parseNode(g, s, &i)) orelse break;
        try g.edges.append(g.a, .{ .from = from, .to = to, .label = label, .style = style });
        from = to;
    }
}

/// Reads a fence body. Null when it holds no node at all, or so many that
/// laying it out would cost more than the diagram is worth.
pub fn parse(a: Allocator, src: []const u8) Allocator.Error!?Graph {
    var g: Graph = .{ .a = a };
    var it = std.mem.splitScalar(u8, src, '\n');
    var seen_header = false;
    while (it.next()) |raw| {
        const line = std.mem.trim(u8, raw, " \t\r");
        if (line.len == 0 or std.mem.startsWith(u8, line, "%%")) continue;
        if (!seen_header) {
            seen_header = true;
            g.dir = parseDir(line);
            continue;
        }
        if (isDirective(line)) continue;
        var stmts = std.mem.splitScalar(u8, line, ';');
        while (stmts.next()) |raw_stmt| {
            const stmt = std.mem.trim(u8, raw_stmt, " \t");
            if (stmt.len == 0) continue;
            try parseStatement(&g, stmt);
        }
    }
    if (g.nodes.items.len == 0) return null;
    if (g.nodes.items.len > 400 or g.edges.items.len > 1200) return null;
    return g;
}

/// Longest-path layering. Edges that close a cycle are marked and left out of
/// the depth pass, otherwise the relax loop never settles.
pub fn plan(g: *Graph, a: Allocator) Allocator.Error!Plan {
    const n = g.nodes.items.len;
    try markBack(g, a);
    const layer_of = try a.alloc(u16, n);
    @memset(layer_of, 0);

    var rounds: usize = 0;
    while (rounds <= n) : (rounds += 1) {
        var changed = false;
        for (g.edges.items) |e| {
            if (e.back or e.from == e.to) continue;
            const want = layer_of[e.from] + 1;
            if (layer_of[e.to] < want) {
                layer_of[e.to] = want;
                changed = true;
            }
        }
        if (!changed) break;
    }

    var deepest: u16 = 0;
    for (layer_of) |l| deepest = @max(deepest, l);
    const layers = try a.alloc(std.ArrayList(u16), deepest + 1);
    for (layers) |*l| l.* = .empty;
    for (g.nodes.items, 0..) |_, i| try layers[layer_of[i]].append(a, @intCast(i));
    return .{ .layers = layers, .layer_of = layer_of };
}

fn markBack(g: *Graph, a: Allocator) Allocator.Error!void {
    const n = g.nodes.items.len;
    const state = try a.alloc(u8, n);
    @memset(state, 0);
    const Frame = struct { node: u16, ei: usize };
    var stack: std.ArrayList(Frame) = .empty;

    for (0..n) |root| {
        if (state[root] != 0) continue;
        state[root] = 1;
        try stack.append(a, .{ .node = @intCast(root), .ei = 0 });
        while (stack.items.len > 0) {
            const top = &stack.items[stack.items.len - 1];
            var descended = false;
            while (top.ei < g.edges.items.len) {
                const e = &g.edges.items[top.ei];
                if (e.from != top.node) {
                    top.ei += 1;
                    continue;
                }
                if (state[e.to] == 1) {
                    e.back = true;
                    top.ei += 1;
                    continue;
                }
                if (state[e.to] == 2) {
                    top.ei += 1;
                    continue;
                }
                const to = e.to;
                top.ei += 1;
                state[to] = 1;
                try stack.append(a, .{ .node = to, .ei = 0 });
                descended = true;
                break;
            }
            if (!descended and top.ei >= g.edges.items.len) {
                state[top.node] = 2;
                _ = stack.pop();
            }
        }
    }
}

/// An edge that does not sit between one layer and the next leaves the source
/// box and comes back through a feedback lane beside the diagram.
pub fn needsLane(p: *const Plan, e: Edge) bool {
    const from = p.layer_of[e.from];
    const to = p.layer_of[e.to];
    return to != from + 1;
}
