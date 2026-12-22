const std = @import("std");
const sim = @import("sim.zig");
const sweep = @import("sweep.zig");
const batch = @import("batch.zig");
const World = sim.Metro;

pub fn main(init: std.process.Init) !void {
    try sweep.cli(init, @This());
}

// Keep the same bounded CPU work queue as a normal sweep.
// Enqueueing one task per world can force the submitter to run a dense
// world inline before it has offered the remaining work.
fn worker(worlds: []World, ticks: usize, next: *std.atomic.Value(usize)) void {
    while (true) {
        const i = next.fetchAdd(1, .monotonic);
        if (i >= worlds.len) return;
        sweep.advance(&worlds[i], ticks, false);
    }
}

fn cpu(io: std.Io, worlds: []World, ticks: usize, cpus: usize) !void {
    var next = std.atomic.Value(usize).init(0);
    var group: std.Io.Group = .init;
    for (1..@min(cpus, worlds.len)) |_| group.async(io, worker, .{ worlds, ticks, &next });
    worker(worlds, ticks, &next);
    try group.await(io);
}

fn run(io: std.Io, worlds: []World, ticks: usize, cpus: usize, metal: bool) !void {
    if (metal) {
        try batch.hybrid(.sweep, worlds, ticks, @max(1, cpus -| 2), false);
    } else try cpu(io, worlds, ticks, cpus);
}

// One sample is eight simulated seconds. At 1,500 orders/minute, 200
// arrivals are expected by then. Avoid allocating a world per row when
// even the busiest scenario is unlikely to justify a Metal probe.
const window = 32;
const min_active = 200;
const takeoff = 3 * window;
const minute = 60 * @import("timeline.zig").ticks_per_second;
comptime {
    if (4 * window + takeoff + 1 > minute) @compileError("Probe would cross a warmup boundary");
}

pub fn accelerate(study: *const sweep.Sweep, io: std.Io, alloc: std.mem.Allocator, cpus: usize) !bool {
    // Spread the tail over all batches. For example, run 66 rows as two groups of 33.
    const batches = (study.rows.len + batch.max_worlds - 1) / batch.max_worlds;
    const size = (study.rows.len + batches - 1) / batches;
    if (size < @max(4, cpus) or study.warmup + study.ticks < 2 * minute) return false;
    for (study.rows) |row| {
        if (row.rate > min_active * minute / window) break;
    } else return false;

    const pool = try alloc.alloc(World, size);
    var ready = false;
    defer if (ready) batch.batchDeinit();
    for (0..batches) |b| {
        const rows = study.rows[b * study.rows.len / batches .. (b + 1) * study.rows.len / batches];
        const worlds = pool[0..rows.len];
        for (rows, worlds) |*row, *s| row.start(s, study.initial);

        try cpu(io, worlds, window, cpus);
        var used: usize = window;
        var metal = false;
        var active: usize = 0;
        var weighted: usize = 0;
        for (worlds) |*s| {
            const count = s.active();
            active += count;
            weighted += count * count;
        }
        if (active >= worlds.len * min_active) {
            // Weight each world by its airborne count. Sparse neighbours
            // should not delay a busy world. At the midpoint of the next
            // window, steady launches would bring the fleet to 1.5x its
            // current size. Delay only if that still looks like a small fleet.
            if (3 * weighted < 2 * active * @import("repulsion.zig").threshold) {
                try cpu(io, worlds, takeoff, cpus);
                used += takeoff;
            }
            if (!ready) {
                try batch.initMetal(size);
                ready = true;
            }
            // Check force bytes before timing. A failed probe or command
            // aborts this invocation before any rows reach stdout.
            try batch.hybrid(.sweep, worlds, 1, @max(1, cpus -| 2), true);
            // CPU samples bracket the hybrid sample as traffic grows.
            const start = batch.now();
            try cpu(io, worlds, window, cpus);
            const mid = batch.now();
            try run(io, worlds, window, cpus, true);
            const end = batch.now();
            try cpu(io, worlds, window, cpus);
            const last = batch.now();
            used += 3 * window + 1;
            const cpu_us = ((mid - start) + (last - end)) / 2;
            const gpu_us = end - mid;
            // Commit once per batch, keeping marginal results on the CPU.
            metal = gpu_us < cpu_us * 0.9;
            std.debug.print("{d} worlds, {d} airborne per world at 8 s, {d} ticks in {d:.0} µs CPU / {d:.0} µs hybrid, continuing on {s}\n", .{
                worlds.len, active / worlds.len, window, cpu_us, gpu_us, if (metal) "Metal" else "CPU",
            });
        }
        if (study.warmup != 0) {
            try run(io, worlds, study.warmup - used, cpus, metal);
            for (rows, worlds) |*row, *s| row.observe(s);
            used = 0;
        }
        try run(io, worlds, study.ticks - used, cpus, metal);
        for (rows, worlds) |*row, *s| row.finish(s);
    }
    return true;
}
