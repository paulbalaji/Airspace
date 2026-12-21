// Local predictive steering in the horizontal plane. Altitude reservations
// still enforce separation. The field is rebuilt from each tick's start state.
const std = @import("std");
const sim = @import("sim.zig");
const Point = sim.Point;
const Vec = @Vector(2, f32);
const attraction = 1.0038;
pub const influence = 32;
const lookahead = 32; // metres flown at equal speed before closest approach
const clearance = 20;
const cell_size = 68; // greater than hypot(2 * lookahead, clearance)

fn vec(pt: Point) Vec {
    return .{ pt.x, pt.z };
}
fn dot(a: Vec, b: Vec) f32 {
    return @reduce(.Add, a * b);
}
fn scale(v: Vec, k: f32) Vec {
    return v * @as(Vec, @splat(k));
}
fn smooth(t: f32) f32 {
    const u = std.math.clamp(t, 0, 1);
    return u * u * (3 - 2 * u);
}

fn right(dir: Vec) Vec {
    return .{ -dir[1], dir[0] };
}

// Project the negative gradient of the original APF's 446.78 / (d - 0.5)
// onto the lateral axis. Soften the pole and taper the last eight metres.
fn repel(offset: Vec, axis: Vec) f32 {
    const d2 = dot(offset, offset);
    if (d2 == 0 or d2 >= influence * influence) return 0;
    const d = @sqrt(d2);
    const gap = @max(1, d - 0.5);
    return -446.78 * dot(offset, axis) * smooth((influence - d) / 8) / (d * gap * gap);
}

const Force = struct {
    nearest: Vec = @splat(0),
    distance2: f32 = influence * influence,
    predicted: f32 = 0,

    fn consider(self: *Force, offset: Vec, d2: f32) void {
        const closer = d2 < self.distance2 and d2 != 0;
        self.distance2 = if (closer) d2 else self.distance2;
        self.nearest = if (closer) offset else self.nearest;
    }

    fn anticipate(self: *Force, dir: Vec, miss: Vec, strength: f32) void {
        // Pass to starboard on an exact collision course.
        const signed = if (dot(miss, right(dir)) > 0.01) -strength else strength;
        self.predicted = if (strength > @abs(self.predicted)) signed else self.predicted;
    }
};

pub fn Field(comptime n: usize) type {
    const buckets = std.math.ceilPowerOfTwoAssert(usize, @max(16, 2 * n));
    const Index = std.math.IntFittingRange(0, n);
    const Cell = struct {
        x: i32,
        z: i32,

        fn at(pt: Point) @This() {
            return .{ .x = @intFromFloat(@floor(pt.x / cell_size)), .z = @intFromFloat(@floor(pt.z / cell_size)) };
        }

        fn hash(self: @This()) usize {
            const x: u32 = @bitCast(self.x);
            const z: u32 = @bitCast(self.z);
            // Consecutive rows do not overlap within a 3x3 search.
            // Distant aliases fail the distance check below.
            const width = 1 << (@ctz(@as(usize, buckets)) / 2);
            return ((x *% width) +% z) & (buckets - 1);
        }
    };
    const Track = struct { pos: Vec, dir: Vec, remaining: f32, next: Index };
    return struct {
        forces: [n]Force,

        pub fn build(self: *@This(), drones: *const [n]sim.Drone) void {
            var heads: [buckets]Index = @splat(n);
            var tracks: [n]Track = undefined;
            for (drones, &self.forces, 0..) |*d, *force, id| {
                force.* = .{};
                if (d.state != .outbound and d.state != .returning) continue;
                const next = d.route.next(d.target);
                const remaining = d.pos.distance(next);
                if (remaining == 0) continue;
                const cell = Cell.at(d.pos);
                const pos = vec(d.pos);
                var current = Force{};
                const dir = scale(vec(next) - pos, 1 / remaining);
                // Only earlier IDs have been inserted. Evaluate each pair once.
                for (0..3) |i| for (0..3) |j| {
                    const near = Cell{ .x = cell.x + @as(i32, @intCast(i)) - 1, .z = cell.z + @as(i32, @intCast(j)) - 1 };
                    var other = heads[near.hash()];
                    while (other != n) {
                        const b = &tracks[other];
                        defer other = b.next;
                        const offset = b.pos - pos;
                        const d2 = dot(offset, offset);
                        const peer = &self.forces[other];
                        current.consider(offset, d2);
                        peer.consider(-offset, d2);

                        const relative = dir - b.dir;
                        const rate = dot(relative, relative);
                        const closing = dot(offset, relative);
                        // Fold the range test into the collision cone. A distant
                        // alias is already too far to be a nearest neighbour.
                        const along = closing / @max(rate, 0.01);
                        const miss = offset - scale(relative, along);
                        const gap2 = dot(miss, miss);
                        const valid = @Vector(4, f32){ if (rate >= 0.01) cell_size * cell_size else 0, closing, rate * @min(lookahead, remaining, b.remaining), clearance * clearance };
                        if (!@reduce(.And, valid > @Vector(4, f32){ d2, 0, closing, gap2 })) continue;
                        const strength = 1.8 * smooth(1 - along / lookahead) * smooth(along / 8) * smooth(1 - gap2 / (clearance * clearance));
                        current.anticipate(dir, miss, strength);
                        peer.anticipate(b.dir, -miss, strength);
                    }
                };
                force.* = current;
                const head = &heads[cell.hash()];
                tracks[id] = .{ .pos = pos, .dir = dir, .remaining = remaining, .next = head.* };
                head.* = @intCast(id);
            }
        }

        pub fn steer(self: *const @This(), id: usize, from: Point, next: Point, travel: f32, obstacle: ?Point) ?Point {
            const force = self.forces[id];
            if (force.distance2 == influence * influence and force.predicted == 0 and obstacle == null) return null;
            const remaining = from.distance(next);
            if (travel <= 0 or remaining <= travel) return null;
            const forward = scale(vec(next) - vec(from), 1 / remaining);
            const axis = right(forward);
            var lateral = repel(force.nearest, axis) + force.predicted;
            if (obstacle) |wall| lateral += repel(vec(wall) - vec(from), axis);
            if (lateral == 0) return null;
            // Preserve forward motion and ease back onto the final waypoint.
            const turn = std.math.clamp(lateral / attraction, -1, 1) * smooth((remaining - travel) / 30);
            const pos = vec(from) + scale(forward + scale(axis, turn), travel / @sqrt(1 + turn * turn));
            return .{ .x = pos[0], .z = pos[1] };
        }
    };
}

