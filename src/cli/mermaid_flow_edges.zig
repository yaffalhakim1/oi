//! Edge routing: once the layout places the boxes, draw each line from one box
//! to another. Forward edges go straight into the next box; feedback edges take
//! a lane outside the graph so the two never share cells.

const std = @import("std");
const draw = @import("mermaid_canvas.zig");
const flow = @import("mermaid_flow.zig");
const Allocator = std.mem.Allocator;
const Canvas = draw.Canvas;
const Box = draw.Box;

/// Flowchart read top to bottom: edges enter the next box from above, and a
/// feedback edge leaves to the left and comes back into its target's side.
pub fn drawVertical(a: Allocator, cv: *Canvas, g: *flow.Graph, p: *const flow.Plan, boxes: []const Box) Allocator.Error!void {
    // Two feedback edges that leave one node would write their labels on the
    // same cell, so each one moves further right.
    const lane_out = try a.alloc(usize, boxes.len);
    @memset(lane_out, 0);

    var lane: usize = 0;
    for (g.edges.items) |e| {
        if (e.from == e.to) continue; // self loops are not drawn
        const src = boxes[e.from];
        const dst = boxes[e.to];
        const src_mid = src.x + (src.w - 1) / 2;
        const dst_mid = dst.x + (dst.w - 1) / 2;
        const src_bottom = src.y + 2;
        if (flow.needsLane(p, e)) {
            const lx = 1 + 2 * lane;
            lane += 1;
            // One row lower than a forward edge, so a node that also branches
            // right does not end in a four-way junction.
            const exit_row = src_bottom + 2;
            const enter_row = dst.y + 1;
            cv.bit(src_mid, src_bottom + 1, draw.U);
            cv.vline(src_mid, src_bottom + 1, exit_row);
            cv.hline(exit_row, src_mid, lx);
            cv.vline(lx, exit_row, enter_row);
            cv.hline(enter_row, lx, dst.x -| 1);
            if (e.style != .plain) cv.put(dst.x -| 1, enter_row, draw.arrow_right);
            if (e.label.len > 0) {
                const slot = lane_out[e.from];
                lane_out[e.from] += 1;
                cv.text(src_mid + 2 + 5 * slot, exit_row, e.label);
            }
            continue;
        }
        const arrow_row = dst.y -| 1;
        const turn_row = arrow_row - 1;
        const label_row = src_bottom + 1;
        if (src_mid == dst_mid) {
            cv.vline(src_mid, label_row, arrow_row - 1);
        } else {
            cv.vline(src_mid, label_row, turn_row);
            cv.hline(turn_row, src_mid, dst_mid);
            // Only the turn itself: the arrow sits in the next row, so a full
            // single-cell run would grow a stub upward.
            cv.bit(dst_mid, turn_row, draw.D);
        }
        if (e.style != .plain) cv.put(dst_mid, arrow_row, draw.arrow_down);
        if (e.label.len > 0) {
            // Between the two verticals: the space is free and two edges that
            // leave the same node land on different columns.
            const lx = if (src_mid == dst_mid) src_mid + 2 else (@min(src_mid, dst_mid) + @max(src_mid, dst_mid)) / 2;
            cv.text(lx, label_row, e.label);
        }
    }
}

/// Flowchart read left to right (or right to left): edges leave the side of one
/// box and enter the near side of the next, and feedback edges take a lane
/// below the graph. `lane_base` is the row where those lanes start.
pub fn drawHorizontal(cv: *Canvas, g: *flow.Graph, p: *const flow.Plan, boxes: []const Box, lane_base: usize) void {
    var lane: usize = 0;
    for (g.edges.items) |e| {
        if (e.from == e.to) continue;
        const src = boxes[e.from];
        const dst = boxes[e.to];
        const src_mid = src.y + 1;
        const dst_mid = dst.y + 1;
        if (flow.needsLane(p, e)) {
            const ly = lane_base + 1 + 2 * lane;
            lane += 1;
            const src_cx = src.x + (src.w - 1) / 2;
            const dst_cx = dst.x + (dst.w - 1) / 2;
            cv.bit(src_cx, src.y + 3, draw.U);
            cv.vline(src_cx, src.y + 4, ly);
            cv.hline(ly, src_cx, dst_cx);
            cv.vline(dst_cx, ly, dst.y + 4);
            if (e.style != .plain) cv.put(dst_cx, dst.y + 3, draw.arrow_up);
            if (e.label.len > 0) cv.text(src_cx + 2, ly + 1, e.label);
            continue;
        }
        // LR flows right, RL flows left: the entry and exit sides swap.
        const right = g.dir != .rl;
        if (src.x == 0 and !right) continue;
        const edge_x = if (right) src.x + src.w else src.x -| 1;
        const tip = if (right) dst.x -| 1 else dst.x + dst.w;
        const turn_x = if (right) @max(tip -| 1, edge_x + 1) else @min(tip + 1, edge_x -| 1);
        const stop = if (right) tip -| 1 else tip + 1;
        if (src_mid == dst_mid) {
            cv.hline(src_mid, edge_x, stop);
        } else {
            cv.hline(src_mid, edge_x, turn_x);
            cv.vline(turn_x, src_mid, dst_mid);
            cv.hline(dst_mid, turn_x, stop);
        }
        if (e.style != .plain) cv.put(tip, dst_mid, if (right) draw.arrow_right else draw.arrow_left);
        if (e.label.len > 0 and src_mid > 0) cv.text((edge_x + turn_x) / 2, src_mid - 1, e.label);
    }
}
