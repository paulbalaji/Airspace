const std = @import("std");
const Point = @import("sim.zig").Point;

// Scenario exclusion volume over Westminster, in local metres.
const Box = struct {
    min: Point,
    max: Point,
    pub fn contains(self: Box, point: Point) bool {
        return point.x >= self.min.x and point.x <= self.max.x and point.z >= self.min.z and point.z <= self.max.z;
    }
};
pub const zone = Box{ .min = .{ .x = -1200, .z = 870 }, .max = .{ .x = -860, .z = 1340 } };

const rectangle = [_]Point{ zone.min, p(zone.max.x, zone.min.z), zone.max, p(zone.min.x, zone.max.z) };
pub const nearest = @import("visibility.zig").Planner(&.{&rectangle}, 15).nearest;

pub fn visible(a: Point, b: Point) bool {
    return !blocked(a, b);
}

pub const Route = struct {
    avoid_events: bool = false,
    waypoints: [8]Point = undefined,
    index: usize = 0,
    len: usize = 0,
    distance: f32 = 0,
    pub fn next(self: Route, final: Point) Point {
        return if (self.index < self.len) self.waypoints[self.index] else final;
    }
    pub fn advance(self: *Route) bool {
        if (self.index == self.len) return false;
        self.index += 1;
        return true;
    }
};

// Intersect the time intervals spent within each axis of the box.
fn blocked(a: Point, b: Point) bool {
    var enter: f32 = 0;
    var exit: f32 = 1;
    inline for (.{ "x", "z" }) |axis| {
        const start = @field(a, axis);
        const delta = @field(b, axis) - start;
        const lo = @field(zone.min, axis);
        const hi = @field(zone.max, axis);
        if (delta == 0) {
            if (start < lo or start > hi) return false;
        } else {
            const t0 = (lo - start) / delta;
            const t1 = (hi - start) / delta;
            enter = @max(enter, @min(t0, t1));
            exit = @min(exit, @max(t0, t1));
            if (enter > exit) return false;
        }
    }
    return true;
}

fn p(x: f32, z: f32) Point {
    return .{ .x = x, .z = z };
}

// One rectangle needs at most two intermediate turns. Offset the corners
// to avoid flying along the restricted boundary, including on exact ties.
pub fn plan(a: Point, b: Point) Route {
    if (!blocked(a, b)) return .{ .distance = a.distance(b) };
    var best = Route{ .distance = std.math.inf(f32) };
    if (zone.contains(a) or zone.contains(b)) return best;
    const left = zone.min.x - 15;
    const right = zone.max.x + 15;
    const top = zone.min.z - 15;
    const bottom = zone.max.z + 15;
    const turns = [_]Point{ p(left, top), p(right, top), p(right, bottom), p(left, bottom) };
    for (turns, 0..) |first, i| {
        if (blocked(a, first)) continue;
        for (turns, 0..) |last, j| {
            if ((i + 2) % 4 == j or blocked(last, b)) continue;
            const distance = a.distance(first) + first.distance(last) + last.distance(b);
            if (distance < best.distance) {
                best = .{ .len = if (i == j) 1 else 2, .distance = distance };
                best.waypoints[0] = first;
                best.waypoints[1] = last;
            }
        }
    }
    return best;
}