fn drone(from: Point, to: Point) sim.Drone {
    return .{ .pos = from, .target = to, .depot = 0, .state = .outbound };
}

const p = @import("scenario.zig").p;

test "head-on and crossing flights keep right, preserve speed and pass clear" {
    for ([_]sim.Drone{ drone(p(28, 0), p(-100, 0)), drone(p(0, -28), p(0, 100)) }) |second| {
        var pair = [_]sim.Drone{ drone(p(-28, 0), p(100, 0)), second };
        var field: Field(2) = undefined;
        for (0..32) |tick| {
            field.build(&pair);
            for (&pair, 0..) |*d, id| {
                const old = d.pos;
                const distance = old.distance(d.target);
                const result = field.steer(id, old, d.target, 4, null);
                if (tick == 0) try std.testing.expect(result != null);
                if (result) |moved| {
                    const forward = vec(d.target) - vec(old);
                    const right_axis = Vec{ -forward[1], forward[0] };
                    try std.testing.expect(dot(vec(moved) - vec(old), right_axis) >= -0.001);
                    d.pos = moved;
                } else {
                    d.pos.x += (d.target.x - old.x) * 4 / distance;
                    d.pos.z += (d.target.z - old.z) * 4 / distance;
                }
                try std.testing.expectApproxEqAbs(@as(f32, 4), old.distance(d.pos), 0.0001);
                try std.testing.expect(d.pos.distance(d.target) < distance);
            }
            try std.testing.expect(pair[0].pos.distance(pair[1].pos) > @import("traffic.zig").separation);
        }
    }
}

test "no steering for collinear, diverging, grounded or distant traffic or a final step" {
    const first = drone(p(0, 0), p(200, 0));
    var idle = drone(p(20, 0), p(-100, 0));
    idle.state = .idle;
    const fleet = [_]sim.Drone{ first, drone(p(5, 0), p(100, 0)), drone(p(-5, 0), p(-100, 0)), idle, drone(p(160, 0), p(-100, 0)) };
    var field: Field(fleet.len) = undefined;
    field.build(&fleet);
    try std.testing.expect(field.steer(0, first.pos, first.target, 4, null) == null);
    try std.testing.expect(field.steer(0, first.pos, p(4, 0), 4, null) == null);
}

test "near-parallel traffic and walls exert the same bounded repulsion" {
    const first = drone(p(0, 0), p(200, 0));
    var pair = [_]sim.Drone{ first, drone(p(0, 24), p(200, 24)) };
    var field: Field(2) = undefined;
    field.build(&pair);
    const away = field.steer(0, first.pos, first.target, 4, null).?;
    try std.testing.expect(away.z < 0);
    try std.testing.expectApproxEqAbs(@as(f32, -446.78 / (23.5 * 23.5) / attraction), away.z / away.x, 0.0001);
    const both = field.steer(0, first.pos, first.target, 4, p(0, 24)).?;
    try std.testing.expect(both.z < away.z);
    pair[1].state = .idle;
    field.build(&pair);
    try std.testing.expectEqual(away, field.steer(0, first.pos, first.target, 4, p(0, 24)).?);
    const close = field.steer(0, first.pos, first.target, 4, p(0, 0.5)).?;
    try std.testing.expect(close.x > 2.8 and close.z < 0);
    try std.testing.expect(field.steer(0, first.pos, first.target, 4, p(0, 32)) == null);
}
