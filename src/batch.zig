// Headless crossover experiment. Only horizontal repulsion runs on Metal.
const std = @import("std");
const sim = @import("sim.zig");
const World = sim.Metro;
const capacity = @typeInfo(@FieldType(World, "drones")).array.len;
const Field = @import("repulsion.zig").Field(capacity);
const slots = 4;
pub const max_worlds = 64;
const Atomic = std.atomic.Value(usize);
const cancelled = std.math.maxInt(usize);

// Keep scratch tracks in the same shared allocation as the packed input.
// Only the count and active prefix of raw are written by the CPU.
const Raw = extern struct { pos: @Vector(2, f32), dest: @Vector(2, f32), id: u32, pad: u32 = 0 };
const Input = extern struct {
    heads: [16385]u32,
    tracks: [capacity][32]u8 align(8),
    raw: [capacity]Raw,
    count: u32,
    pad: u32,
    unsorted: [capacity][32]u8 align(8),

    pub fn add(self: *Input, id: usize, d: *const sim.Drone) void {
        const next = d.route.next(d.target);
        if (d.pos.x == next.x and d.pos.z == next.z) return;
        self.raw[self.count] = .{ .pos = .{ d.pos.x, d.pos.z }, .dest = .{ next.x, next.z }, .id = @intCast(id) };
        self.count += 1;
    }
};
// Each row reserves an extra float4 for Field.parallel and alignment.
const Output = struct { field: Field align(16) };
comptime {
    if (capacity != 6000 or @sizeOf(Input) != 593552 or @offsetOf(Input, "raw") != 257544 or
        @sizeOf(Output) != 96016 or @offsetOf(Field, "forces") != 0 or @sizeOf(@FieldType(Field, "forces")) != 96000)
        @compileError("Check the batch.metal buffer layout");
}

extern fn batchInit(source: [*:0]const u8, inputs: usize, outputs: usize) bool;
pub extern fn batchDeinit() void;
extern fn batchInput(slot: u32) [*]Input;
extern fn batchOutput(slot: u32) [*]Output;
extern fn batchSubmit(slot: u32, width: u32, worlds: u32) bool;
extern fn batchReady(slot: u32) c_int;
extern fn batchFinish() bool;
extern fn waitCpu(address: *Atomic, minimum: usize) void;
extern fn wakeCpu(address: *Atomic) void;
pub extern fn now() f64;

const Slot = struct {
    // Consecutive CSV rows rotate through the four slots, so mixed
    // workloads share dense worlds evenly. Each slot advances its own IDs.
    worlds: []World,
    input: []Input,
    output: []Output,
    done: Atomic align(128) = .init(0),

    fn verify(self: *Slot) !void {
        var reference: Field = undefined;
        for (0..self.input.len) |i| {
            const s = &self.worlds[i * slots];
            reference.buildFor(&s.drones, false);
            const input = &self.input[i];
            for (input.raw[0..input.count]) |track| {
                const expected = &reference.forces[track.id];
                const actual = &self.output[i].field.forces[track.id];
                if (!std.mem.eql(u8, std.mem.asBytes(expected), std.mem.asBytes(actual)))
                    return error.ForceMismatch;
            }
        }
    }
};

