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
        // At worst 9 m/s in a headwind, plus a partial tick per segment.
        const bound = self.normal.distance / 9 + @as(f32, @floatFromInt(self.normal.len + 1)) * 0.25;
        var route = if (active(now, bound)) self.detour else self.normal;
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
