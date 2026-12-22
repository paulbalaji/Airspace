// Paired Metro experiments. Workers claim independent runs, then the caller
// writes the results in input order, irrespective of completion order.
const std = @import("std");
const sim = @import("sim.zig");
const metrics = @import("metrics.zig");
const replay = @import("replay.zig");
const ticks_per_second = @import("timeline.zig").ticks_per_second;

const Row = struct {
    seed: u64,
    rate: u16,
    weather: sim.Weather,
    policy: sim.Policy,
    requested: u32 = 0,
    dropped: u32 = 0,
    values: metrics.Sample = undefined,
};

const Sweep = struct {
    rows: []Row,
    ticks: usize,
    initial: *const sim.Metro,
    next: std.atomic.Value(usize) = .init(0),

    fn worker(self: *Sweep, s: *sim.Metro, single: bool) void {
        while (true) {
            const index = self.next.fetchAdd(1, .monotonic);
            if (index >= self.rows.len) return;
            const row = &self.rows[index];
            s.* = self.initial.*;
            s.random = std.Random.DefaultPrng.init(row.seed);
            s.policy = row.policy;
            s.rate = @floatFromInt(row.rate);
            s.weather = row.weather;
            if (single) {
                for (0..self.ticks) |_| s.step(0.25);
            } else {
                for (0..self.ticks) |_| s.stepSerial(0.25);
            }
            row.requested = s.requested;
            row.dropped = s.dropped;
            row.values = metrics.metrics(s, null);
        }
    }

    fn run(self: *Sweep, io: std.Io, models: []sim.Metro) !void {
        var group: std.Io.Group = .init;
        for (models[1..]) |*s| group.async(io, worker, .{ self, s, false });
        self.worker(&models[0], models.len == 1);
        try group.await(io);
    }
};

fn jobs(alloc: std.mem.Allocator, seeds: u16, rates: []const u8, weather: []const u8) ![]Row {
    if (seeds == 0) return error.InvalidSeeds;
    var rows: std.ArrayList(Row) = .empty;
    errdefer rows.deinit(alloc);
    var seen = std.StaticBitSet(7501).initEmpty();
    var demands = std.mem.splitScalar(u8, rates, ',');
    while (demands.next()) |text| {
        const rate = try std.fmt.parseInt(u16, text, 10);
        if (rate > 7500) return error.InvalidRate;
        if (seen.isSet(rate)) return error.DuplicateScenario;
        seen.set(rate);
        var winds = std.EnumSet(sim.Weather).initEmpty();
        var conditions = std.mem.splitScalar(u8, weather, ',');
        while (conditions.next()) |name| {
            const wind = std.meta.stringToEnum(sim.Weather, name) orelse return error.InvalidWeather;
            if (winds.contains(wind)) return error.DuplicateScenario;
            winds.insert(wind);
            for (42..42 + @as(usize, seeds)) |seed| {
                for (sim.policies) |policy| try rows.append(alloc, .{ .seed = seed, .rate = rate, .weather = wind, .policy = policy });
            }
        }
    }
    return rows.toOwnedSlice(alloc);
}

pub fn main(init: std.process.Init) !void {
    var args = init.minimal.args.iterate();
    _ = args.skip();
    const minutes = try std.fmt.parseInt(u16, args.next() orelse {
        std.debug.print("usage: zig build sweep -- minutes seeds rates weather [workers]\n", .{});
        return error.MissingDuration;
    }, 10);
    if (minutes == 0 or minutes > replay.max_minutes) return error.InvalidDuration;
    const seeds = try std.fmt.parseInt(u16, args.next() orelse return error.MissingSeeds, 10);
    const rates = args.next() orelse return error.MissingRate;
    const weather = args.next() orelse return error.MissingWeather;
    const cpus = std.Thread.getCpuCount() catch 1;
    const limit = if (args.next()) |v| try std.fmt.parseInt(usize, v, 10) else cpus;
    if (limit == 0) return error.InvalidWorkers;
    if (args.next() != null) return error.UnexpectedArgument;

    const alloc = init.arena.allocator();
    const rows = try jobs(alloc, seeds, rates, weather);
    const models = try alloc.alloc(sim.Metro, @min(rows.len, cpus, limit));
    const initial = try alloc.create(sim.Metro);
    initial.* = sim.Metro.london();
    var sweep = Sweep{ .initial = initial, .rows = rows, .ticks = @as(usize, minutes) * 60 * ticks_per_second };
    try sweep.run(init.io, models);

    var buffer: [8192]u8 = undefined;
    var stdout = std.Io.File.stdout().writer(init.io, &buffer);
    const out = &stdout.interface;
    try out.writeAll("minutes,seed,orders_per_min,weather,policy,requested,dropped,queued,airborne,delivered,profit_gbp,mean_wait_s,mean_delivery_s\n");
    for (rows) |r| {
        const v = r.values;
        try out.print("{d},{d},{d},{s},{s},{d},{d},{d},{d},{d},{d},{d},{d}\n", .{ minutes, r.seed, r.rate, @tagName(r.weather), @tagName(r.policy), r.requested, r.dropped, v[0], v[1], v[4], v[2], v[7], v[8] });
    }
    try out.flush();
}

test "reject empty or repeated experiments" {
    const alloc = std.testing.allocator;
    try std.testing.expectError(error.InvalidSeeds, jobs(alloc, 0, "1", "calm"));
    try std.testing.expectError(error.InvalidRate, jobs(alloc, 1, "7501", "calm"));
    try std.testing.expectError(error.InvalidWeather, jobs(alloc, 1, "0", "fog"));
    try std.testing.expectError(error.DuplicateScenario, jobs(alloc, 1, "1,01", "calm"));
    try std.testing.expectError(error.DuplicateScenario, jobs(alloc, 1, "1", "storm,storm"));
}

test "paired workers match individual runs and account for every request" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();
    const initial = try alloc.create(sim.Metro);
    initial.* = sim.Metro.london();
    const models = try alloc.alloc(sim.Metro, 2);
    const rows = try jobs(alloc, 2, "6000", "breeze");
    var one = Sweep{ .rows = rows, .initial = initial, .ticks = 60 };
    var two = one;
    two.rows = try alloc.dupe(Row, rows);
    try one.run(std.testing.io, models[0..1]);
    try two.run(std.testing.io, models);
    try std.testing.expectEqualDeep(one.rows, two.rows);
    try std.testing.expectEqual(12, rows.len);
    for (rows, 0..) |row, i| {
        try std.testing.expectEqual(42 + i / sim.policies.len, row.seed);
        try std.testing.expectEqual(sim.policies[i % sim.policies.len], row.policy);
        try std.testing.expectEqual(rows[i - i % sim.policies.len].requested, row.requested);
        try std.testing.expect(row.values[1] > 768);
    }
    const s = &models[0];
    var outbound: usize = 0;
    for (&s.drones) |*d| outbound += @intFromBool(d.state == .outbound);
    try std.testing.expectEqual(s.requested, s.delivered + s.dropped + s.queued + outbound);
}
