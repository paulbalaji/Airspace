const std = @import("std");
const Planner = @import("visibility.zig").Planner;
const fixed = @import("restricted.zig").zones;
const events = @import("metro.zig").events;
const closed = Planner(&(fixed ++ events), 100);
const index = closed.index;

// Metal reads the masks as uint4 in least-significant word first order.
// Edge order is significant: nearest() keeps the last hit on ties.
const Axis = extern struct {
    near: [128]u128 = @splat(0),
    starts: [128]u128 = @splat(0),
    ends: [128]u128 = @splat(0),

    fn build(comptime axis: []const u8) Axis {
        var table = Axis{};
        for (&table.near, @field(index, axis)) |*mask, bits| mask.* = bits;
        for (index.edges, 0..) |edge, i| {
            const a = @field(edge.a, axis);
            const b = @field(edge.b, axis);
            const bit = @as(u128, 1) << i;
            table.starts[closed.band(@min(a, b))] |= bit;
            table.ends[closed.band(@max(a, b))] |= bit;
        }
        // A segment can hit an edge only if it starts before the edge
        // ends and ends after the edge starts, on both axes.
        for (1..128) |i| {
            table.starts[i] |= table.starts[i - 1];
            table.ends[127 - i] |= table.ends[128 - i];
        }
        return table;
    }
};

const Geometry = extern struct {
    edges: [128][4]f32 = @splat(@splat(0)),
    permanent: u128,
    x: Axis,
    z: Axis,
};

pub const data = blk: {
    @setEvalBranchQuota(50000);
    if (index.edges.len > 128 or @sizeOf(Geometry) != 14352)
        @compileError("Check the batch.metal geometry layout");
    const count = Planner(&fixed, 100).index.edges.len;
    var geometry = Geometry{
        .permanent = std.math.maxInt(@Int(.unsigned, count)),
        .x = Axis.build("x"),
        .z = Axis.build("z"),
    };
    for (index.edges, 0..) |edge, i| {
        geometry.edges[i] = .{ edge.a.x, edge.a.z, edge.b.x, edge.b.z };
    }
    break :blk geometry;
};

test "Metal edge masks cover each 256 m band in planner order" {
    const radius = @import("repulsion.zig").influence;
    var i: usize = 0;
    for (fixed ++ events, 0..) |zone, j| {
        var a = zone[zone.len - 1];
        for (zone) |b| {
            const bit = @as(u128, 1) << @intCast(i);
            try std.testing.expectEqual(j < fixed.len, data.permanent & bit != 0);
            try std.testing.expectEqual([4]f32{ a.x, a.z, b.x, b.z }, data.edges[i]);
            inline for (.{ "x", "z" }) |axis| {
                const table = &@field(data, axis);
                const lo = @min(@field(a, axis), @field(b, axis));
                const hi = @max(@field(a, axis), @field(b, axis));
                for (0..128) |k| {
                    const start = (@as(f32, @floatFromInt(k)) - 64) * 256;
                    const end = start + 256;
                    try std.testing.expectEqual(lo < end, table.starts[k] & bit != 0);
                    try std.testing.expectEqual(hi >= start, table.ends[k] & bit != 0);
                    try std.testing.expectEqual(lo - radius < end and hi + radius >= start, table.near[k] & bit != 0);
                }
            }
            i += 1;
            a = b;
        }
    }
}
