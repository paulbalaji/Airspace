const std = @import("std");
const sweep = @import("sweep.zig");
const batch = @import("batch.zig");

pub fn main(init: std.process.Init) !void {
    try sweep.cli(init, @This());
}

// Keep the same bounded CPU work queue as a normal sweep.
// Enqueueing one task per world can force the submitter to run a dense
// world inline before it has offered the remaining work.
fn Worker(comptime Model: type) type {
    return struct {
        fn work(worlds: []Model, ticks: usize, next: *std.atomic.Value(usize)) void {
            while (true) {
                const i = next.fetchAdd(1, .monotonic);
                if (i >= worlds.len) return;
                // Keep the calibration sample comparable to a full tick after takeoff.
                for (0..ticks) |_| worlds[i].stepSweep(0.25, false);
            }
        }
    };
}

fn cpu(io: std.Io, worlds: anytype, ticks: usize, cpus: usize) !void {
    var next = std.atomic.Value(usize).init(0);
    const worker = Worker(@TypeOf(worlds[0])).work;
    var group: std.Io.Group = .init;
    for (1..@min(cpus, worlds.len)) |_| group.async(io, worker, .{ worlds, ticks, &next });
    worker(worlds, ticks, &next);
    try group.await(io);
}

fn run(io: std.Io, worlds: anytype, ticks: usize, cpus: usize, metal: bool) !void {
    if (metal) {
        try batch.hybrid(.sweep, worlds, ticks, @max(1, cpus -| 2), false, .flight);
    } else try cpu(io, worlds, ticks, cpus);
}

// One sample is eight simulated seconds. At 1,500 orders/minute, 200
// arrivals are expected by then. Avoid allocating a world per row when
// even the busiest scenario is unlikely to justify a Metal probe.
const window = 32;
const min_active = 200;
const sample_ticks = 3 * window;
const ticks_per_second = @import("timeline.zig").ticks_per_second;
const minute = 60 * ticks_per_second;
const checked_ticks = 2;
const probe = window + checked_ticks + sample_ticks;
comptime {
    if (probe + sample_ticks > minute) @compileError("Probe would cross a warmup boundary");
}

// Sampling advances live worlds. Finish before any warmup reset and
// reserve at least half the run for the chosen backend.
fn sampleFits(warmup: usize, ticks: usize, end: usize) bool {
    return (warmup == 0 or end <= warmup) and 2 * end <= warmup + ticks;
}

pub fn accelerate(study: *const sweep.Sweep, initial: anytype, io: std.Io, alloc: std.mem.Allocator, cpus: usize) !bool {
    // Spread the tail over all batches. For example, run 66 rows as two groups of 33.
    const batches = (study.rows.len + batch.max_worlds - 1) / batch.max_worlds;
    const size = (study.rows.len + batches - 1) / batches;
    if (size < @max(4, cpus) or study.warmup + study.ticks < 2 * minute) return false;
    for (study.rows) |row| {
        if (row.rate > min_active * minute / window) break;
    } else return false;

    const World = @TypeOf(initial.*);
    const pool = try alloc.alloc(World, size);
    var ready = false;
    defer if (ready) batch.batchDeinit();
    for (0..batches) |b| {
        const rows = study.rows[b * study.rows.len / batches .. (b + 1) * study.rows.len / batches];
        const worlds = pool[0..rows.len];
        for (rows, worlds) |*row, *s| row.start(s, initial);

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
            // With steady launches, the next two windows have 1.5x and
            // 2.5x the current fleet at their midpoints. Weight by aircraft
            // so quiet neighbours don't delay a busy world.
            const target = 2 * active * @import("repulsion.zig").threshold;
            if (3 * weighted < target) {
                const extended = probe + 2 * sample_ticks;
                const delay: usize = if (5 * weighted < target and sampleFits(study.warmup, study.ticks, extended))
                    2 * sample_ticks
                else
                    sample_ticks;
                try cpu(io, worlds, delay, cpus);
                used += delay;
            }
            if (!ready) {
                try batch.initMetal(World, size, .flight);
                ready = true;
            }
            // Check forces and motion before timing. A failed probe or command
            // aborts this invocation before any rows reach stdout.
            try batch.hybrid(.sweep, worlds, checked_ticks, @max(1, cpus -| 2), true, .flight);
            used += checked_ticks;
            const retry_end = used + 2 * sample_ticks;
            while (true) {
                // CPU samples bracket the hybrid sample as traffic grows.
                const start = batch.now();
                try cpu(io, worlds, window, cpus);
                const mid = batch.now();
                try run(io, worlds, window, cpus, true);
                const end = batch.now();
                try cpu(io, worlds, window, cpus);
                const last = batch.now();
                used += sample_ticks;
                const cpu_us = ((mid - start) + (last - end)) / 2;
                const gpu_us = end - mid;
                metal = gpu_us < cpu_us * 0.9;
                const retry = !metal and used < retry_end and sampleFits(study.warmup, study.ticks, retry_end);
                std.debug.print("{d} worlds, {d} airborne per world at 8 s, probe at {d} s, {d} ticks in {d:.0} µs CPU / {d:.0} µs hybrid, {s}\n", .{
                    worlds.len, active / worlds.len, (used - sample_ticks) / ticks_per_second, window, cpu_us, gpu_us, if (retry) "sampling again" else if (metal) "continuing on Metal (flight)" else "continuing on CPU",
                });
                if (!retry) break;
            }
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

test {
    _ = batch;
}

test "Metal sweep switches once more only within the calibration budget" {
    const early = probe + sample_ticks;
    const delayed = early + 2 * sample_ticks;
    try std.testing.expect(sampleFits(0, 2 * minute, early));
    try std.testing.expect(!sampleFits(0, 2 * minute, delayed));
    try std.testing.expect(!sampleFits(minute, 4 * minute, delayed));
    try std.testing.expect(sampleFits(2 * minute, 3 * minute, delayed));
    try std.testing.expect(sampleFits(delayed, delayed, delayed));
    try std.testing.expect(!sampleFits(delayed - 1, delayed + 1, delayed));
    try std.testing.expect(!sampleFits(0, 2 * delayed - 1, delayed));
}
