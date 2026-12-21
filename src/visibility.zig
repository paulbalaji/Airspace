const std = @import("std");
const Point = @import("sim.zig").Point;
const Route = @import("traffic.zig").Route;
const p = @import("scenario.zig").p;

pub fn Planner(comptime zones: []const []const Point, comptime clearance: f32) type {
    return struct {
        const vertex_count = blk: {
            var n: usize = 0;
            for (zones) |zone| n += zone.len;
            break :blk n;
        };
        const Bounds = struct {
            low: Point,
            high: Point,
            fn init(a: Point, b: Point) Bounds {
                return .{ .low = p(@min(a.x, b.x), @min(a.z, b.z)), .high = p(@max(a.x, b.x), @max(a.z, b.z)) };
            }
            fn overlaps(a: Bounds, b: Bounds) bool {
                return a.low.x <= b.high.x and a.high.x >= b.low.x and a.low.z <= b.high.z and a.high.z >= b.low.z;
            }
        };
        const bounds = blk: {
            var boxes: [zones.len]Bounds = undefined;
            for (zones, &boxes) |zone, *box| {
                box.* = Bounds.init(zone[0], zone[0]);
                for (zone[1..]) |pt| {
                    box.low = Bounds.init(box.low, pt).low;
                    box.high = Bounds.init(box.high, pt).high;
                }
            }
            break :blk boxes;
        };
        fn cross(a: Point, b: Point, c: Point) f32 {
            return (b.x - a.x) * (c.z - a.z) - (b.z - a.z) * (c.x - a.x);
        }

        pub fn contains(point: Point) bool {
            for (zones, bounds) |zone, box| {
                if (!between(box.low, box.high, point)) continue;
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
        pub fn visible(a: Point, b: Point) bool {
            const line = Bounds.init(a, b);
            for (zones, bounds) |zone, box| {
                if (!line.overlaps(box)) continue;
                var c = zone[zone.len - 1];
                for (zone) |d| {
                    defer c = d;
                    if (!line.overlaps(Bounds.init(c, d))) continue;
                    if (cross(a, b, c) * cross(a, b, d) <= 0 and cross(c, d, a) * cross(c, d, b) <= 0) return false;
                }
            }
            return true;
        }

        const inf = std.math.inf(f32);
        const corners = blk: {
            @setEvalBranchQuota(5000000);
            var turns: [vertex_count]Point = undefined;
            var n: usize = 0;
            for (zones) |zone| {
                var area: f32 = 0;
                for (zone, 0..) |a, i| area += cross(p(0, 0), a, zone[(i + 1) % zone.len]);
                for (zone, 0..) |b, i| {
                    const a = zone[(i + zone.len - 1) % zone.len];
                    const c = zone[(i + 1) % zone.len];
                    if (cross(a, b, c) * area <= 0) continue;
                    // Move the corner outwards along the exterior angle bisector.
                    const x = (b.x - a.x) / a.distance(b) + (b.x - c.x) / c.distance(b);
                    const z = (b.z - a.z) / a.distance(b) + (b.z - c.z) / c.distance(b);
                    const length = @sqrt(x * x + z * z);
                    const candidate = p(b.x + clearance * x / length, b.z + clearance * z / length);
                    if (contains(candidate)) continue;
                    turns[n] = candidate;
                    n += 1;
                }
            }
            break :blk turns[0..n].*;
        };
        const count = corners.len;
        const Link = struct { distance: f32, next: usize, hops: usize };
        const paths = blk: {
            @setEvalBranchQuota(15000000);
            var links: [count][count]Link = undefined;
            for (corners, 0..) |a, i| {
                for (corners, 0..) |b, j| links[i][j] = .{ .distance = if (visible(a, b)) a.distance(b) else inf, .next = j, .hops = if (i == j) 1 else 2 };
            }
            for (0..count) |k| for (0..count) |i| for (0..count) |j| {
                const via = links[i][k].distance + links[k][j].distance;
                if (via < links[i][j].distance) links[i][j] = .{ .distance = via, .next = links[i][k].next, .hops = links[i][k].hops + links[k][j].hops - 1 };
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
                    if (total < route.distance and paths[i][j].hops <= route.waypoints.len) {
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

        pub fn check(require_all: bool) !void {
            for (corners, 0..) |a, i| {
                try std.testing.expect(!contains(a));
                for (0..count) |j| {
                    if (require_all) try std.testing.expect(paths[i][j].hops <= (@as(Route, .{})).waypoints.len);
                    var k = i;
                    var n: usize = 1;
                    while (k != j) {
                        const link = paths[k][j];
                        try std.testing.expect(std.math.isFinite(link.distance));
                        try std.testing.expect(visible(corners[k], corners[link.next]));
                        k = link.next;
                        n += 1;
                        try std.testing.expect(n <= count and n == paths[i][j].hops - paths[k][j].hops + 1);
                    }
                }
            }
        }
    };
}
