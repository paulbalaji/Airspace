const std = @import("std");
const replay = @import("replay.zig");
const sim = @import("sim.zig");
const heat = @import("heat_index.zig");
const Index = heat.Index;
const Io = std.Io;

// 100 m cells over each delivery area (src/data/README.md). Even if all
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
        cache: ?*const Index,
        state: Model,
        grid: Grid,
        failure: ?anyerror = null,
        output: ?Io.Writer.Allocating = null,

        fn run(self: *@This(), start: usize, end: usize, index: usize, workers: usize) void {
            self.collectBlocks(start, end, index, workers) catch |err| {
                self.failure = err;
                return;
            };
            if (self.output) |*out| {
                self.encode(out, start / replay.interval + index) catch |err| {
                    self.failure = err;
                };
            }
        }

        // The indexer assigns exactly one interval per worker in each batch.
        // Compress before the join so only ordered writes remain serial.
        fn encode(self: *@This(), out: *Io.Writer.Allocating, i: usize) !void {
            const b = self.playback.blocks[i];
            const seed = heat.checksum(Model.kind, i * replay.interval, b.len, b.hash, self.playback.restoredPayload(i));
            var compressed = try Io.Writer.Allocating.initCapacity(std.heap.page_allocator, @sizeOf(Grid));
            defer compressed.deinit();
            var window: [std.compress.flate.max_window_len]u8 = undefined;
            out.clearRetainingCapacity();
            try heat.flushGrid(&out.writer, &self.grid, seed, &compressed, &window);
        }

        // Only the first worker can start partway through an interval.
        // Its grid is still empty, so a failed subtraction can be discarded.
        fn suffix(self: *@This(), cache: *const Index, block: usize, skipped: usize) !void {
            try cache.add(block, &self.grid);
            try self.playback.restoreAt(&self.state, block);
            var prefix: Grid = @splat(@splat(.{}));
            try advance(&prefix, &self.state, skipped);
            if (!subtract(&self.grid, &prefix)) return error.InvalidIndex;
        }

        fn collectBlocks(self: *@This(), start: usize, end: usize, index: usize, workers: usize) !void {
            var block = (start / replay.interval + index) * replay.interval;
            while (block < end) : (block += workers * replay.interval) {
                const first = @max(start, block);
                const last = @min(end, block + replay.interval);
                if (self.cache) |cache| {
                    if (last - first == replay.interval) {
                        if (cache.add(first, &self.grid)) |_| continue else |_| {}
                    } else if (first > block and first - block <= replay.interval / 2 and end > block + replay.interval) {
                        if (self.suffix(cache, block, first - block)) |_| continue else |_| {
                            self.grid = @splat(@splat(.{}));
                        }
                    }
                }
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
    const playback = try replay.Playback(Model).init(source, alloc, .verify);
    const end = start + horizon;
    const blocks = (end - 1) / replay.interval - start / replay.interval + 1;
    const full = (start + replay.interval - 1) / replay.interval < end / replay.interval;
    const suffix = blocks > 1 and start % replay.interval <= replay.interval / 2;
    var cache: ?Index = if (full or suffix) Index.open(playback, alloc) catch null else null;
    defer if (cache) |*idx| idx.deinit();
    const workers = try makeWorkers(Model, playback, alloc, blocks, if (cache) |*idx| idx else null);
    try runWorkers(Model, workers, start, end);
    const grid = &workers[0].grid;
    for (workers[1..]) |*worker| merge(grid, &worker.grid);
    return grid;
}

fn makeWorkers(comptime Model: type, playback: replay.Playback(Model), alloc: std.mem.Allocator, blocks: usize, cache: ?*const Index) ![]Worker(Model) {
    // Use the fewest workers that can cover the window in the same number
    // of rounds. For example, 16 blocks on 15 cores need only 8 decoders.
    const rounds = std.math.divCeil(usize, blocks, std.Thread.getCpuCount() catch 1) catch unreachable;
    const count = std.math.divCeil(usize, blocks, rounds) catch unreachable;
    const workers = try alloc.alloc(Worker(Model), count);
    for (workers, 0..) |*worker, i| {
        worker.cache = cache;
        worker.playback = playback;
        if (i != 0) worker.playback.scratch = try alloc.alloc(u8, playback.scratch.len);
        worker.grid = @splat(@splat(.{}));
        worker.failure = null;
        worker.output = null;
    }
    return workers;
}

fn runWorkers(comptime Model: type, workers: []Worker(Model), start: usize, end: usize) !void {
    const count = workers.len;
    const source = workers[0].playback.source;
    var group: Io.Group = .init;
    for (workers[1..], 1..) |*worker, i| group.async(source.io, Worker(Model).run, .{ worker, start, end, i, count });
    workers[0].run(start, end, 0, count);
    try group.await(source.io);
    for (workers) |*worker| if (worker.failure) |err| return err;
}

pub fn buildIndex(comptime Model: type, source: replay.Source, alloc: std.mem.Allocator) !void {
    if (source.version < 3) return error.UnsupportedReplay;
    const blocks = source.end / replay.interval;
    if (blocks == 0) return error.InvalidDuration;
    const name = try std.fmt.allocPrint(alloc, "{s}.heatmap", .{source.path});
    var out = try replay.createNew(source.io, source.dir, name);
    defer out.deinit(source.io);
    const playback = try replay.Playback(Model).init(source, alloc, .verify);
    const workers = try makeWorkers(Model, playback, alloc, blocks, null);
    // Validate the final checkpoint even though it starts no complete interval.
    try playback.restoreAt(&workers[0].state, blocks * replay.interval);
    var buffer: [65536]u8 = undefined;
    var file = out.file.writer(source.io, &buffer);
    // Only the indexer needs a private output buffer per worker.
    for (workers) |*worker| worker.output = .init(std.heap.page_allocator);
    defer for (workers) |*worker| worker.output.?.deinit();
    try file.interface.writeAll(heat.magic);
    // One complete interval per worker. Flush each batch in tick order,
    // reusing its grids and decoder scratch instead of buffering a day.
    var base: usize = 0;
    while (base < blocks) : (base += workers.len) {
        const batch = workers[0..@min(workers.len, blocks - base)];
        try runWorkers(Model, batch, base * replay.interval, (base + batch.len) * replay.interval);
        for (batch) |*worker| try file.interface.writeAll(worker.output.?.written());
    }
    try file.interface.flush();
    try out.link(source.io);
}

// Discard the entire first interval on failure.
pub fn subtract(grid: *Grid, prefix: *const Grid) bool {
    for (grid, prefix) |*dst, *src| for (dst, src) |*a, *b| {
        if (a.airborne < b.airborne or a.pulses < b.pulses or a.queued < b.queued) return false;
        a.airborne -= b.airborne;
        a.pulses -= b.pulses;
        a.queued -= b.queued;
    };
    return true;
}

pub fn merge(grid: *Grid, other: *const Grid) void {
    for (grid, other) |*dst, *src| for (dst, src) |*a, *b| {
        a.airborne += b.airborne;
        a.pulses += b.pulses;
        a.queued += b.queued;
    };
}

// Sample after each tick, so splitting a window at any tick preserves counts.
pub fn advance(grid: *Grid, state: anytype, ticks: usize) !void {
    try sample(grid, state, ticks, true);
}

fn sample(grid: *Grid, state: anytype, ticks: usize, comptime parallel: bool) !void {
    var run = state.run();
    for (0..ticks) |_| {
        run.step(parallel);
        try sampleTick(grid, state, run.limit);
    }
}

pub fn sampleTick(grid: *Grid, state: anytype, limit: usize) !void {
    for (state.drones[0..limit]) |*drone| {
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
    const source, const start, const horizon, _ = try replay.windowArgs(init, .heatmap);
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
    try (try replay.Playback(sim.Thesis).init(source, alloc, .verify)).restoreAt(&recorded, start);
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
    var plain_state = state;
    try replay.record(io, std.testing.allocator, tmp.dir, "plain", 11, &plain_state);
    const plain = try replay.Source.open(io, tmp.dir, "plain");
    defer plain.close();
    try replay.recordIndexed(io, std.testing.allocator, tmp.dir, "blocks", 11, &state);
    const source = try replay.Source.open(io, tmp.dir, "blocks");
    defer source.close();

    const k = replay.interval;
    const expected = try alloc.create(Grid);
    for ([_][2]usize{ .{ k - 1, 2 }, .{ k, k }, .{ k + 1, 3 * k - 1 }, .{ k / 2, k + 1 }, .{ k / 2 + 1, k }, .{ 7, source.end - 7 } }) |window| {
        const start, const ticks = window;
        state = sim.Thesis.start();
        state.rate = 60;
        for (0..start) |_| state.step(0.25);
        expected.* = @splat(@splat(.{}));
        try advance(expected, &state, ticks);
        for ([_]replay.Source{ plain, source }) |input| {
            const actual = try collect(sim.Thesis, input, alloc, start, ticks);
            try std.testing.expectEqualSlices(u8, std.mem.asBytes(expected), std.mem.asBytes(actual));
        }
    }
}

test "index validates the checkpoint and falls back without partial counts" {
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();
    var state = sim.Thesis.start();
    state.rate = 60;
    const expected = try alloc.create(Grid);
    expected.* = @splat(@splat(.{}));
    var trace = state;
    try advance(expected, &trace, replay.interval);
    try replay.recordIndexed(io, std.testing.allocator, tmp.dir, "day", 3, &state);
    const source = try replay.Source.open(io, tmp.dir, "day");
    defer source.close();
    const playback = try replay.Playback(sim.Thesis).init(source, alloc, .verify);
    const index = try Index.open(playback, std.testing.allocator);
    defer index.deinit();
    const grid = try alloc.create(Grid);
    grid.* = @splat(@splat(.{}));
    try index.add(0, grid);
    try std.testing.expectEqualSlices(u8, std.mem.asBytes(expected), std.mem.asBytes(grid));
    try std.testing.expectError(error.InvalidTick, index.add(1, grid));
    try std.testing.expectError(error.InvalidTick, index.add(replay.interval, grid));

    // A damaged uncompressed length must not let an otherwise identical
    // checkpoint bypass the decoder. The destination stays unchanged.
    playback.blocks[0].len -= 1;
    try std.testing.expectError(error.CorruptReplay, index.add(0, grid));
    try std.testing.expectError(error.CorruptReplay, playback.restoreAt(&state, 0));
    try std.testing.expectEqualSlices(u8, std.mem.asBytes(expected), std.mem.asBytes(grid));
    playback.blocks[0].len += 1;

    const broken = try tmp.dir.openFile(io, "day.heatmap", .{ .mode = .write_only });
    defer broken.close(io);
    var bad: [8]u8 = undefined;
    std.mem.writeInt(u64, &bad, index.blocks[0].hash ^ 1, .little);
    try broken.writePositionalAll(io, &bad, index.blocks[0].offset - bad.len);
    const fallback = try collect(sim.Thesis, source, alloc, 0, replay.interval);
    try std.testing.expectEqualSlices(u8, std.mem.asBytes(expected), std.mem.asBytes(fallback));
}

test "indexed recording refuses to overwrite a sibling file" {
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var state = sim.Thesis.start();
    try tmp.dir.writeFile(io, .{ .sub_path = "saved.heatmap", .data = "existing" });
    try std.testing.expectError(error.PathAlreadyExists, replay.recordIndexed(io, std.testing.allocator, tmp.dir, "saved", 2, &state));
    try std.testing.expectError(error.FileNotFound, tmp.dir.access(io, "saved", .{}));
}

test "offline indexing reproduces record-time bytes and never replaces a sidecar" {
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();
    var state = sim.Thesis.start();
    state.rate = 60;
    // Seventeen complete intervals exercise worker reuse and a short
    // final batch on a 15-core host. The last minute remains unindexed.
    try replay.recordIndexed(io, alloc, tmp.dir, "day", 35, &state);
    const source = try replay.Source.open(io, tmp.dir, "day");
    defer source.close();
    const expected = try tmp.dir.readFileAlloc(io, "day.heatmap", alloc, .limited(1024 * 1024));
    try tmp.dir.deleteFile(io, "day.heatmap");
    try buildIndex(sim.Thesis, source, alloc);
    try std.testing.expectError(error.PathAlreadyExists, buildIndex(sim.Thesis, source, alloc));
    const actual = try tmp.dir.readFileAlloc(io, "day.heatmap", alloc, .limited(1024 * 1024));
    try std.testing.expectEqualSlices(u8, expected, actual);
}

test "offline indexing rejects corrupt checkpoints including the unused last one" {
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();
    var state = sim.Thesis.start();
    try replay.record(io, alloc, tmp.dir, "day", 6, &state);
    const source = try replay.Source.open(io, tmp.dir, "day");
    defer source.close();
    const playback = try replay.Playback(sim.Thesis).init(source, alloc, .verify);
    const file = try tmp.dir.openFile(io, "day", .{ .mode = .write_only });
    defer file.close(io);
    for (playback.blocks) |block| {
        var bad: [8]u8 = undefined;
        std.mem.writeInt(u64, &bad, block.hash ^ 1, .little);
        try file.writePositionalAll(io, &bad, block.offset - bad.len);
        try std.testing.expectError(error.CorruptReplay, buildIndex(sim.Thesis, source, alloc));
        try std.testing.expectError(error.FileNotFound, tmp.dir.access(io, "day.heatmap", .{}));
        std.mem.writeInt(u64, &bad, block.hash, .little);
        try file.writePositionalAll(io, &bad, block.offset - bad.len);
    }
}

test "subtracting a prefix rejects underflow in any heatmap counter" {
    var grid: Grid = @splat(@splat(.{}));
    var prefix: Grid = @splat(@splat(.{}));
    inline for (@typeInfo(Cell).@"struct".field_names) |field| {
        @field(prefix[1][1], field) = 1;
        try std.testing.expect(!subtract(&grid, &prefix));
        @field(prefix[1][1], field) = 0;
    }
}
