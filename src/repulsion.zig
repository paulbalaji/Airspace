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

const macos = @import("builtin").os.tag == .macos;
extern "c" fn dispatch_apply_f(iterations: usize, queue: ?*anyopaque, context: *anyopaque, work: *const fn (*anyopaque, usize) callconv(.c) void) void;

pub const lanes = 4;
pub const threshold = 768;

// Each phase joins before the next reads its results.
pub fn dispatch(context: *anyopaque, run: *const fn (*anyopaque, usize) callconv(.c) void) void {
    if (macos) {
        dispatch_apply_f(lanes, null, context, run);
    } else {
        // Exercise the same partitions in headless tests.
        for (0..lanes) |i| run(context, i);
    }
}

pub fn Field(comptime n: usize) type {
    // Small fleets still span central London. A tiny table aliases distant cells.
    const buckets = std.math.ceilPowerOfTwoAssert(usize, @max(512, 2 * n));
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
        parallel: bool,

        pub const Batch = struct {
            tracks: [n]Track = undefined,
            previous: [n][9]Index = undefined,
            ids: [n]Index = undefined,
            count: usize = 0,

            pub fn collect(self: *@This(), drones: []const sim.Drone) void {
                var heads: [buckets]Index = @splat(n);
                for (drones, 0..) |*d, id| {
                    if (d.state != .outbound and d.state != .returning) continue;
                    const next = d.route.next(d.target);
                    const remaining = d.pos.distance(next);
                    if (remaining == 0) continue;
                    const cell = Cell.at(d.pos);
                    const pos = vec(d.pos);
                    const dir = scale(vec(next) - pos, 1 / remaining);
                    // Snapshot the nine list heads before inserting this track.
                    // Each pair belongs to its later ID, independent of scheduling.
                    const k = self.count;
                    for (0..3) |i| for (0..3) |j| {
                        const near = Cell{ .x = cell.x + @as(i32, @intCast(i)) - 1, .z = cell.z + @as(i32, @intCast(j)) - 1 };
                        self.previous[k][3 * i + j] = heads[near.hash()];
                    };
                    const head = &heads[cell.hash()];
                    self.tracks[k] = .{ .pos = pos, .dir = dir, .remaining = remaining, .next = head.* };
                    head.* = @intCast(k);
                    self.ids[k] = @intCast(id);
                    self.count += 1;
                }
            }

            fn scan(self: *const @This(), forces: *[n]Force, start: usize, end: usize) void {
                @memset(forces[0..self.count], .{});
                for (start..end) |k| {
                    const pos = self.tracks[k].pos;
                    const dir = self.tracks[k].dir;
                    const remaining = self.tracks[k].remaining;
                    var current = Force{};
                    // Pack nonempty chains without branching on each cell. Keep
                    // the original cell order because the first tied force wins.
                    var heads: [9]Index = undefined;
                    var count: usize = 0;
                    inline for (self.previous[k]) |head| {
                        heads[count] = head;
                        count += @intFromBool(head != n);
                    }
                    for (heads[0..count]) |first| {
                        var other = first;
                        while (other != n) {
                            const b = &self.tracks[other];
                            defer other = b.next;
                            const offset = b.pos - pos;
                            const d2 = dot(offset, offset);
                            const peer = &forces[other];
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
                    }
                    forces[k] = current;
                }
            }
        };

        const Job = struct {
            batch: *const Batch,
            parts: [lanes][n]Force = undefined,

            // The number of possible pairs grows quadratically with the prefix.
            fn boundary(self: *const @This(), i: usize) usize {
                const fraction = @sqrt(@as(f32, @floatFromInt(i)) / lanes);
                return @intFromFloat(fraction * @as(f32, @floatFromInt(self.batch.count)));
            }

            fn run(context: *anyopaque, i: usize) callconv(.c) void {
                const job: *@This() = @ptrCast(@alignCast(context));
                job.batch.scan(&job.parts[i], job.boundary(i), job.boundary(i + 1));
            }

            fn parallel(self: *@This(), forces: *[n]Force) void {
                dispatch(self, run);
                for (self.batch.ids[0..self.batch.count], 0..) |id, k| {
                    var best = self.parts[0][k];
                    // Strict comparisons in range order preserve the first hit on ties.
                    inline for (1..lanes) |i| {
                        const other = self.parts[i][k];
                        best.nearest = if (other.distance2 < best.distance2) other.nearest else best.nearest;
                        best.distance2 = @min(best.distance2, other.distance2);
                        best.predicted = if (@abs(other.predicted) > @abs(best.predicted)) other.predicted else best.predicted;
                    }
                    forces[id] = best;
                }
            }
        };

        pub fn build(self: *@This(), drones: *const [n]sim.Drone) void {
            self.buildFor(drones, threshold);
        }

        // Only IDs in the supplied prefix have defined forces.
        pub fn buildFor(self: *@This(), drones: []const sim.Drone, comptime min_tracks: ?usize) void {
            std.debug.assert(drones.len <= n);
            var batch = Batch{};
            batch.collect(drones);
            self.evaluate(&batch, drones.len, min_tracks);
        }

        pub fn evaluate(self: *@This(), batch: *const Batch, len: usize, comptime min_tracks: ?usize) void {
            @memset(self.forces[0..len], .{});
            self.parallel = if (min_tracks) |cutoff| macos and n >= cutoff and batch.count >= cutoff else false;
            if (self.parallel) {
                var job = Job{ .batch = batch };
                job.parallel(&self.forces);
            } else {
                var compact: [n]Force = undefined;
                batch.scan(&compact, 0, batch.count);
                for (batch.ids[0..batch.count], 0..) |id, k| self.forces[id] = compact[k];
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

test "partitioned forces preserve single-scan ties across ranges" {
    const n = 19;
    const F = Field(n);
    var drones: [n]sim.Drone = undefined;
    for (&drones, 0..) |*d, i| {
        const x: f32 = @floatFromInt(i * 400);
        d.* = drone(p(x, -1), p(x + 100, -1));
    }
    drones[1].state = .idle;
    drones[3].target = drones[3].pos;
    drones[8] = drone(p(24, 4), p(-100, 4));
    drones[18] = drone(p(24, -6), p(-100, -6));
    var batch = F.Batch{};
    batch.collect(&drones);
    var job = F.Job{ .batch = &batch };
    var parallel: [n]Force = @splat(.{});
    job.parallel(&parallel);
    var serial: F = undefined;
    serial.build(&drones);
    try std.testing.expectEqualDeep(serial.forces, parallel);
    try std.testing.expectEqual(Vec{ 24, 5 }, parallel[0].nearest);
    try std.testing.expect(parallel[0].predicted < 0);
}

test "all nine occupied cells retain the first equal-distance neighbour" {
    var drones: [10]sim.Drone = undefined;
    const cells = [_]f32{ -1, 66, 68 };
    for (cells, 0..) |x, i| for (cells, 0..) |z, j| {
        drones[3 * i + j] = drone(p(x, z), p(x + 100, z));
    };
    drones[9] = drone(p(67, 67), p(167, 67));
    var field: Field(drones.len) = undefined;
    field.build(&drones);
    try std.testing.expectEqual(Vec{ -1, -1 }, field.forces[9].nearest);
}

test "city dispatch counts moving tracks and excludes zero-length legs" {
    const n = sim.Metro.full_threshold;
    var fleet: [n]sim.Drone = undefined;
    for (&fleet, 0..) |*d, i| {
        const x: f32 = @floatFromInt(i);
        d.* = drone(p(x, 0), p(x + 100, 0));
    }
    var field: Field(n) = undefined;
    field.buildFor(&fleet, sim.Metro.full_threshold);
    try std.testing.expectEqual(macos, field.parallel);
    fleet[n - 1].target = fleet[n - 1].pos;
    field.buildFor(&fleet, sim.Lisbon.full_threshold);
    try std.testing.expect(!field.parallel);
    field.buildFor(&fleet, sim.Fleet(n).full_threshold);
    try std.testing.expectEqual(macos, field.parallel);
}
