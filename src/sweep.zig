// Paired Metro experiments. Workers claim independent runs, then the caller
// writes the results in input order, irrespective of completion order.
const std = @import("std");
const sim = @import("sim.zig");
const metrics = @import("metrics.zig");
const replay = @import("replay.zig");
const ticks_per_second = @import("timeline.zig").ticks_per_second;

const City = enum { london, lisbon };

fn fingerprint(initial: anytype) u64 {
    const Model = @TypeOf(initial.*);
    if (Model == sim.Lisbon) return @import("lisbon.zig").fingerprint();

    var hash = std.hash.Wyhash.init(0);
    hash.update(@embedFile("data/metro.bin"));
    hash.update(@embedFile("data/london.bin"));
    hash.update(@embedFile("data/tiles.bin"));
    const metro = @import("metro.zig");
    for (@import("restricted.zig").zones ++ metro.events) |zone| {
        std.hash.autoHash(&hash, zone.len);
        for (zone) |point| hash.update(std.mem.asBytes(&point));
    }
    hash.update(std.mem.asBytes(&metro.windows));
    for (initial.depots[0..Model.hubs], 0..) |point, i| {
        hash.update(std.mem.asBytes(&point));
        std.hash.autoHash(&hash, Model.fleetAt(i));
        std.hash.autoHash(&hash, initial.padsAt(i));
    }
    return hash.final();
}

const Row = struct {
    seed: u64,
    rate: u16,
    weather: sim.Weather,
    policy: sim.Policy,
    requested: u32 = 0,
    dropped: u32 = 0,
    values: metrics.Summary = undefined,
    balanced: bool = false,
    pending_start: usize = 0,
    pending_end: usize = 0,

    pub fn start(row: *const Row, s: anytype, initial: *const @TypeOf(s.*)) void {
        s.* = initial.*;
        s.random = std.Random.DefaultPrng.init(row.seed);
        s.policy = row.policy;
        s.rate = @floatFromInt(row.rate);
        s.weather = row.weather;
    }

    pub fn observe(row: *Row, s: anytype) void {
        row.pending_start = pending(s);
        // Reset observation counters only. Orders keep their original
        // timestamps and all aircraft, charges and queues stay live.
        s.stats = @splat(.{});
        s.delivered = 0;
        s.requested = 0;
        s.dropped = 0;
    }

    pub fn finish(row: *Row, s: anytype) void {
        row.pending_end = pending(s);
        row.balanced = row.pending_start + s.requested == row.pending_end + s.delivered + s.dropped;
        row.requested = s.requested;
        row.dropped = s.dropped;
        row.values = metrics.summary(s, null);
    }
};

fn pending(s: anytype) usize {
    var orders = s.queued;
    for (&s.drones) |*d| orders += @intFromBool(d.state == .outbound);
    return orders;
}

fn advance(s: anytype, ticks: usize, single: bool) void {
    if (single) s.advanceSweep(ticks, true) else s.advanceSweep(ticks, false);
}

pub const Sweep = struct {
    warmup: usize = 0,
    rows: []Row,
    ticks: usize,
    next: std.atomic.Value(usize) = .init(0),
    offsets: []const usize = &.{},

    fn busier(rows: []Row, a: usize, b: usize) bool {
        return rows[a].rate > rows[b].rate;
    }

    // Each demand level has the same weather, seeds and policies. Start
    // expensive runs first without reordering the rows used for output.
    fn orderRates(self: *Sweep, alloc: std.mem.Allocator, rates: []const u8) !void {
        const count = std.mem.countScalar(u8, rates, ',') + 1;
        if (count == 1) return;
        const offsets = try alloc.alloc(usize, count);
        const width = @divExact(self.rows.len, count);
        for (offsets, 0..) |*offset, i| offset.* = i * width;
        std.mem.sort(usize, offsets, self.rows, busier);
        self.offsets = offsets;
    }

    fn Worker(comptime Model: type) type {
        return struct {
            fn work(self: *Sweep, initial: *const Model, s: *Model, single: bool) void {
                const width = if (self.offsets.len == 0) 0 else @divExact(self.rows.len, self.offsets.len);
                while (true) {
                    const ticket = self.next.fetchAdd(1, .monotonic);
                    if (ticket >= self.rows.len) return;
                    const index = if (width == 0) ticket else self.offsets[ticket / width] + ticket % width;
                    const row = &self.rows[index];
                    row.start(s, initial);
                    if (self.warmup > 0) {
                        advance(s, self.warmup, single);
                        row.observe(s);
                    }
                    advance(s, self.ticks, single);
                    row.finish(s);
                }
            }
        };
    }

    fn run(self: *Sweep, io: std.Io, initial: anytype, models: anytype) !void {
        const worker = Worker(@TypeOf(initial.*)).work;
        var group: std.Io.Group = .init;
        for (models[1..]) |*s| group.async(io, worker, .{ self, initial, s, false });
        worker(self, initial, &models[0], models.len == 1);
        try group.await(io);
    }
};