// Each slot owns disjoint worlds. The submitter releases a consecutive range
// of tickets only after Metal signals the slot. The next generation waits
// for every CPU write to that slot, without waiting for the other slots.
const Pool = struct {
    groups: [slots]Slot = undefined,
    width: usize,
    tasks: usize,
    next: Atomic align(128) = .init(0),
    ready: Atomic align(128) = .init(0),

    fn worker(self: *Pool, comptime purpose: sim.Purpose) void {
        while (true) {
            const ticket = self.next.fetchAdd(1, .monotonic);
            if (ticket >= self.tasks) return;
            if (self.ready.load(.acquire) <= ticket) waitCpu(&self.ready, ticket + 1);
            if (self.ready.load(.acquire) == cancelled) return;
            const slot = &self.groups[ticket / self.width % slots];
            const i = ticket % self.width;
            // The final row can leave the last slots one world short.
            if (i >= slot.input.len) continue;
            slot.input[i].count = 0;
            slot.worlds[i * slots].stepWithForces(purpose, 0.25, &slot.output[i].field, &slot.input[i]);
            _ = slot.done.fetchAdd(1, .acq_rel);
        }
    }

    fn drive(self: *Pool, check: bool) !void {
        var sent: usize = 0;
        var released: usize = 0;
        const total = self.tasks / self.width;
        while (released < total) {
            if (released < sent) {
                const index: u32 = @intCast(released % slots);
                const status = batchReady(index);
                if (status < 0) return error.MetalExecution;
                if (status > 0) {
                    if (check) try self.groups[index].verify();
                    released += 1;
                    self.ready.store(released * self.width, .release);
                    wakeCpu(&self.ready);
                    continue;
                }
            }
            const index: u32 = @intCast(sent % slots);
            const group = &self.groups[index];
            if (sent < total and group.done.load(.acquire) == sent / slots * group.input.len) {
                var width: u32 = 1;
                for (group.input) |*input| width = @max(width, input.count);
                if (check) {
                    for (group.output) |*row| @memset(std.mem.asBytes(&row.field.forces), 0xff);
                }
                if (!batchSubmit(index, width, @intCast(group.input.len))) return error.MetalSubmission;
                sent += 1;
            } else std.atomic.spinLoopHint();
        }
        if (!batchFinish()) return error.MetalExecution;
    }
};

pub fn initMetal(n: usize) !void {
    const width = (n + slots - 1) / slots;
    if (!batchInit(@embedFile("batch.metal"), @sizeOf(Input) * width, @sizeOf(Output) * width)) return error.MetalUnavailable;
}

pub fn hybrid(comptime purpose: sim.Purpose, worlds: []World, ticks: usize, workers: usize, check: bool) !void {
    std.debug.assert(worlds.len >= slots and worlds.len <= max_worlds and workers > 0 and workers <= max_worlds);
    const width = (worlds.len + slots - 1) / slots;
    var pool = Pool{ .width = width, .tasks = ticks * slots * width };
    for (&pool.groups, 0..) |*slot, j| {
        const count = (worlds.len - j + slots - 1) / slots;
        slot.* = .{
            .worlds = worlds[j..],
            .input = batchInput(@intCast(j))[0..count],
            .output = batchOutput(@intCast(j))[0..count],
        };
        for (0..count) |i| {
            const s = &slot.worlds[i * slots];
            slot.input[i].count = 0;
            for (&s.drones, 0..) |*d, id| {
                if (d.state == .outbound or d.state == .returning) slot.input[i].add(id, d);
            }
        }
    }
    var threads: [max_worlds]std.Thread = undefined;
    var count: usize = 0;
    defer for (threads[0..count]) |thread| thread.join();
    errdefer {
        pool.ready.store(cancelled, .release);
        wakeCpu(&pool.ready);
    }
    while (count < workers) : (count += 1) threads[count] = try std.Thread.spawn(.{}, Pool.worker, .{ &pool, purpose });
    try pool.drive(check);
}

fn serial(s: *World, ticks: usize) void {
    for (0..ticks) |_| s.stepSerial(0.25);
}

fn cpu(worlds: []World, ticks: usize) !void {
    var threads: [max_worlds]std.Thread = undefined;
    var n: usize = 0;
    defer for (threads[0..n]) |thread| thread.join();
    for (worlds) |*s| {
        threads[n] = try std.Thread.spawn(.{}, serial, .{ s, ticks });
        n += 1;
    }
}

