const std = @import("std");
const sim = @import("sim.zig");
const metrics = @import("metrics.zig").metrics;

fn check(s: *const sim.Thesis) !void {
    var outbound: usize = 0;
    for (&s.drones) |*d| {
        if (d.state == .outbound) outbound += 1;
    }
    if (s.requested != s.delivered + s.queued + s.dropped + outbound) return error.UnaccountedRequest;
}

pub fn main(init: std.process.Init) !void {
    var buf: [4096]u8 = undefined;
    var stdout = std.Io.File.stdout().writer(init.io, &buf);
    const out = &stdout.interface;
    try out.writeAll("seed,load_x,policy,requests,transfers,transferred_deliveries,local_delivered,shared_delivered,local_dropped,shared_dropped,local_profit_gbp,shared_profit_gbp,local_delivery_s,shared_delivery_s\n");
    for (try @import("experiments.zig").batch(init, 5, true)) |*row| {
        const local = &row.runs[0];
        const shared = &row.runs[1];
        try check(local);
        try check(shared);
        if (local.requested != shared.requested or !std.meta.eql(local.random, shared.random)) return error.DemandMismatch;
        const a = metrics(local, null);
        const b = metrics(shared, null);
        try out.print("{d},{d},{s},{d},{d},{d},{d},{d},{d},{d},{d:.4},{d:.4},{d:.2},{d:.2}\n", .{ row.seed, row.load, @tagName(local.policy), local.requested, shared.transfers, shared.transferred_deliveries, local.delivered, shared.delivered, local.dropped, shared.dropped, a[2], b[2], a[8], b[8] });
    }
    try out.flush();
}