const Options = struct {
    seed_start: u64 = 42,
    warmup: u16 = 0,
    policies: []const sim.Policy = sim.policies,
};

fn parsePolicies(text: []const u8, buf: *[sim.policies.len]sim.Policy) ![]const sim.Policy {
    var parts = std.mem.splitScalar(u8, text, ',');
    var count: usize = 0;
    while (parts.next()) |name| {
        const policy = std.meta.stringToEnum(sim.Policy, name) orelse return error.InvalidPolicy;
        if (std.mem.indexOfScalar(sim.Policy, buf[0..count], policy) != null) return error.DuplicatePolicy;
        buf[count] = policy;
        count += 1;
    }
    return buf[0..count];
}

fn jobs(alloc: std.mem.Allocator, seeds: u16, rates: []const u8, weather: []const u8, options: Options) ![]Row {
    if (seeds == 0 or options.seed_start > std.math.maxInt(u64) - @as(u64, seeds - 1)) return error.InvalidSeeds;
    var rows: std.ArrayList(Row) = .empty;
    errdefer rows.deinit(alloc);
    var seen = std.StaticBitSet(7501).empty;
    var demands = std.mem.splitScalar(u8, rates, ',');
    while (demands.next()) |text| {
        const rate = try std.fmt.parseInt(u16, text, 10);
        if (rate > 7500) return error.InvalidRate;
        if (seen.isSet(rate)) return error.DuplicateScenario;
        seen.set(rate);
        var winds = std.EnumSet(sim.Weather).empty;
        var conditions = std.mem.splitScalar(u8, weather, ',');
        while (conditions.next()) |name| {
            const wind = std.meta.stringToEnum(sim.Weather, name) orelse return error.InvalidWeather;
            if (winds.contains(wind)) return error.DuplicateScenario;
            winds.insert(wind);
            for (0..seeds) |offset| {
                for (options.policies) |policy| try rows.append(alloc, .{ .seed = options.seed_start + offset, .rate = rate, .weather = wind, .policy = policy });
            }
        }
    }
    return rows.toOwnedSlice(alloc);
}

pub fn main(init: std.process.Init) !void {
    try cli(init, null);
}