fn compare(reference: []const World, candidate: []const World) !void {
    for (reference, candidate) |*a, *b| {
        inline for (.{ "random", "stats", "delivered", "dropped", "queued", "requested", "until_next" }) |key| {
            if (!std.meta.eql(@field(a, key), @field(b, key))) return error.AccountingMismatch;
        }
        for (&a.queues, &b.queues) |*x, *y| {
            if (x.len != y.len) return error.QueueMismatch;
            for (x.items[0..x.len], y.items[0..y.len]) |u, v| {
                if (!std.meta.eql(u, v)) return error.QueueMismatch;
            }
        }
        for (&a.docks, &b.docks) |*x, *y| {
            if (x.busy != y.busy or x.head != y.head or x.count != y.count) return error.DockMismatch;
            for (0..x.count) |j| {
                const k = (x.head + j) % x.line.len;
                if (x.line[k] != y.line[k]) return error.DockMismatch;
            }
        }
        for (&a.drones, &b.drones) |*x, *y| {
            inline for (.{ "state", "pos", "target", "battery", "altitude", "pulse_start", "payload", "dispatched" }) |key| {
                if (!std.meta.eql(@field(x, key), @field(y, key))) return error.FlightMismatch;
            }
            if (x.state == .outbound or x.state == .returning) {
                if (!std.meta.eql(x.order, y.order) or x.route.index != y.route.index or
                    x.route.len != y.route.len or x.route.avoid_events != y.route.avoid_events) return error.RouteMismatch;
                for (x.route.waypoints[0..x.route.len], y.route.waypoints[0..y.route.len]) |u, v| {
                    if (!std.meta.eql(u, v)) return error.RouteMismatch;
                }
            }
        }
    }
}

pub fn main(init: std.process.Init) !void {
    var args = init.minimal.args.iterate();
    _ = args.skip();
    const n = try std.fmt.parseInt(usize, args.next() orelse "32", 10);
    const rate = try std.fmt.parseInt(u16, args.next() orelse "6000", 10);
    if (n < slots or n > max_worlds or rate > 7500 or args.next() != null)
        return error.InvalidWorkload;
    const workers = @min(n, @max(1, (try std.Thread.getCpuCount()) -| 2));
    const alloc = init.arena.allocator();
    const start = try alloc.alloc(World, n);
    const reference = try alloc.alloc(World, n);
    const candidate = try alloc.alloc(World, n);
    defer batchDeinit();
    try initMetal(n);
    start[0] = World.london();
    start[0].rate = @floatFromInt(rate);
    for (start, 0..) |*s, i| {
        if (i != 0) s.* = start[0];
        s.random = std.Random.DefaultPrng.init(42 + i);
    }
    try cpu(start, 600);
    @memcpy(reference, start);
    @memcpy(candidate, start);
    try cpu(reference, 16);
    try hybrid(.full, candidate, 16, workers, true);
    try compare(reference, candidate);

    var buffer: [1024]u8 = undefined;
    var stdout = std.Io.File.stdout().writer(init.io, &buffer);
    const out = &stdout.interface;
    try out.writeAll("worlds,orders_per_min,hybrid_workers,ticks,trial,cpu_ms,hybrid_ms\n");
    for (0..4) |trial| {
        var times: [2]f64 = undefined;
        for (0..2) |pass| {
            const use_gpu = (trial + pass) % 2 != 0;
            const states = if (use_gpu) candidate else reference;
            @memcpy(states, start);
            const begin = now();
            if (use_gpu) try hybrid(.full, states, 1200, workers, false) else try cpu(states, 1200);
            times[@intFromBool(use_gpu)] = (now() - begin) / 1000;
        }
        try compare(reference, candidate);
        try out.print("{d},{d},{d},1200,{d},{d:.3},{d:.3}\n", .{ n, rate, workers, trial + 1, times[0], times[1] });
    }
    try out.flush();
}

test "Metal sweep switches preserve uneven worlds across both CPU boundaries" {
    const alloc = std.testing.allocator;
    const actual = try alloc.alloc(World, 7);
    defer alloc.free(actual);
    const expected = try alloc.alloc(World, actual.len);
    defer alloc.free(expected);
    actual[0] = World.london();
    for (actual, 0..) |*s, i| {
        if (i != 0) s.* = actual[0];
        s.random = std.Random.DefaultPrng.init(42 + i);
        s.policy = sim.policies[i % sim.policies.len];
        s.weather = @enumFromInt(i % 3);
        s.rate = if (i == 0) 0 else 6000;
    }
    @memcpy(expected, actual);
    for (expected) |*s| for (0..256) |_| s.stepSweep(0.25, false);
    defer batchDeinit();
    try initMetal(actual.len);
    for (actual) |*s| for (0..96) |_| s.stepSweep(0.25, false);
    try hybrid(.sweep, actual, 32, 3, true);
    for (actual) |*s| for (0..16) |_| s.stepSweep(0.25, false);
    try hybrid(.sweep, actual, 112, 3, false);
    try compare(expected, actual);
}