// Reserve altitude layers at tick boundaries in stable drone order. Outbound
// and inbound use alternating 3 m bands. Prefer the previous layer, otherwise
// climb or descend to the first clear one. No waits or circular dependencies.
// This models discrete separation, not continuous vertical manoeuvres.
pub const separation = 8;
pub fn Grid(comptime n: usize) type {
    const buckets = std.math.ceilPowerOfTwoAssert(usize, @max(n * 4, 16));
    // Every stored index, including the empty sentinel n, fits this range.
    const Index = std.math.IntFittingRange(0, n);
    const Slot = struct { pos: Point, layer: Index, next: Index };
    return struct {
        head: [buckets]Index = @splat(n),
        mask: [buckets]u8 = @splat(0),
        slots: [n]Slot = undefined,
        occupied_by: [n]Index = @splat(n),

        fn bucket(x: i32, z: i32, returning: bool) usize {
            const a: u32 = @bitCast(x);
            const b: u32 = @bitCast(z);
            // Keep adjacent z cells together within the hash table for each direction.
            const row = (a *% 257) +% b;
            return (row & (buckets / 2 - 1)) + @as(usize, @intFromBool(returning)) * (buckets / 2);
        }

        // Layers eight apart share a bit. A clear bit proves the layer
        // is free. A hit still requires the exact distance and layer checks.
        fn layerBit(layer: usize) u8 {
            return @as(u8, 1) << @truncate(layer);
        }

        pub fn reset(self: *@This()) void {
            @memset(&self.head, n);
            @memset(&self.mask, 0);
            @memset(&self.occupied_by, n);
        }

        // Call exactly once per flying drone after each tick's position update.
        pub fn reserve(self: *@This(), pos: Point, returning: bool, id: usize, prev: f32) f32 {
            const x: i32 = @intFromFloat(@floor(pos.x / separation));
            const z: i32 = @intFromFloat(@floor(pos.z / separation));
            // A radius of one separation overlaps at most two double-width
            // cells on each axis. Arithmetic shifts also floor negative indices.
            const low_x = (x - 1) >> 1;
            const low_z = (z - 1) >> 1;
            const base: f32 = if (returning) 63 else 60;
            const preferred: usize = @intFromFloat(@max(0, @floor((prev - base) / 6)));
            const nearby = [_]usize{
                bucket(low_x, low_z, returning),
                bucket(low_x, low_z + 1, returning),
                bucket(low_x + 1, low_z, returning),
                bucket(low_x + 1, low_z + 1, returning),
            };
            var seen: u8 = 0;
            for (nearby) |cell| seen |= self.mask[cell];
            var layer = preferred;
            if (preferred >= n or seen & layerBit(preferred) != 0) {
                for (nearby) |cell| {
                    var index = self.head[cell];
                    while (index != n) {
                        const slot = self.slots[index];
                        index = slot.next;
                        const dx = pos.x - slot.pos.x;
                        const dz = pos.z - slot.pos.z;
                        if (dx * dx + dz * dz < separation * separation) self.occupied_by[slot.layer] = @intCast(id);
                    }
                }
                layer = if (preferred < n and self.occupied_by[preferred] != id) preferred else 0;
                while (self.occupied_by[layer] == id) layer += 1;
            }
            const hash = bucket(x >> 1, z >> 1, returning);
            self.mask[hash] |= layerBit(layer);
            self.slots[id] = .{ .pos = pos, .layer = @intCast(layer), .next = self.head[hash] };
            self.head[hash] = @intCast(id);
            return base + 6 * @as(f32, @floatFromInt(layer));
        }
    };
}

test "direct path and one or two turns avoid the closed exclusion zone" {
    const a = p(-1500, 1100);
    const ends = [_]Point{ p(-1300, 1100), p(-1040, 830), p(-600, 1100) };
    for (ends, 0..) |b, expected| {
        var route = plan(a, b);
        try std.testing.expectEqual(expected, route.len);
        var current = a;
        var distance: f32 = 0;
        while (true) {
            const next = route.next(b);
            try std.testing.expect(!blocked(current, next));
            distance += current.distance(next);
            current = next;
            if (!route.advance()) break;
        }
        try std.testing.expectEqual(b, current);
        try std.testing.expectApproxEqAbs(distance, route.distance, 0.001);
        try std.testing.expectApproxEqAbs(distance, plan(b, a).distance, 0.001);
    }
    try std.testing.expect(!std.math.isFinite(plan(a, zone.min).distance));
    try std.testing.expect(!std.math.isFinite(plan(p(-1000, 900), a).distance));
    try std.testing.expect(blocked(p(-1200, 750), p(-1200, 1500)));
    try std.testing.expect(!blocked(p(-1201, 750), p(-1201, 1500)));
}