pub fn cli(init: std.process.Init, comptime accelerator: ?type) !void {
    var args = init.minimal.args.iterate();
    _ = args.skip();
    const minutes = try std.fmt.parseInt(u16, args.next() orelse {
        std.debug.print("usage: zig build sweep -- minutes seeds rates weather [workers] [--city london|lisbon] [--seed-start N] [--warmup minutes] [--policies fcfs,rate]\n", .{});
        return error.MissingDuration;
    }, 10);
    if (minutes == 0 or minutes > replay.max_minutes) return error.InvalidDuration;
    const seeds = try std.fmt.parseInt(u16, args.next() orelse return error.MissingSeeds, 10);
    const rates = args.next() orelse return error.MissingRate;
    const weather = args.next() orelse return error.MissingWeather;
    const cpus = std.Thread.getCpuCount() catch 1;
    var limit = cpus;
    var options: Options = .{};
    var chosen: ?City = null;
    var selected: [sim.policies.len]sim.Policy = undefined;
    var arg = args.next();
    const limited = arg != null and !std.mem.startsWith(u8, arg.?, "--");
    if (limited) {
        limit = try std.fmt.parseInt(usize, arg.?, 10);
        if (limit == 0) return error.InvalidWorkers;
        arg = args.next();
    }
    while (arg) |flag| : (arg = args.next()) {
        const value = args.next() orelse return error.MissingOptionValue;
        if (std.mem.eql(u8, flag, "--city")) {
            if (chosen != null) return error.DuplicateCity;
            chosen = std.meta.stringToEnum(City, value) orelse return error.InvalidCity;
        } else if (std.mem.eql(u8, flag, "--seed-start")) {
            options.seed_start = try std.fmt.parseInt(u64, value, 10);
        } else if (std.mem.eql(u8, flag, "--warmup")) {
            options.warmup = try std.fmt.parseInt(u16, value, 10);
            if (options.warmup > replay.max_minutes - minutes) return error.InvalidDuration;
        } else if (std.mem.eql(u8, flag, "--policies")) {
            options.policies = try parsePolicies(value, &selected);
        } else return error.UnexpectedArgument;
    }
    const alloc = init.arena.allocator();
    const rows = try jobs(alloc, seeds, rates, weather, options);
    var sweep = Sweep{ .warmup = @as(usize, options.warmup) * 60 * ticks_per_second, .rows = rows, .ticks = @as(usize, minutes) * 60 * ticks_per_second };
    const city = chosen orelse .london;
    const identity = switch (city) {
        inline else => |c| blk: {
            const Model = if (c == .london) sim.Metro else sim.Lisbon;
            const initial = try alloc.create(Model);
            initial.* = Model.start();
            if (accelerator == null or limited or !try accelerator.?.accelerate(&sweep, initial, init.io, alloc, cpus)) {
                const models = try alloc.alloc(Model, @min(rows.len, cpus, limit));
                if (models.len > 1 and models.len < rows.len) try sweep.orderRates(alloc, rates);
                try sweep.run(init.io, initial, models);
            }
            break :blk fingerprint(initial);
        },
    };

    for (rows) |r| if (!r.balanced) return error.UnaccountedRequest;
    var buffer: [8192]u8 = undefined;
    var stdout = std.Io.File.stdout().writer(init.io, &buffer);
    const out = &stdout.interface;
    try out.writeAll("minutes,seed,orders_per_min,weather,policy,requested,dropped,queued,airborne,delivered,profit_gbp,mean_wait_s,mean_delivery_s");
    if (options.warmup > 0) try out.writeAll(",warmup_minutes,pending_start,pending_end");
    try out.writeAll(",city,scenario_fingerprint\n");
    for (rows) |r| {
        const v = r.values;
        try out.print("{d},{d},{d},{s},{s},{d},{d},{d},{d},{d},{d},{d},{d}", .{ minutes, r.seed, r.rate, @tagName(r.weather), @tagName(r.policy), r.requested, r.dropped, v[0], v[1], v[4], v[2], v[7], v[8] });
        if (options.warmup > 0) try out.print(",{d},{d},{d}", .{ options.warmup, r.pending_start, r.pending_end });
        try out.print(",{s},{x:0>16}\n", .{ @tagName(city), identity });
    }
    try out.flush();
}

test "reject empty or repeated experiments" {
    const alloc = std.testing.allocator;
    try std.testing.expectError(error.InvalidSeeds, jobs(alloc, 0, "1", "calm", .{}));
    try std.testing.expectError(error.InvalidRate, jobs(alloc, 1, "7501", "calm", .{}));
    try std.testing.expectError(error.InvalidWeather, jobs(alloc, 1, "0", "fog", .{}));
    try std.testing.expectError(error.DuplicateScenario, jobs(alloc, 1, "1,01", "calm", .{}));
    try std.testing.expectError(error.DuplicateScenario, jobs(alloc, 1, "1", "storm,storm", .{}));
}

test "paired workers match individual runs and account for every request" {
    try checkWorkers(sim.Metro);
    try checkWorkers(sim.Lisbon);
}

