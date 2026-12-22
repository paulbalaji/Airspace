const std = @import("std");
const sim = @import("sim.zig");
const scenario = @import("scenario.zig");

// Fixed demand per aircraft. Exclude initialisation, warm-up and reporting.
fn run(comptime n: usize, enabled: bool, io: std.Io, out: *std.Io.Writer, trial: ?usize) !u32 {
    const Model = sim.Fleet(n);
    const Store = struct {
        var model: Model = undefined;
    };
    const s = &Store.model;
    s.* = Model.init(scenario.depots, scenario.addresses());
    s.rate = n;
    for (0..600) |_| s.stepWithRepulsion(0.25, enabled);
    const initial = s.delivered;
    const requests = s.requested;
    var airborne: usize = 0;
    const ticks = 1200;
    const start = std.Io.Timestamp.now(io, .awake);
    for (0..ticks) |_| {
        s.stepWithRepulsion(0.25, enabled);
        airborne += s.active();
    }
    const elapsed = start.durationTo(std.Io.Timestamp.now(io, .awake));
    const ms = @as(f64, @floatFromInt(elapsed.nanoseconds)) / 1e6;
    if (trial) |i| try out.print("{d},{s},{d},", .{ i, if (enabled) "on" else "off", s.requested - requests });
    try out.print("{d},{d},{d},{d},{d},{d:.2},{d:.2},{d:.1}\n", .{ n, s.rate, airborne / ticks, s.delivered - initial, ticks, ms, ms * 1000 / ticks, 250 * ticks / ms });
    return s.requested - requests;
}

const Mode = enum { on, off, both };

pub fn main(init: std.process.Init) !void {
    var args = init.minimal.args.iterate();
    _ = args.skip();
    const option = args.next();
    const mode = if (option) |flag| blk: {
        if (!std.mem.eql(u8, flag, "--repulsion")) return error.UnexpectedArgument;
        break :blk std.meta.stringToEnum(Mode, args.next() orelse "") orelse return error.InvalidRepulsionMode;
    } else Mode.on;
    if (args.next() != null) return error.UnexpectedArgument;
    var buffer: [4096]u8 = undefined;
    var stdout = std.Io.File.stdout().writer(init.io, &buffer);
    const out = &stdout.interface;
    if (mode == .both) try out.writeAll("trial,repulsion,requests,");
    try out.writeAll("fleet,orders_per_min,mean_airborne,delivered,ticks,wall_ms,us_per_tick,sim_seconds_per_wall_second\n");
    inline for (.{ 60, 1000, 3000, 6000 }) |n| {
        if (mode == .both) {
            for (1..7) |trial| {
                const enabled = trial % 2 == 1;
                const first = try run(n, enabled, init.io, out, trial);
                const second = try run(n, !enabled, init.io, out, trial);
                if (first != second) return error.DemandMismatch;
            }
        } else _ = try run(n, mode == .on, init.io, out, null);
    }
    try out.flush();
}
