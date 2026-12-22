const std = @import("std");
const sim = @import("sim.zig");
const replay = @import("replay.zig");
const metrics = @import("metrics.zig");
const Io = std.Io;

fn futures(comptime Model: type, source: replay.Source, alloc: std.mem.Allocator, start: usize, horizon: usize) !struct { recorded: sim.Policy, states: []Model } {
    try source.checkWindow(start, horizon);
    const run = try replay.Playback(Model).init(source, alloc);
    const states = try alloc.alloc(Model, sim.policies.len);
    try run.restoreAt(&states[0], start);
    const recorded = states[0].policy;
    // Clone the RNG, backlog and flights before any worker can advance.
    for (states[1..]) |*s| s.* = states[0];
    const Worker = struct {
        fn advance(s: *Model, ticks: usize) void {
            for (0..ticks) |_| s.stepSerial(0.25);
        }
    };
    var group: Io.Group = .init;
    for (states, sim.policies) |*s, policy| {
        s.policy = policy;
        group.async(source.io, Worker.advance, .{ s, horizon });
    }
    try group.await(source.io);
    for (states[1..]) |*s| {
        if (s.requested != states[0].requested or !std.meta.eql(s.random, states[0].random)) return error.DivergentDemand;
    }
    return .{ .recorded = recorded, .states = states };
}

fn report(out: *Io.Writer, results: anytype, start: usize, horizon: usize) !void {
    const baseline = &results.states[@intFromEnum(results.recorded)];
    const reference = metrics.samples(baseline);
    try out.writeAll("start_tick,end_tick,recorded_policy,policy,hub,profit_gbp,delivered,dropped,mean_wait_s,delta_profit_gbp,delta_delivered,delta_dropped,delta_mean_wait_s\n");
    for (results.states) |*s| {
        for (metrics.samples(s), reference, 0..) |row, ref, i| {
            const name = if (i == 0) "network" else @TypeOf(s.*).names[i - 1];
            const dropped: i64 = if (i == 0) s.dropped else s.stats[i - 1].dropped;
            const original: i64 = if (i == 0) baseline.dropped else baseline.stats[i - 1].dropped;
            try out.print("{d},{d},{s},{s},{s},{d:.4},{d:.0},{d},{d:.4},{d:.4},{d:.0},{d},{d:.4}\n", .{
                start,            start + horizon,    @tagName(results.recorded), @tagName(s.policy), name,
                @as(f64, row[2]), row[4],             dropped,                    @as(f64, row[7]),   @as(f64, row[2]) - ref[2],
                row[4] - ref[4],  dropped - original, @as(f64, row[7]) - ref[7],
            });
        }
    }
}

pub fn main(init: std.process.Init) !void {
    const source, const start, const horizon = try replay.windowArgs(init, "branch");
    defer source.close();
    var buf: [8192]u8 = undefined;
    var stdout = Io.File.stdout().writer(init.io, &buf);
    const out = &stdout.interface;
    switch (source.kind) {
        .thesis => try report(out, try futures(sim.Thesis, source, init.arena.allocator(), start, horizon), start, horizon),
        .stress => try report(out, try futures(sim.Fleet(3000), source, init.arena.allocator(), start, horizon), start, horizon),
        .metro => try report(out, try futures(sim.Metro, source, init.arena.allocator(), start, horizon), start, horizon),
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
    original.* = sim.Metro.london();
    original.policy = .sjf;
    original.weather = .storm;
    original.rate = 6000;
    try replay.record(io, std.testing.allocator, tmp.dir, "run", 3, original);
    const source = try replay.Source.open(io, tmp.dir, "run");
    defer source.close();

    const start = 479;
    try std.testing.expectError(error.InvalidHorizon, futures(sim.Metro, source, alloc, start, 0));
    try std.testing.expectError(error.InvalidHorizon, futures(sim.Metro, source, alloc, source.end, 1));
    try std.testing.expectError(error.InvalidHorizon, futures(sim.Metro, source, alloc, start, std.math.maxInt(usize)));
    const results = try futures(sim.Metro, source, alloc, start, source.end - start);
    const unchanged = &results.states[@intFromEnum(original.policy)];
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
