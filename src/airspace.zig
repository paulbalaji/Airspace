const std = @import("std");
const Point = @import("sim.zig").Point;
const Route = @import("traffic.zig").Route;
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

fn cross(a: Point, b: Point, c: Point) f32 {
    return (b.x - a.x) * (c.z - a.z) - (b.z - a.z) * (c.x - a.x);
}

pub fn contains(point: Point) bool {
    for (zones) |zone| {
        var inside = false;
        var a = zone[zone.len - 1];
        for (zone) |b| {
            const side = cross(a, b, point);
            if (side == 0 and between(a, b, point)) return true;
            if ((a.z > point.z) != (b.z > point.z) and (side > 0) == (b.z > a.z)) inside = !inside;
            a = b;
        }
        if (inside) return true;
    }
    return false;
}
fn between(a: Point, b: Point, c: Point) bool {
    return c.x >= @min(a.x, b.x) and c.x <= @max(a.x, b.x) and c.z >= @min(a.z, b.z) and c.z <= @max(a.z, b.z);
}
fn visible(a: Point, b: Point) bool {
    for (zones) |zone| {
        var c = zone[zone.len - 1];
        for (zone) |d| {
            defer c = d;
            if (@max(a.x, b.x) < @min(c.x, d.x) or @min(a.x, b.x) > @max(c.x, d.x) or @max(a.z, b.z) < @min(c.z, d.z) or @min(a.z, b.z) > @max(c.z, d.z)) continue;
            if (cross(a, b, c) * cross(a, b, d) <= 0 and cross(c, d, a) * cross(c, d, b) <= 0) return false;
        }
    }
    return true;
}

const inf = std.math.inf(f32);
const corners = blk: {
    @setEvalBranchQuota(100000);
    var turns: [32]Point = undefined;
    var n: usize = 0;
    for (zones) |zone| {
        var area: f32 = 0;
        for (zone, 0..) |a, i| area += cross(p(0, 0), a, zone[(i + 1) % zone.len]);
        for (zone, 0..) |b, i| {
            const a = zone[(i + zone.len - 1) % zone.len];
            const c = zone[(i + 1) % zone.len];
            if (cross(a, b, c) * area <= 0) continue;
            // Move one metre outwards along the exterior angle bisector.
            const x = (b.x - a.x) / a.distance(b) + (b.x - c.x) / c.distance(b);
            const z = (b.z - a.z) / a.distance(b) + (b.z - c.z) / c.distance(b);
            const length = @sqrt(x * x + z * z);
            turns[n] = p(b.x + x / length, b.z + z / length);
            n += 1;
        }
    }
    break :blk turns[0..n].*;
};
const count = corners.len;
const Link = struct { distance: f32, next: usize };
const paths = blk: {
    @setEvalBranchQuota(1000000);
    var links: [count][count]Link = undefined;
    for (corners, 0..) |a, i| {
        for (corners, 0..) |b, j| links[i][j] = .{ .distance = if (visible(a, b)) a.distance(b) else inf, .next = j };
    }
    for (0..count) |k| for (0..count) |i| for (0..count) |j| {
        const via = links[i][k].distance + links[k][j].distance;
        if (via < links[i][j].distance) links[i][j] = .{ .distance = via, .next = links[i][k].next };
    };
    break :blk links;
};

pub fn plan(a: Point, b: Point) Route {
    if (contains(a) or contains(b)) return .{ .distance = inf };
    if (visible(a, b)) return .{ .distance = a.distance(b) };
    var ends: [count]f32 = undefined;
    for (corners, 0..) |c, j| ends[j] = if (visible(c, b)) c.distance(b) else inf;
    var first: usize = 0;
    var last: usize = 0;
    var route = Route{ .distance = inf };
    for (corners, 0..) |c, i| {
        if (!visible(a, c)) continue;
        const start = a.distance(c);
        for (ends, 0..) |end, j| {
            const total = start + paths[i][j].distance + end;
            if (total < route.distance) {
                first = i;
                last = j;
                route.distance = total;
            }
        }
    }
    if (!std.math.isFinite(route.distance)) return route;
    while (true) {
        route.waypoints[route.len] = corners[first];
        route.len += 1;
        if (first == last) return route;
        first = paths[first][last].next;
    }
}

test "visibility graph is connected and every path fits the route buffer" {
    const capacity = (@as(Route, .{})).waypoints.len;
    for (corners, 0..) |a, i| {
        try std.testing.expect(!contains(a));
        for (0..count) |j| {
            var k = i;
            var n: usize = 1;
            while (k != j) {
                const link = paths[k][j];
                try std.testing.expect(std.math.isFinite(link.distance));
                try std.testing.expect(visible(corners[k], corners[link.next]));
                k = link.next;
                n += 1;
                try std.testing.expect(n <= capacity);
            }
        }
    }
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
                    try std.testing.expect(visible(current, next));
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
