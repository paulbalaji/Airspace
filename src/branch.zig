const std = @import("std");
const sim = @import("sim.zig");
const replay = @import("replay.zig");
const metrics = @import("metrics.zig");
const Io = std.Io;

const Event = enum { recorded, squall, front };
const events = std.enums.values(Event);

fn futures(comptime Model: type, source: replay.Source, alloc: std.mem.Allocator, start: usize, horizon: usize, weather: bool) !struct { recorded: sim.Policy, states: []Model, weather: bool } {
    if (Model.thesis and weather) return error.InvalidWeather;
    try source.checkWindow(start, horizon);
    const playback = try replay.Playback(Model).init(source, alloc, .verify);
    const states = try alloc.alloc(Model, if (weather) events.len else sim.policies.len);
    try playback.restoreAt(&states[0], start);
    const recorded = states[0].policy;
    // Clone the RNG, backlog and flights before any worker can advance.
    for (states[1..]) |*s| s.* = states[0];
    const Worker = struct {
        fn advance(s: *Model, ticks: usize) void {
            var run = s.run();
            for (0..ticks) |_| run.step(false);
        }
    };
    var group: Io.Group = .init;
    for (states, 0..) |*s, i| {
        if (weather) {
            switch (events[i]) {
                .recorded => {},
                .squall => s.events.toggleStorm(&s.weather, s.elapsed),
                .front => s.events.toggleFront(&s.weather, s.elapsed, Model.metro),
            }
        } else s.policy = sim.policies[i];
        group.async(source.io, Worker.advance, .{ s, horizon });
    }
    try group.await(source.io);
    for (states[1..]) |*s| {
        if (s.requested != states[0].requested or !std.meta.eql(s.random, states[0].random)) return error.DivergentDemand;
    }
    return .{ .recorded = recorded, .states = states, .weather = weather };
}

fn packs(s: anytype, row: usize) f64 {
    if (row != 0) return s.stats[row - 1].energy;
    var total: f64 = 0;
    for (s.stats) |hub| total += hub.energy;
    return total;
}

fn report(out: *Io.Writer, results: anytype, start: usize, horizon: usize) !void {
    const baseline = &results.states[if (results.weather) 0 else @backingInt(results.recorded)];
    const reference = metrics.summaries(baseline);
    try out.writeAll("start_tick,end_tick,recorded_policy,policy,hub,profit_gbp,delivered,dropped,mean_wait_s,delta_profit_gbp,delta_delivered,delta_dropped,delta_mean_wait_s");
    if (results.weather) try out.writeAll(",recorded_wind,event,energy_packs,delta_energy_packs");
    try out.writeByte('\n');
    for (results.states, 0..) |*s, arm| {
        for (metrics.summaries(s), reference, 0..) |row, ref, i| {
            const name = if (i == 0) "network" else @TypeOf(s.*).names[i - 1];
            const dropped: i64 = if (i == 0) s.dropped else s.stats[i - 1].dropped;
            const original: i64 = if (i == 0) baseline.dropped else baseline.stats[i - 1].dropped;
            try out.print("{d},{d},{s},{s},{s},{d:.4},{d:.0},{d},{d:.4},{d:.4},{d:.0},{d},{d:.4}", .{
                start,           start + horizon,    @tagName(results.recorded), @tagName(s.policy), name,
                row[2],          row[4],             dropped,                    row[7],             row[2] - ref[2],
                row[4] - ref[4], dropped - original, row[7] - ref[7],
            });
            if (results.weather) {
                const energy = packs(s, i);
                try out.print(",{s},{s},{d:.4},{d:.4}", .{ @tagName(baseline.weather), @tagName(events[arm]), energy, energy - packs(baseline, i) });
            }
            try out.writeByte('\n');
        }
    }
}

