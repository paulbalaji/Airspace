// An independent all-pairs check. Never consult the reservation grid.
const std = @import("std");
const sim = @import("sim.zig");
const separation = @import("traffic.zig").separation;
const capacity = @typeInfo(@FieldType(sim.Metro, "drones")).array.len;
const stride = capacity + 1;
const batch = 32;
// A full 32-frame batch crosses over near 128 airborne drones on M5 Pro.
const crossover = 128;
const clear = std.math.maxInt(u32);
const Mode = enum { auto, cpu, metal };
const Frame = [stride]@Vector(4, f32);
const Frames = [batch]Frame;

extern fn auditInit(source: [*:0]const u8, bytes: usize, results: usize) bool;
extern fn auditBuffer(slot: u32) *Frames;
extern fn auditSubmit(slot: u32, width: u32, count: u32, stride: u32) bool;
extern fn auditWait() ?[*]const u32;

fn pack(row: *Frame, s: anytype) usize {
    var n: usize = 0;
    for (&s.drones, 0..) |*d, id| {
        if (d.state != .outbound and d.state != .returning) continue;
        n += 1;
        row[n] = .{ d.pos.x, d.pos.z, d.altitude, @floatFromInt(id) };
    }
    row[0] = .{ @floatFromInt(n), separation * separation, 0, 0 };
    return n;
}

fn checkCpu(row: *const Frame) u32 {
    const n: usize = @intFromFloat(row[0][0]);
    for (row[1..][0..n], 0..) |a, i| {
        for (row[1..][0..i]) |b| {
            if (@abs(a[2] - b[2]) >= 3) continue;
            const dx = a[0] - b[0];
            const dz = a[1] - b[1];
            if (dx * dx + dz * dz < row[0][1]) return @as(u32, @intFromFloat(a[3])) * stride + @as(u32, @intFromFloat(b[3]));
        }
    }
    return clear;
}

fn report(tick: usize, hit: u32) !void {
    if (hit == clear) return;
    std.debug.print("Separation breach at tick {d} between D{d} and D{d}\n", .{ tick, hit % stride + 1, hit / stride + 1 });
    return error.SeparationBreach;
}

fn wait(ticks: []const usize) !void {
    if (ticks.len == 0) return;
    const hits = auditWait() orelse return error.MetalCommandFailed;
    for (ticks, 0..) |tick, i| try report(tick, hits[i]);
}

// Exercise the actual pipeline before relying on an empty result. The
// non-axis-aligned 8 m boundary comes from stress tick 106.
const expected = [_]u32{ clear, clear, 12 * stride + 4 };
fn fixtures(rows: *[expected.len]Frame) !void {
    for (rows, expected, 0..) |*row, hit, i| {
        row[0] = .{ 2, separation * separation, 0, 0 };
        row[1] = .{ 1430, 782, 66, 4 };
        row[2] = switch (i) {
            0 => .{ 1437.99853515625, 781.846923828125, 66, 12 },
            1 => .{ 1430, 782, 69, 12 },
            else => .{ 1437, 782, 66, 12 },
        };
        if (checkCpu(row) != hit) return error.InvalidCpuResult;
    }
}

test "audit accepts vertical and rounded horizontal boundaries and finds an overlapping pair" {
    var rows: [expected.len]Frame = undefined;
    try fixtures(&rows);
}

fn verify() !void {
    try fixtures(auditBuffer(0)[0..expected.len]);
    if (!auditSubmit(0, 2, expected.len, stride)) return error.MetalSubmitFailed;
    const hits = auditWait() orelse return error.MetalCommandFailed;
    if (!std.mem.eql(u32, hits[0..expected.len], &expected)) return error.InvalidMetalResult;
}

fn run(comptime Model: type, mode: Mode) !void {
    const Store = struct {
        var state: Model = undefined;
    };
    const s = &Store.state;
    s.* = Model.london();
    var cpu_frame: Frame = undefined;
    const use_metal = mode == .metal or (mode == .auto and s.drones.len >= crossover);
    const gpu = use_metal and auditInit(@embedFile("audit.metal"), @sizeOf(Frames), batch * @sizeOf(u32));
    if (mode == .metal and !gpu) return error.MetalUnavailable;
    if (gpu) try verify();

    // While the GPU owns one batch, pack the next into the other
    // shared buffer. Sparse ticks never consume a batch slot.
    var slot: u32 = 0;
    var ticks: [2][batch]usize = undefined;
    var pending: usize = 0;
    var count: usize = 0;
    var width: usize = 0;
    var pairs: u64 = 0;
    var gpu_ticks: usize = 0;
    const end = 3600;
    for (1..end + 1) |tick| {
        s.step(0.25);
        const row = if (gpu) &auditBuffer(slot)[count] else &cpu_frame;
        const n = pack(row, s);
        pairs += n * (n -| 1) / 2;
        if (!gpu or (mode == .auto and n < crossover) or n < 2) {
            const hit = checkCpu(row);
            if (hit != clear) {
                // Report the earliest conflict even across a device switch.
                try wait(ticks[slot ^ 1][0..pending]);
                for (ticks[slot][0..count], 0..) |earlier, i| try report(earlier, checkCpu(&auditBuffer(slot)[i]));
                return report(tick, hit);
            }
        } else {
            ticks[slot][count] = tick;
            count += 1;
            width = @max(width, n);
            gpu_ticks += 1;
        }
        if (count == batch or (tick == end and count > 0)) {
            try wait(ticks[slot ^ 1][0..pending]);
            if (!auditSubmit(slot, @intCast(width), @intCast(count), stride)) return error.MetalSubmitFailed;
            pending = count;
            slot ^= 1;
            count = 0;
            width = 0;
        }
    }
    try wait(ticks[slot ^ 1][0..pending]);
    std.debug.print("{d} ticks, {d} airborne pairs, {d} CPU ticks, {d} Metal ticks, no breaches\n", .{ end, pairs, end - gpu_ticks, gpu_ticks });
}

pub fn main(init: std.process.Init) !void {
    var args = init.minimal.args.iterate();
    _ = args.skip();
    const mode = std.meta.stringToEnum(Mode, args.next() orelse "auto") orelse return error.InvalidMode;
    const kind = std.meta.stringToEnum(sim.Kind, args.next() orelse "metro") orelse return error.InvalidScenario;
    if (args.next() != null) return error.UnexpectedArgument;
    switch (kind) {
        .thesis => try run(sim.Thesis, mode),
        .stress => try run(sim.Fleet(3000), mode),
        .metro => try run(sim.Metro, mode),
    }
}