test "reservations cross negative cell boundaries and expire next tick" {
    var grid = Grid(4){};
    const a = grid.reserve(p(-1, -1), false, 0, 0);
    const b = grid.reserve(p(1, 1), false, 1, 0);
    const c = grid.reserve(p(1, 1), true, 2, 0);
    try std.testing.expectEqual(60, a);
    try std.testing.expectEqual(66, b);
    try std.testing.expectEqual(63, c);
    try std.testing.expectEqual(a, grid.reserve(p(9, 9), false, 3, 0));
    grid.reset();
    try std.testing.expectEqual(a, grid.reserve(p(1, 1), false, 0, 0));
}

test "spatial hash matches pairwise separation on a dense fleet" {
    const count = 256;
    var grid = Grid(count){};
    var positions: [count]Point = undefined;
    var altitudes: [count]f32 = @splat(0);
    var random = std.Random.DefaultPrng.init(513);
    const rng = random.random();
    for (0..10) |_| {
        grid.reset();
        for (0..count) |id| {
            positions[id] = p(64 * rng.float(f32) - 32, 64 * rng.float(f32) - 32);
            const returning = id % 2 == 0;
            const base: f32 = if (returning) 63 else 60;
            var occupied: [count]bool = @splat(false);
            for (0..id) |other| {
                if (id % 2 != other % 2 or positions[id].distance(positions[other]) >= separation) continue;
                occupied[@intFromFloat((altitudes[other] - base) / 6)] = true;
            }
            var layer: usize = @intFromFloat((@max(altitudes[id], base) - base) / 6);
            if (occupied[layer]) layer = std.mem.indexOfScalar(bool, &occupied, false).?;
            const expected = base + 6 * @as(f32, @floatFromInt(layer));
            altitudes[id] = grid.reserve(positions[id], returning, id, altitudes[id]);
            try std.testing.expectEqual(expected, altitudes[id]);
        }
    }
}

test "a layer mask hit does not imply a collision eight layers up" {
    var grid = Grid(10){};
    const point = p(0, 0);
    try std.testing.expectEqual(60, grid.reserve(point, false, 0, 60));
    try std.testing.expectEqual(108, grid.reserve(point, false, 1, 108));
    try std.testing.expectEqual(66, grid.reserve(point, false, 2, 108));
}

test "steering measures distance to the closed rectangle including its corners" {
    try std.testing.expectEqual(zone.min, nearest(p(-1212, 854)).?);
    try std.testing.expect(nearest(p(-1224, 846)) == null);
    try std.testing.expectEqual(p(-1200, 1000), nearest(p(-1232, 1000)).?);
    try std.testing.expect(nearest(p(-1233, 1000)) == null);
    try std.testing.expect(visible(p(-1230, 860), p(-1170, 860)));
    try std.testing.expect(!visible(p(-1230, 860), zone.min));
}

test "reservations across a bucket wrap retain all 65 lower layers" {
    var grid = Grid(68){};
    // Cell (0, -1) queries its neighbour (0, 0) in the same direction.
    for (0..65) |id| {
        const level: f32 = @floatFromInt(id);
        try std.testing.expectEqual(60 + 6 * level, grid.reserve(p(0, 1), false, id, 60));
    }
    try std.testing.expectEqual(450, grid.reserve(p(0, -1), false, 65, 60));
    try std.testing.expectEqual(63, grid.reserve(p(0, 1), true, 66, 63));
    try std.testing.expectEqual(69, grid.reserve(p(0, -1), true, 67, 63));
    grid.reset();
    try std.testing.expectEqual(60, grid.reserve(p(0, -1), false, 0, 60));
}
