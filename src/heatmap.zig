const std = @import("std");
const replay = @import("replay.zig");
const sim = @import("sim.zig");
const Io = std.Io;

// 100 m cells over each city extract (src/data/README.md). Even if all
// 6,000 drones occupy one cell for a day, its 2,073,600,000 ticks fit u32.
pub const Cell = struct {
    airborne: u32 = 0,
    pulses: u32 = 0,
    queued: u32 = 0,
};
pub const west = -70;
pub const north = -55;
pub const Grid = [110][180]Cell;

pub fn cell(grid: *Grid, p: sim.Point) !*Cell {
    const x = @floor(p.x / 100) - west;
    const z = @floor(p.z / 100) - north;
    if (!(x >= 0 and x < grid[0].len and z >= 0 and z < grid.len)) return error.OutsideMap;
    return &grid[@intFromFloat(z)][@intFromFloat(x)];
}

// Each worker owns its decoder scratch, simulation and cell totals. The
// checkpoint index and positional file handle are read-only during export.
fn Worker(comptime Model: type) type {
    return struct {
        playback: replay.Playback(Model),
        state: Model,
        grid: Grid,
        failure: ?anyerror = null,

        fn run(self: *@This(), start: usize, end: usize, index: usize, workers: usize) void {
            self.collectBlocks(start, end, index, workers) catch |err| {
                self.failure = err;
            };
        }

        fn collectBlocks(self: *@This(), start: usize, end: usize, index: usize, workers: usize) !void {
            var block = (start / replay.interval + index) * replay.interval;
            while (block < end) : (block += workers * replay.interval) {
                const first = @max(start, block);
                const last = @min(end, block + replay.interval);
                try self.playback.restoreAt(&self.state, first);
                // With enough independent intervals, avoid nesting the
                // simulator's four-way movement and repulsion dispatches.
                if (workers >= @import("repulsion.zig").lanes) {
                    try sample(&self.grid, &self.state, last - first, false);
                } else try advance(&self.grid, &self.state, last - first);
            }
        }
    };
}

fn collect(comptime Model: type, source: replay.Source, alloc: std.mem.Allocator, start: usize, horizon: usize) !*Grid {
    try source.checkWindow(start, horizon);
    const playback = try replay.Playback(Model).init(source, alloc);
    const end = start + horizon;
    const blocks = (end - 1) / replay.interval - start / replay.interval + 1;
    // Use the fewest workers that can cover the window in the same number
    // of rounds. For example, 16 blocks on 15 cores need only 8 decoders.
    const rounds = std.math.divCeil(usize, blocks, std.Thread.getCpuCount() catch 1) catch unreachable;
    const count = std.math.divCeil(usize, blocks, rounds) catch unreachable;
    const workers = try alloc.alloc(Worker(Model), count);
    for (workers, 0..) |*worker, i| {
        worker.playback = playback;
        if (i != 0) worker.playback.scratch = try alloc.alloc(u8, playback.scratch.len);
        worker.grid = @splat(@splat(.{}));
        worker.failure = null;
    }
    var group: Io.Group = .init;
    for (workers[1..], 1..) |*worker, i| group.async(source.io, Worker(Model).run, .{ worker, start, end, i, count });
    workers[0].run(start, end, 0, count);
    try group.await(source.io);
    for (workers) |*worker| if (worker.failure) |err| return err;
    const grid = &workers[0].grid;
    for (workers[1..]) |*worker| {
        for (grid, &worker.grid) |*dst, *src| for (dst, src) |*a, *b| {
            a.airborne += b.airborne;
            a.pulses += b.pulses;
            a.queued += b.queued;
        };
    }
    return grid;
}

// Sample after each tick, so splitting a window at any tick preserves counts.
pub fn advance(grid: *Grid, state: anytype, ticks: usize) !void {
    try sample(grid, state, ticks, true);
}

fn sample(grid: *Grid, state: anytype, ticks: usize, comptime parallel: bool) !void {
    for (0..ticks) |_| {
        if (parallel) state.step(0.25) else state.stepSerial(0.25);
        for (&state.drones) |*drone| {
            if (drone.state != .outbound and drone.state != .returning) continue;
            const point = try cell(grid, drone.pos);
            point.airborne += 1;
            point.pulses += @intFromBool(drone.pulse_start == state.elapsed);
        }
        for (&state.queues, 0..) |*q, i| {
            if (q.len == 0) continue;
            const depot = try cell(grid, state.depots[i]);
            depot.queued += @intCast(q.len);
        }
    }
}

fn centre(index: usize, origin: i32) i32 {
    return (@as(i32, @intCast(index)) + origin) * 100 + 50;
}

