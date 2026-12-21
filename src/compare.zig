const std = @import("std");
const sim = @import("sim.zig");
const history = @import("history.zig");
const metrics = @import("metrics.zig").metrics;

// A final snapshot at minute 359, matching the last historical observation.
// Counts are orders except airborne drones. Empty cells denote undefined means.
const header = "load_x,policy,hub,elapsed_min,requests_count,dropped_count,outbound_count," ++
    "queued_count,airborne_count,profit_gbp,mean_profit_gbp,delivered_count," ++
    "evicted_value_gbp,mean_evicted_value_gbp,mean_wait_s,mean_delivery_s,mean_out_for_delivery_s\n";

fn snapshot(out: *std.Io.Writer, s: *const sim.Thesis, load: usize, hub: ?usize) !void {
    const values = metrics(s, hub);
    const delivered = if (hub) |i| s.stats[i].delivered else s.delivered;
    const dropped = if (hub) |i| s.stats[i].dropped else s.dropped;
    const queued = if (hub) |i| s.queues[i].len else s.queued;
    var outbound: usize = 0;
    for (&s.drones) |*d| {
        if (d.state == .outbound and (hub == null or d.depot == hub.?)) outbound += 1;
    }
    const requests = delivered + dropped + queued + outbound;
    if (hub == null and requests != s.requested) return error.UnaccountedRequest;
    const label = if (hub) |i| ([_][]const u8{ "C2", "C3" })[i] else "network";
    try out.print("{d},{s},{s},{d},{d},{d},{d}", .{ load, @tagName(s.policy), label, history.minutes - 1, requests, dropped, outbound });
    for (values, 0..) |value, i| {
        try out.writeByte(',');
        const defined = switch (i) {
            3, 7, 8, 9 => delivered > 0,
            6 => dropped > 0,
            else => true,
        };
        if (!defined) continue;
        if (!std.math.isFinite(value)) return error.InvalidMetric;
        switch (i) {
            0, 1, 4 => try out.print("{d:.0}", .{value}),
            else => try out.print("{d:.4}", .{value}),
        }
    }
    try out.writeByte('\n');
}

pub fn main(init: std.process.Init) !void {
    var buffer: [4096]u8 = undefined;
    var stdout = std.Io.File.stdout().writer(init.io, &buffer);
    const out = &stdout.interface;
    try out.writeAll(header);
    for ([_]usize{ 1, 3 }) |load| {
        for (sim.policies) |policy| {
            var s = sim.Thesis.london();
            s.policy = policy;
            s.rate *= @floatFromInt(load);
            for (0..(history.minutes - 1) * 60 * 4) |_| s.step(0.25);
            try snapshot(out, &s, load, null);
            for (0..sim.Thesis.hubs) |hub| try snapshot(out, &s, load, hub);
        }
    }
    try out.flush();
}
