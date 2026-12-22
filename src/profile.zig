// Single-world latency on the same start-of-tick state, independent of the
// multi-world throughput and overlap measured by metal-bench.
const std = @import("std");
const sim = @import("sim.zig");
const scenario = @import("scenario.zig");
const repulsion = @import("repulsion.zig");
const metal = @import("batch.zig");
const now = metal.now;
const ticks = 128;

const Totals = struct {
    tracks: usize = 0,
    candidates: usize = 0,
    predicted: usize = 0,
    parallel: usize = 0,
    serial: f64 = 0,
    collect: f64 = 0,
    evaluate: f64 = 0,
    pack: f64 = 0,
    command: f64 = 0,
    gpu: f64 = 0,

    fn sample(self: *Totals, comptime Model: type, drones: *const @FieldType(Model, "drones"), reverse: bool) !void {
        const n = drones.len;
        const Field = repulsion.Field(n);
        var serial: Field = undefined;
        var adaptive: Field = undefined;
        var batch = Field.Batch{};
        // Alternate CPU order. Both consume the actual drones without advancing them.
        for (0..2) |i| {
            const start = now();
            if ((i == 0) != reverse) {
                serial.buildFor(drones, null);
                self.serial += now() - start;
            } else {
                batch.collect(drones);
                const collected = now();
                adaptive.evaluate(&batch, n, Model.full_threshold);
                self.evaluate += now() - collected;
                self.collect += collected - start;
            }
        }
        if (!std.mem.eql(u8, std.mem.asBytes(&serial.forces), std.mem.asBytes(&adaptive.forces))) return error.ForceMismatch;
        const result = try metal.profileForces(drones, &serial, batch.count);
        self.pack += result.pack_us;
        self.command += result.command_us;
        self.gpu += result.gpu_us;

        // Walk the same hash chains outside the timers. Include distant aliases.
        self.tracks += batch.count;
        self.parallel += @intFromBool(adaptive.parallel);
        for (batch.ids[0..batch.count], 0..) |id, k| {
            self.predicted += @intFromBool(serial.forces[id].predicted != 0);
            for (batch.previous[k]) |first| {
                var other = first;
                while (other != n) : (other = batch.tracks[other].next) self.candidates += 1;
            }
        }
    }
};

fn run(comptime Model: type, out: *std.Io.Writer) !void {
    const n = @typeInfo(@FieldType(Model, "drones")).array.len;
    const Store = struct {
        var world: Model = undefined;
        var control: Model = undefined;
    };
    const world = &Store.world;
    const control = &Store.control;
    for ([_]usize{ n / 10, n }) |rate| {
        world.* = if (Model.kind == .stress) Model.init(scenario.depots, scenario.addresses()) else Model.start();
        world.rate = @floatFromInt(rate);
        for (0..600) |_| world.step(0.25);
        control.* = world.*;
        const start = now();
        for (0..ticks) |_| control.step(0.25);
        const elapsed = now() - start;

        var warm = Totals{};
        try warm.sample(Model, &world.drones, false);
        var totals = Totals{};
        for (0..ticks) |i| {
            try totals.sample(Model, &world.drones, i % 2 == 1);
            world.step(0.25);
        }
        if (world.delivered != control.delivered or world.requested != control.requested) return error.ControlMismatch;
        try out.print("{s},{d},{d},{d},{d},{d},{d},{d}", .{
            @tagName(Model.kind), n, rate, ticks, totals.tracks, totals.candidates, totals.predicted, totals.parallel,
        });
        for ([_]f64{ elapsed, totals.serial, totals.collect, totals.evaluate, totals.pack, totals.command, totals.gpu }) |us|
            try out.print(",{d:.3}", .{us / ticks});
        try out.writeByte('\n');
    }
}

pub fn main(init: std.process.Init) !void {
    try metal.initMetal(sim.Metro, 1, .forces);
    defer metal.batchDeinit();
    var buffer: [4096]u8 = undefined;
    var stdout = std.Io.File.stdout().writer(init.io, &buffer);
    const out = &stdout.interface;
    try out.writeAll("scenario,fleet,orders_per_min,ticks,tracks,candidates,predicted,parallel_ticks,tick_us,serial_us,collect_us,evaluate_us,pack_us,command_us,gpu_us\n");
    inline for (.{ sim.Fleet(60), sim.Fleet(1000), sim.Fleet(3000), sim.Fleet(6000) }) |Model| try run(Model, out);
    inline for (std.enums.values(sim.Kind)) |kind| {
        if (comptime kind.model().metro) try run(kind.model(), out);
    }
    try out.flush();
}
