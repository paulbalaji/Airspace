const std = @import("std");
const testing = std.testing;
const sim = @import("sim.zig");
const scenario = @import("scenario.zig");
const history = @import("history.zig");
const metrics = @import("metrics.zig").metrics;

test "London uses two campuses with 15 drones each, original cadence and 359 minute observation horizon" {
    var model = sim.Thesis.start();
    try testing.expectEqual(2, sim.Thesis.hubs);
    try testing.expectEqual(360, history.minutes);
    try testing.expectEqual(scenario.campuses, model.depots[0..2].*);
    var counts = [_]usize{ 0, 0 };
    for (&model.drones) |*d| {
        try testing.expect(d.depot < 2);
        counts[d.depot] += 1;
        try testing.expectEqual(scenario.campuses[d.depot], d.pos);
        try testing.expectEqual(sim.State.idle, d.state);
    }
    try testing.expectEqual([_]usize{ 15, 15 }, counts);
    try testing.expectApproxEqAbs(@as(f32, 60.0 / 11.0), model.rate, 0.00001);
    for (0..39) |_| model.step(0.25);
    try testing.expectEqual(0, model.active());
    for (39..400) |_| model.step(0.25);
    try testing.expectEqual(10, model.requested);
    try testing.expect(model.active() > 0);
}

test "matched arrivals and conservation under all six scheduling policies" {
    try testing.expectEqual(6, sim.policies.len);
    var baseline: [2]usize = undefined;
    for (sim.policies, 0..) |policy, i| {
        var s = sim.Thesis.start();
        s.policy = policy;
        s.rate *= 3;
        for (0..2400) |_| s.step(0.25);
        try testing.expectEqual(164, s.requested);
        var outbound = [_]usize{ 0, 0 };
        for (&s.drones) |*d| {
            if (d.state == .outbound) outbound[d.depot] += 1;
        }
        var arrivals = [_]usize{ 0, 0 };
        const net = metrics(&s, null);
        const a = metrics(&s, 0);
        const b = metrics(&s, 1);
        for ([_]usize{ 0, 1, 2, 4, 5 }) |index| try testing.expectApproxEqAbs(net[index], a[index] + b[index], 0.001);
        for (0..2) |hub| {
            const stats = s.stats[hub];
            try testing.expect(s.queues[hub].len <= 40);
            arrivals[hub] = stats.delivered + stats.dropped + s.queues[hub].len + outbound[hub];
            try testing.expect(stats.delivery_seconds >= stats.wait_seconds);
        }
        if (i == 0) baseline = arrivals else try testing.expectEqual(baseline, arrivals);
        try testing.expectEqual(s.requested, arrivals[0] + arrivals[1]);
        try testing.expectEqual(s.requested, s.delivered + s.dropped + s.queued + outbound[0] + outbound[1]);
        try testing.expect(s.delivered > 0 and s.dropped > 0);
        const weighted = (a[8] * a[4] + b[8] * b[4]) / net[4];
        try testing.expectApproxEqAbs(weighted, net[8], 0.001);
        try testing.expectApproxEqAbs(net[8], net[7] + net[9], 0.001);
        try testing.expect(net[7] > 0 and net[9] > 0);
    }
}

test "network ratios use completed deliveries or evictions as weights" {
    var s = sim.Thesis.start();
    for (metrics(&s, null)) |value| try testing.expectEqual(0, value);
    s.stats[0] = .{ .delivered = 1, .dropped = 2, .evicted_value = 6, .wait_seconds = 10, .delivery_seconds = 40, .revenue = 4, .energy = 1 };
    s.stats[1] = .{ .delivered = 3, .dropped = 1, .evicted_value = 6, .wait_seconds = 70, .delivery_seconds = 200, .revenue = 6, .energy = 2 };
    const profit = 10 - 3 * sim.battery_cost;
    const want = [_]f32{ 0, 0, profit, profit / 4, 4, 12, 4, 20, 60, 40 };
    for (metrics(&s, null), want) |value, expected| try testing.expectApproxEqAbs(expected, value, 0.00001);
}

test "both London campuses can route to and from every destination" {
    const traffic = @import("traffic.zig");
    for (scenario.campuses) |hub| {
        try testing.expect(!traffic.zone.contains(hub));
        for (scenario.addresses()) |home| {
            try testing.expect(!traffic.zone.contains(home));
            for ([_]sim.Point{ hub, home }, [_]sim.Point{ home, hub }) |from, to| {
                var route = traffic.plan(from, to);
                try testing.expect(std.math.isFinite(route.distance));
                var length: f32 = 0;
                var current = from;
                while (true) {
                    const next = route.next(to);
                    try testing.expect(!traffic.zone.contains(next));
                    length += current.distance(next);
                    current = next;
                    if (!route.advance()) break;
                }
                try testing.expectEqual(to, current);
                try testing.expectApproxEqAbs(route.distance, length, 0.001);
                try testing.expect(length + 0.001 >= from.distance(to));
            }
        }
    }
}

test {
    _ = @import("timeline.zig");
    _ = @import("replay.zig");
    _ = @import("sweep.zig");
    _ = @import("demand.zig");
    _ = @import("branch.zig");
    _ = @import("heatmap.zig");
    _ = @import("orbit.zig");
    _ = @import("panels.zig");
    _ = @import("weather.zig");
    _ = @import("thames.zig");
    _ = @import("restricted.zig");
    _ = @import("audit.zig");
    _ = @import("metro.zig");
    _ = @import("metal_geometry.zig");
    _ = @import("pack.zig");
}
