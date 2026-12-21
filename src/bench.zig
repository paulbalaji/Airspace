const std = @import("std");
const sim = @import("sim.zig");
const scenario = @import("scenario.zig");

// Fixed demand per aircraft. Exclude initialisation, warm-up and reporting.
fn run(comptime n: usize, io: std.Io, out: *std.Io.Writer) !void {
    const Model = sim.Fleet(n);
    const Store = struct {
        var model: Model = undefined;
    };
    const s = &Store.model;
    s.* = Model.init(scenario.depots, scenario.addresses());
    s.rate = n;
    for (0..600) |_| s.step(0.25);
    const initial = s.delivered;
    var airborne: usize = 0;
    const ticks = 1200;
    const start = std.Io.Timestamp.now(io, .awake);
    for (0..ticks) |_| {
        s.step(0.25);
        airborne += s.active();
    }
    const elapsed = start.durationTo(std.Io.Timestamp.now(io, .awake));
    const ms = @as(f64, @floatFromInt(elapsed.nanoseconds)) / 1e6;
    try out.print("{d},{d},{d},{d},{d},{d:.2},{d:.2},{d:.1}\n", .{ n, s.rate, airborne / ticks, s.delivered - initial, ticks, ms, ms * 1000 / ticks, 250 * ticks / ms });
}
pub fn main(init: std.process.Init) !void {
    var buffer: [4096]u8 = undefined;
    var stdout = std.Io.File.stdout().writer(init.io, &buffer);
    const out = &stdout.interface;
    try out.writeAll("fleet,orders_per_min,mean_airborne,delivered,ticks,wall_ms,us_per_tick,sim_seconds_per_wall_second\n");
    inline for (.{ 60, 1000, 3000, 6000 }) |n| try run(n, init.io, out);
    try out.flush();
}
