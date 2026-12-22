// Five-minute observations for paired Metro demand experiments.
const std = @import("std");
const sim = @import("sim.zig");
const Model = sim.Metro;
const Pattern = enum { constant, lunch, burst };
const policies = [_]sim.Policy{ .fcfs, .rate };
const windows = 24;
const window_ticks = 5 * 60 * @import("timeline.zig").ticks_per_second;

const Schedule = struct {
    shift: i32,
    start: usize,
    destinations: [Model.stops]usize,

    fn init(model: *const Model, seed: u64) Schedule {
        // The arrival clock, addresses and packages use a separate stream.
        var random = std.Random.DefaultPrng.init(seed ^ 0x7363686564756c65);
        const rng = random.random();
        var plan = Schedule{
            .shift = rng.intRangeAtMost(i32, -2, 2),
            .start = rng.intRangeAtMost(usize, 0, windows - 4),
            .destinations = undefined,
        };
        const west = rng.boolean();
        var local: [Model.stops]usize = undefined;
        var n: usize = 0;
        for (&model.assignments, 0..) |*a, i| {
            if (if (west) a.depot < 4 else a.depot >= Model.hubs - 4) {
                local[n] = i;
                n += 1;
            }
        }
        for (&plan.destinations, 0..) |*dest, i| {
            dest.* = if (i % 4 == 0) local[rng.uintLessThan(usize, n)] else i;
        }
        return plan;
    }

    fn rate(self: *const Schedule, pattern: Pattern, w: usize) f32 {
        if (pattern != .lunch) return 1500;
        const rates = [_]f32{ 750, 1500, 2250, 2250, 1500, 750 };
        const slot = std.math.clamp(@as(i32, @intCast(w)) - self.shift, 0, windows - 1);
        return rates[@intCast(@divTrunc(slot, 4))];
    }
};

const Depot = struct {
    queued: u32 = 0,
    active: u32 = 0,
    arrivals: u32 = 0,
    evictions: u32 = 0,
};

const Window = [Model.hubs]Depot;

fn observe(s: *const Model, previous: *[Model.hubs]u32, before: *const [Model.hubs]sim.Stats) !Window {
    var row: Window = @splat(.{});
    var outbound: [Model.hubs]u32 = @splat(0);
    for (&s.drones) |*d| {
        if (d.state == .outbound) outbound[d.depot] += 1;
        if (d.state == .outbound or d.state == .returning) row[d.depot].active += 1;
    }
    var total: u32 = 0;
    for (&row, 0..) |*hub, i| {
        hub.queued = @intCast(s.queues[i].len);
        // Metro has no transfers. Every arrival at a depot is either
        // completed, dropped, queued or still on an outbound flight.
        const stats = s.stats[i];
        const arrivals = stats.delivered + stats.dropped + hub.queued + outbound[i];
        hub.arrivals = arrivals - previous[i];
        hub.evictions = stats.dropped - before[i].dropped;
        previous[i] = arrivals;
        total += arrivals;
    }
    if (total != s.requested) return error.UnaccountedRequest;
    return row;
}

const Trial = struct {
    model: Model,
    rows: [policies.len][windows]Window = undefined,
    err: ?anyerror = null,

    fn simulate(self: *Trial, initial: *const Model, seed: u64, pattern: Pattern, ticks: usize) !void {
        const plan = Schedule.init(initial, seed);
        const s = &self.model;
        var streams: [windows]std.Random.DefaultPrng = undefined;
        for (policies, 0..) |policy, p| {
            s.* = initial.*;
            s.policy = policy;
            s.random = std.Random.DefaultPrng.init(seed);
            var previous: [Model.hubs]u32 = @splat(0);
            for (&self.rows[p], 0..) |*row, w| {
                s.rate = plan.rate(pattern, w);
                const before = s.stats;
                if (pattern == .burst and w >= plan.start and w < plan.start + 4) {
                    for (0..ticks) |_| s.stepMapped(0.25, &plan.destinations);
                } else {
                    for (0..ticks) |_| s.stepSerial(0.25);
                }
                row.* = try observe(s, &previous, &before);
                if (p == 0) {
                    streams[w] = s.random;
                } else {
                    if (!std.meta.eql(streams[w], s.random)) return error.DivergentDemand;
                    for (row, self.rows[0][w]) |a, b| if (a.arrivals != b.arrivals) return error.DivergentDemand;
                }
            }
        }
    }

    fn worker(self: *Trial, initial: *const Model, seed: u64, pattern: Pattern) void {
        self.simulate(initial, seed, pattern, window_ticks) catch |err| {
            self.err = err;
        };
    }
};