pub fn main(init: std.process.Init) !void {
    const source, const start, const horizon, const weather = try replay.windowArgs(init, .branch);
    defer source.close();
    var buf: [8192]u8 = undefined;
    var stdout = Io.File.stdout().writer(init.io, &buf);
    const out = &stdout.interface;
    switch (source.kind) {
        inline else => |kind| try report(out, try futures(kind.model(), source, init.arena.allocator(), start, horizon, weather), start, horizon),
    }
    try out.flush();
}

test "branch before a closure, keep the recorded policy exact through the last tick" {
    const io = std.testing.io;
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const original = try alloc.create(sim.Metro);
    original.* = sim.Metro.start();
    original.policy = .sjf;
    original.weather = .storm;
    original.rate = 6000;
    try replay.record(io, std.testing.allocator, tmp.dir, "run", 3, original);
    const source = try replay.Source.open(io, tmp.dir, "run");
    defer source.close();

    const start = 479;
    try std.testing.expectError(error.InvalidHorizon, futures(sim.Metro, source, alloc, start, 0, false));
    try std.testing.expectError(error.InvalidHorizon, futures(sim.Metro, source, alloc, source.end, 1, false));
    try std.testing.expectError(error.InvalidHorizon, futures(sim.Metro, source, alloc, start, std.math.maxInt(usize), false));
    const results = try futures(sim.Metro, source, alloc, start, source.end - start, false);
    const unchanged = &results.states[@backingInt(original.policy)];
    try std.testing.expectEqual(original.policy, results.recorded);
    try std.testing.expectEqualDeep(original.stats, unchanged.stats);
    try std.testing.expectEqualDeep(metrics.samples(original), metrics.samples(unchanged));
    for (&original.drones, &unchanged.drones) |*a, *b| {
        try std.testing.expectEqual(a.pos, b.pos);
        try std.testing.expectEqual(a.altitude, b.altitude);
        try std.testing.expectEqual(a.battery, b.battery);
    }
    for (results.states, sim.policies) |*s, policy| {
        try std.testing.expectEqual(policy, s.policy);
        try std.testing.expectEqual(original.weather, s.weather);
        try std.testing.expectEqualDeep(original.random, s.random);
        try std.testing.expectEqual(original.requested, s.requested);
    }
}

test "weather branches keep the saved scheduler and apply viewer events at the chosen tick" {
    const io = std.testing.io;
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const s = try alloc.create(sim.Lisbon);
    s.* = sim.Lisbon.start();
    s.policy = .rate;
    s.weather = .breeze;
    try replay.record(io, std.testing.allocator, tmp.dir, "run", 3, s);
    const source = try replay.Source.open(io, tmp.dir, "run");
    defer source.close();

    const start = 479;
    const results = try futures(sim.Lisbon, source, alloc, start, source.end - start, true);
    try std.testing.expectEqualDeep(s.stats, results.states[0].stats);
    for (results.states) |*state| {
        try std.testing.expectEqual(s.policy, state.policy);
        try std.testing.expectEqualDeep(s.random, state.random);
        try std.testing.expectEqual(s.requested, state.requested);
    }
    try std.testing.expectEqual(sim.Weather.storm, results.states[1].weather);
    try std.testing.expectEqual(sim.Weather.breeze, results.states[1].events.squall.?.previous);
    const front = results.states[2].events.front.?;
    try std.testing.expectEqual(119.75, front.start);
    try std.testing.expect(front.metro);
    try std.testing.expect(packs(&results.states[1], 0) != packs(s, 0));
    try std.testing.expect(packs(&results.states[2], 0) != packs(s, 0));

    var csv: Io.Writer.Allocating = .init(alloc);
    try report(&csv.writer, results, start, source.end - start);
    for (events) |event| {
        const marker = try std.fmt.allocPrint(alloc, ",breeze,{s},", .{@tagName(event)});
        try std.testing.expectEqual(sim.Lisbon.hubs + 1, std.mem.count(u8, csv.written(), marker));
    }
}
