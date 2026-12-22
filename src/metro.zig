const std = @import("std");
const map = @import("scenario.zig");
const fixed = @import("restricted.zig");
const Point = @import("sim.zig").Point;
const Route = @import("traffic.zig").Route;
const p = map.p;

// Fictional exercises. Both volumes close together, in simulation seconds.
pub const events = [_][]const Point{
    &.{ p(3150, -3600), p(3550, -3600), p(3550, -3200), p(3150, -3200) },
    &.{ p(2710, 3110), p(3390, 3110), p(3390, 3790), p(2710, 3790) },
};
const closed = @import("visibility.zig").Planner(&(fixed.zones ++ events), 100);
pub const windows = [_]struct { start: f32, end: f32 }{ .{ .start = 120, .end = 300 }, .{ .start = 540, .end = 720 } };

pub fn active(now: f32, duration: f32) bool {
    for (windows) |w| if (now < w.end and now + duration >= w.start) return true;
    return false;
}

pub fn nearest(pos: Point, is_closed: bool) ?Point {
    return if (is_closed) closed.nearest(pos) else fixed.nearest(pos);
}

pub fn visible(a: Point, b: Point, is_closed: bool) bool {
    // Inclusive band overlap keeps every possible crossing, including tangencies.
    const geometry = &@import("metal_geometry.zig").data;
    var edges = geometry.x.starts[closed.band(@max(a.x, b.x))] & geometry.x.ends[closed.band(@min(a.x, b.x))] &
        geometry.z.starts[closed.band(@max(a.z, b.z))] & geometry.z.ends[closed.band(@min(a.z, b.z))];
    if (!is_closed) edges &= geometry.permanent;
    return closed.visibleAmong(a, b, edges);
}

pub const Assignment = struct {
    depot: usize,
    normal: Route,
    detour: Route,

    pub fn init(home: Point) Assignment {
        var best: Route = .{ .distance = std.math.inf(f32) };
        var depot: usize = 0;
        // Establish a tight upper bound before asking the visibility graph.
        for (map.metro_depots, 0..) |hub, i| if (hub.distance(home) < map.metro_depots[depot].distance(home)) {
            depot = i;
        };
        best = fixed.plan(map.metro_depots[depot], home);
        for (map.metro_depots, 0..) |hub, i| {
            if (hub.distance(home) >= best.distance) continue;
            const route = fixed.plan(hub, home);
            if (route.distance < best.distance) {
                best = route;
                depot = i;
            }
        }
        return .{ .depot = depot, .normal = best, .detour = closed.plan(map.metro_depots[depot], home) };
    }

    pub fn leg(self: *const Assignment, now: f32, returning: bool) Route {
        // At least 6 m/s along the route after wind and lateral steering.
        const bound = self.normal.distance / 6 + @as(f32, @floatFromInt(self.normal.len + 1)) * 0.25;
        const upcoming = active(now, bound);
        var route = if (upcoming) self.detour else self.normal;
        route.avoid_events = upcoming;
        if (returning) std.mem.reverse(Point, route.waypoints[0..route.len]);
        return route;
    }
};

test "scheduled diversions clear every leg, anticipate closure and expire" {
    var diverted: usize = 0;
    for (map.metroAddresses()) |home| {
        const a = Assignment.init(home);
        var from = map.metro_depots[a.depot];
        var route = a.leg(120, false);
        try std.testing.expect(std.math.isFinite(route.distance));
        while (true) {
            const next = route.next(home);
            try std.testing.expect(closed.visible(from, next));
            from = next;
            if (!route.advance()) break;
        }
        if (route.distance > a.normal.distance) {
            diverted += 1;
            try std.testing.expectEqual(route.distance, a.leg(119.75, true).distance);
            try std.testing.expectEqual(a.normal.distance, a.leg(720, false).distance);
        }
    }
    try std.testing.expect(diverted > 0);
}

test "exercise steering activates both edge repulsion and crossing guards" {
    const west = p(3118, -3400);
    const east = p(3600, -3400);
    try std.testing.expect(nearest(west, false) == null);
    try std.testing.expectEqual(p(3150, -3400), nearest(west, true).?);
    try std.testing.expect(visible(west, east, false));
    try std.testing.expect(!visible(west, east, true));
}

test "steering guard starts early enough for a wind-limited approach" {
    const a = Assignment{ .depot = 0, .normal = .{ .distance = 120 }, .detour = .{ .distance = 180 } };
    try std.testing.expect(!a.leg(99.5, false).avoid_events);
    try std.testing.expect(a.leg(99.75, false).avoid_events);
    try std.testing.expect(a.leg(100, true).avoid_events);
    try std.testing.expect(!a.leg(720, true).avoid_events);
}

test "indexed visibility matches the full scan on edges and band boundaries" {
    var prng = std.Random.DefaultPrng.init(141);
    const rng = prng.random();
    for ([_]bool{ false, true }) |active_events| {
        for (closed.index.edges) |edge| {
            const mid = p((edge.a.x + edge.b.x) / 2, (edge.a.z + edge.b.z) / 2);
            for ([_]Point{ edge.a, mid, edge.b }) |a| {
                for ([_]Point{ a, edge.a, edge.b, p(0, 0), p(a.x, a.z - 0.01), p(a.x + 0.01, a.z) }) |b| {
                    const expected = if (active_events) closed.visible(a, b) else fixed.visible(a, b);
                    try std.testing.expectEqual(expected, visible(a, b, active_events));
                }
            }
        }
        for (0..10000) |i| {
            const x = (rng.float(f32) - 0.5) * 40000;
            const z = (rng.float(f32) - 0.5) * 40000;
            const a = p(if (i % 2 == 0) @floor(x / 256) * 256 else x, z);
            const b = p((rng.float(f32) - 0.5) * 40000, (rng.float(f32) - 0.5) * 40000);
            const expected = if (active_events) closed.visible(a, b) else fixed.visible(a, b);
            try std.testing.expectEqual(expected, visible(a, b, active_events));
        }
    }
}