pub fn main(init: std.process.Init) !void {
    var args = init.minimal.args.iterate();
    _ = args.skip();
    const start = try std.fmt.parseInt(u64, args.next() orelse {
        std.debug.print("usage: zig build demand -- first_seed seed_count\n", .{});
        return error.MissingSeed;
    }, 10);
    const count: usize = try std.fmt.parseInt(u16, args.next() orelse return error.MissingCount, 10);
    if (args.next() != null) return error.UnexpectedArgument;
    if (count == 0 or start > std.math.maxInt(u64) - @as(u64, count - 1)) return error.InvalidSeeds;
    const alloc = init.arena.allocator();
    const initial = try alloc.create(Model);
    initial.* = Model.london();
    const patterns = std.enums.values(Pattern);
    const jobs = patterns.len * count;
    const trials = try alloc.alloc(Trial, @min(jobs, std.Thread.getCpuCount() catch 1));
    var buffer: [8192]u8 = undefined;
    var stdout = std.Io.File.stdout().writer(init.io, &buffer);
    const out = &stdout.interface;
    try out.writeAll("scenario,seed,policy,window,depot,queue_end,active_end,arrivals,evictions\n");
    // Let batches cross scenario boundaries to leave just one partial batch.
    var offset: usize = 0;
    while (offset < jobs) : (offset += trials.len) {
        const batch = trials[0..@min(jobs - offset, trials.len)];
        var group: std.Io.Group = .init;
        for (batch, offset..) |*t, job| {
            t.err = null;
            group.async(init.io, Trial.worker, .{ t, initial, start + job % count, patterns[job / count] });
        }
        try group.await(init.io);
        for (batch, offset..) |*t, job| {
            if (t.err) |err| return err;
            const pattern = patterns[job / count];
            const seed = start + job % count;
            for (&t.rows, policies) |*run, policy| {
                for (run, 0..) |*row, w| {
                    for (row, 0..) |hub, depot| {
                        try out.print("{s},{d},{s},{d},{d},{d},{d},{d},{d}\n", .{ @tagName(pattern), seed, @tagName(policy), w, depot, hub.queued, hub.active, hub.arrivals, hub.evictions });
                    }
                }
            }
        }
    }
    try out.flush();
}

test "lunch shifts preserve expected volume and leave the arrival clock running" {
    const model = try std.testing.allocator.create(Model);
    defer std.testing.allocator.destroy(model);
    model.* = Model.london();
    for (0..12) |seed| {
        const plan = Schedule.init(model, seed);
        var sum: f32 = 0;
        for (0..windows) |w| sum += plan.rate(.lunch, w);
        try std.testing.expectEqual(1500 * windows, sum);
    }
    model.until_next = 10;
    model.rate = 750;
    model.stepSerial(0.25);
    model.rate = 1500;
    model.stepSerial(0.25);
    try std.testing.expectEqual(0, model.requested);
    try std.testing.expectEqual(0.625, model.until_next);
}

test "paired windows preserve demand and charge each new order to one depot" {
    const initial = try std.testing.allocator.create(Model);
    defer std.testing.allocator.destroy(initial);
    initial.* = Model.london();
    const t = try std.testing.allocator.create(Trial);
    defer std.testing.allocator.destroy(t);
    const plan = Schedule.init(initial, 42);
    const ticks = 4;
    var baseline: [windows]Window = undefined;
    for ([_]Pattern{ .constant, .burst }) |pattern| {
        try t.simulate(initial, 42, pattern, ticks);
        var changed = false;
        for (t.rows[0], t.rows[1], 0..) |a, b, w| {
            var total: u32 = 0;
            for (a, b) |left, right| {
                try std.testing.expectEqual(left.arrivals, right.arrivals);
                total += left.arrivals;
            }
            if (pattern == .constant) baseline[w] = a else {
                var expected: u32 = 0;
                for (a, baseline[w]) |current, original| {
                    expected += original.arrivals;
                    if (w >= plan.start and w < plan.start + 4) {
                        if (current.arrivals != original.arrivals) changed = true;
                    } else try std.testing.expectEqual(original.arrivals, current.arrivals);
                }
                try std.testing.expectEqual(expected, total);
            }
        }
        if (pattern == .burst) try std.testing.expect(changed);
    }
}