fn report(out: *Io.Writer, grid: *const Grid) !void {
    try out.writeAll("east_m,south_m,airborne_drone_s,avoidance_pulses,queued_order_s\n");
    for (grid, 0..) |*row, z| for (row, 0..) |c, x| {
        if (c.airborne == 0 and c.queued == 0) continue;
        try out.print("{d},{d},{d:.2},{d},{d:.2}\n", .{
            centre(x, west),                            centre(z, north),
            @as(f64, @floatFromInt(c.airborne)) * 0.25, c.pulses,
            @as(f64, @floatFromInt(c.queued)) * 0.25,
        });
    };
}

pub fn main(init: std.process.Init) !void {
    const source, const start, const horizon = try replay.windowArgs(init, "heatmap");
    defer source.close();
    const grid = switch (source.kind) {
        inline else => |kind| try collect(kind.model(), source, init.arena.allocator(), start, horizon),
    };
    var buf: [8192]u8 = undefined;
    var stdout = Io.File.stdout().writer(init.io, &buf);
    try report(&stdout.interface, grid);
    try stdout.interface.flush();
}

test "heatmap uses cell centres, signed coordinates and exact quarter seconds" {
    const grid = try std.testing.allocator.create(Grid);
    defer std.testing.allocator.destroy(grid);
    grid.* = @splat(@splat(.{}));
    const p = @import("scenario.zig").p;
    try std.testing.expectError(error.OutsideMap, cell(grid, p(11000, 0)));
    (try cell(grid, p(-0.01, -100))).* = .{ .airborne = 7, .pulses = 1 };
    (try cell(grid, p(0, 0))).queued = 9;
    var bytes: [256]u8 = undefined;
    var out = Io.Writer.fixed(&bytes);
    try report(&out, grid);
    try std.testing.expectEqualStrings("east_m,south_m,airborne_drone_s,avoidance_pulses,queued_order_s\n-50,-50,1.75,1,0.00\n50,50,0.00,0,2.25\n", out.buffered());
}

test "replayed cell totals match a direct flight trace across a checkpoint" {
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();
    var trace = sim.Thesis.start();
    trace.rate = 60;
    var recorded = trace;
    try replay.record(io, alloc, tmp.dir, "run", 5, &recorded);
    const source = try replay.Source.open(io, tmp.dir, "run");
    defer source.close();
    const start = 481;
    try std.testing.expectError(error.InvalidHorizon, collect(sim.Thesis, source, alloc, start, source.end - start + 1));
    const grid = try collect(sim.Thesis, source, alloc, start, source.end - start);
    const partial = try alloc.create(Grid);
    partial.* = @splat(@splat(.{}));
    try (try replay.Playback(sim.Thesis).init(source, alloc)).restoreAt(&recorded, start);
    try advance(partial, &recorded, 32);
    try advance(partial, &recorded, source.end - start - 32);
    try std.testing.expectEqualDeep(grid.*, partial.*);

    var expected = Cell{};
    for (0..start) |_| trace.step(0.25);
    for (start..source.end) |_| {
        const before = trace.elapsed;
        trace.step(0.25);
        expected.airborne += @intCast(trace.active());
        expected.queued += @intCast(trace.queued);
        for (&trace.drones) |*d| expected.pulses += @intFromBool(d.pulse_start > before);
    }
    var total = Cell{};
    for (grid) |*row| for (row) |c| {
        total.airborne += c.airborne;
        total.queued += c.queued;
        total.pulses += c.pulses;
    };
    try std.testing.expectEqualDeep(expected, total);
    try std.testing.expect(total.airborne > 0 and total.queued > 0 and total.pulses > 0);
}

test "heatmap export matches every cell across partial and exact checkpoint boundaries" {
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();
    var state = sim.Thesis.start();
    state.rate = 60;
    try replay.record(io, std.testing.allocator, tmp.dir, "blocks", 11, &state);
    const source = try replay.Source.open(io, tmp.dir, "blocks");
    defer source.close();

    const k = replay.interval;
    const expected = try alloc.create(Grid);
    for ([_][2]usize{ .{ k - 1, 2 }, .{ k, k }, .{ k + 1, 3 * k - 1 }, .{ 7, source.end - 7 } }) |window| {
        const start, const ticks = window;
        state = sim.Thesis.start();
        state.rate = 60;
        for (0..start) |_| state.step(0.25);
        expected.* = @splat(@splat(.{}));
        try advance(expected, &state, ticks);
        const actual = try collect(sim.Thesis, source, alloc, start, ticks);
        try std.testing.expectEqualSlices(u8, std.mem.asBytes(expected), std.mem.asBytes(actual));
    }
}
