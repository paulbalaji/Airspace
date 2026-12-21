const std = @import("std");
const sim = @import("sim.zig");
const minutes = @import("history.zig").minutes - 1;

fn run(s: *sim.Thesis, policy: sim.Policy, seed: u64, load: usize, sharing: bool) void {
    s.* = sim.Thesis.london();
    s.random = std.Random.DefaultPrng.init(seed);
    s.policy = policy;
    s.rate *= @floatFromInt(load);
    s.sharing = sharing;
    for (0..minutes * 60 * 4) |_| s.step(0.25);
}

fn Row(comptime paired: bool) type {
    return struct { load: usize, seed: u64, runs: [if (paired) 2 else 1]sim.Thesis = undefined };
}

// Each task owns a simulation. The process IO pool limits concurrency,
// running work on the caller when busy. Keep output in experiment order.
pub fn batch(init: std.process.Init, comptime seeds: usize, comptime paired: bool) ![]Row(paired) {
    const loads = [_]usize{ 1, 3 };
    const rows = try init.arena.allocator().alloc(Row(paired), loads.len * sim.policies.len * seeds);
    var group: std.Io.Group = .init;
    var i: usize = 0;
    for (loads) |load| for (sim.policies) |policy| {
        for (42..42 + seeds) |seed| {
            rows[i] = .{ .load = load, .seed = seed };
            for (&rows[i].runs, 0..) |*s, j| group.async(init.io, run, .{ s, policy, seed, load, j == 1 });
            i += 1;
        }
    };
    try group.await(init.io);
    return rows;
}