fn checkWorkers(comptime Model: type) !void {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();
    const initial = try alloc.create(Model);
    initial.* = Model.start();
    const models = try alloc.alloc(Model, 2);
    const rows = try jobs(alloc, 2, "6000", "breeze", .{});
    var one = Sweep{ .rows = rows, .ticks = 60 };
    var two = one;
    two.rows = try alloc.dupe(Row, rows);
    try one.run(std.testing.io, initial, models[0..1]);
    try two.run(std.testing.io, initial, models);
    try std.testing.expectEqualDeep(one.rows, two.rows);
    try std.testing.expectEqual(12, rows.len);
    for (rows, 0..) |row, i| {
        try std.testing.expect(row.balanced);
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

test "warmup preserves outstanding orders and the original flight trajectory" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();
    var selected: [sim.policies.len]sim.Policy = undefined;
    try std.testing.expectError(error.InvalidPolicy, parsePolicies("", &selected));
    try std.testing.expectError(error.DuplicatePolicy, parsePolicies("rate,rate", &selected));
    try std.testing.expectError(error.InvalidSeeds, jobs(alloc, 2, "6000", "calm", .{ .seed_start = std.math.maxInt(u64) }));
    const rows = try jobs(alloc, 1, "6000", "storm", .{
        .seed_start = 1000,
        .policies = try parsePolicies("rate,fcfs", &selected),
    });
    try std.testing.expectEqual(sim.Policy.rate, rows[0].policy);
    try std.testing.expectEqual(sim.Policy.fcfs, rows[1].policy);
    try std.testing.expectEqual(2, rows.len);
    const initial = try alloc.create(sim.Metro);
    initial.* = sim.Metro.start();
    const s = try alloc.create(sim.Metro);
    const reference = try alloc.create(sim.Metro);
    reference.* = initial.*;
    reference.random = std.Random.DefaultPrng.init(1000);
    reference.weather = .storm;
    reference.rate = 6000;
    reference.policy = .rate;
    for (0..240) |_| reference.step(0.25);
    const start = pending(reference);
    const requests = reference.requested;
    const deliveries = reference.delivered;
    const drops = reference.dropped;
    try std.testing.expect(start > 0 and deliveries > 0);
    reference.stats = @splat(.{});
    for (0..120) |_| reference.step(0.25);
    var sweep = Sweep{ .rows = rows[0..1], .warmup = 240, .ticks = 120 };
    Sweep.Worker(sim.Metro).work(&sweep, initial, s, false);
    try std.testing.expect(rows[0].balanced);
    try std.testing.expectEqual(start, rows[0].pending_start);
    try std.testing.expectEqual(pending(reference), rows[0].pending_end);
    try std.testing.expectEqual(reference.requested - requests, rows[0].requested);
    try std.testing.expectEqual(reference.dropped - drops, rows[0].dropped);
    try std.testing.expectEqual(reference.delivered - deliveries, s.delivered);
    try std.testing.expectEqualDeep(reference.random, s.random);
    try std.testing.expectEqualDeep(reference.stats, s.stats);
    try std.testing.expectEqual(metrics.summary(reference, null), rows[0].values);
    var assigned: usize = 0;
    for (&s.drones, &reference.drones) |*d, *r| {
        assigned += @intFromBool(r.altitude != 0);
        try std.testing.expectEqual(0, d.altitude);
        try std.testing.expectEqual(r.state, d.state);
        try std.testing.expectEqual(r.pos, d.pos);
        try std.testing.expectEqual(r.target, d.target);
        try std.testing.expectEqual(r.route.index, d.route.index);
        try std.testing.expectEqual(r.battery, d.battery);
    }
    try std.testing.expectEqual(reference.active(), assigned);
    try std.testing.expect(assigned > 0);
}

test "busy CPU runs start first without moving paired rows or warmup results" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();
    const initial = try alloc.create(sim.Metro);
    initial.* = sim.Metro.start();
    const rates = "100,6000,450";
    const rows = try jobs(alloc, 2, rates, "storm,calm", .{ .policies = &.{ .llv, .fcfs } });
    var serial = Sweep{ .rows = rows, .warmup = 24, .ticks = 40 };
    var parallel = serial;
    parallel.rows = try alloc.dupe(Row, rows);
    try parallel.orderRates(alloc, rates);
    try std.testing.expectEqualSlices(usize, &.{ 8, 16, 0 }, parallel.offsets);
    const models = try alloc.alloc(sim.Metro, 3);
    try serial.run(std.testing.io, initial, models[0..1]);
    try parallel.run(std.testing.io, initial, models);
    try std.testing.expectEqualDeep(serial.rows, parallel.rows);
}
