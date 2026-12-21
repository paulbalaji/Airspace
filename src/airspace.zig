const std = @import("std");
const Point = @import("sim.zig").Point;
const p = @import("scenario.zig").p;

// Extracted by scripts/zones.py from LondonSnapshot_SMALL.unity.
pub const zones = [_][]const Point{
    // GOSH
    &.{ p(-1083, -1279), p(-465, -1533), p(-237, -1124), p(-769, -855) },
    // St Paul's Cathedral
    &.{ p(670, -469), p(881, -403), p(938, -178), p(660, -277) },
    // Barbican + St. Bartholomew's Hospital
    &.{ p(345, -706), p(507, -783), p(911, -793), p(885, -1139), p(1575, -1358), p(1575, -1029), p(1473, -655), p(938, -682), p(903, -559), p(458, -596) },
    // Westminster
    &.{ p(-1703, 285), p(-1703, 1480), p(-143, 1480), p(2, 1021), p(-415, 452) },
    // Shard + Tower of London + Tower Bridge
    &.{ p(1003, 707), p(1198, 65), p(1579, 177), p(1698, 19), p(2574, 83), p(2824, 296), p(2791, 732), p(2286, 938), p(1786, 938) },
};

const planner = @import("visibility.zig").Planner(&zones, 1);
pub const contains = planner.contains;
pub const plan = planner.plan;
pub const visible = planner.visible;
pub const nearest = planner.nearest;

test "visibility graph is connected and every path fits the route buffer" {
    try planner.check(true);
}

test "campus flights avoid all five polygons in both directions" {
    const scenario = @import("scenario.zig");
    for (zones) |zone| try std.testing.expect(contains(zone[0]));
    var detours: usize = 0;
    for (scenario.campuses) |hub| {
        try std.testing.expect(!contains(hub));
        for (scenario.addresses()) |home| {
            if (contains(home)) {
                try std.testing.expect(!std.math.isFinite(plan(hub, home).distance));
                continue;
            }
            for ([_]Point{ hub, home }, [_]Point{ home, hub }) |a, b| {
                var route = plan(a, b);
                try std.testing.expect(std.math.isFinite(route.distance));
                var current = a;
                var distance: f32 = 0;
                while (true) {
                    const next = route.next(b);
                    try std.testing.expect(planner.visible(current, next));
                    distance += current.distance(next);
                    current = next;
                    if (!route.advance()) break;
                }
                try std.testing.expectApproxEqAbs(distance, route.distance, 0.01);
                if (route.len > 0) detours += 1;
            }
        }
    }
    try std.testing.expect(detours > 0);
}

test "steering projects onto oblique walls across negative grid bands" {
    // Midpoint of GOSH's northern wall, then 16.7 m along its normal.
    const mid = p(-774, -1406);
    const from = p(mid.x - 6.35, mid.z - 15.45);
    try std.testing.expect(nearest(from).?.distance(mid) < 0.001);
    try std.testing.expect(visible(from, p(-790, -1440)));
    try std.testing.expect(!visible(from, mid));
}
