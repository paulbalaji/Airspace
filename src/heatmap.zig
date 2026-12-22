const std = @import("std");
const replay = @import("replay.zig");
const sim = @import("sim.zig");
const Io = std.Io;

// 100 m cells over the London extract (src/data/README.md). Even if all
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
    if (!(x >= 0 and x < grid[0].len and z >= 0 and z < grid.len)) return error.OutsideLondon;
    return &grid[@intFromFloat(z)][@intFromFloat(x)];
}

fn collect(comptime Model: type, source: replay.Source, alloc: std.mem.Allocator, start: usize, horizon: usize) !*Grid {
    try source.checkWindow(start, horizon);
    const run = try replay.Playback(Model).init(source, alloc);
    const state = try alloc.create(Model);
    try run.restoreAt(state, start);
    const grid = try alloc.create(Grid);
    grid.* = @splat(@splat(.{}));
    try advance(grid, state, horizon);
    return grid;
}

// Sample after each tick, so splitting a window at any tick preserves counts.
pub fn advance(grid: *Grid, state: anytype, ticks: usize) !void {
    for (0..ticks) |_| {
        state.step(0.25);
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
        .thesis => try collect(sim.Thesis, source, init.arena.allocator(), start, horizon),
        .stress => try collect(sim.Fleet(3000), source, init.arena.allocator(), start, horizon),
        .metro => try collect(sim.Metro, source, init.arena.allocator(), start, horizon),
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
    try std.testing.expectError(error.OutsideLondon, cell(grid, p(11000, 0)));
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
    var trace = sim.Thesis.london();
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
