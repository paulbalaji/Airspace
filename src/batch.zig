// A four-slot Metal queue for force-only and resident flight sweeps.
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
const Raw = extern struct { pos: Vec align(8), dest: Vec, id: u32, pad: u32 = 0 };
const Input = extern struct {
    heads: [16385]u32,
    tracks: [capacity][32]u8 align(8),
    raw: [capacity]Raw,
    count: u32,
    pad: u32,
    unsorted: [capacity][32]u8 align(8),

    fn pack(self: *Input, drones: []const sim.Drone) void {
        self.count = 0;
        for (drones, 0..) |*d, id| {
            if (d.state == .outbound or d.state == .returning) self.add(id, d);
        }
    }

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

pub const Mode = enum { forces, flight };

const Vec = [2]f32;
const Agent = extern struct {
    pos: Vec align(8),
    dest: Vec,
    battery: f32,
    payload: f32,
    stage: u32,
    id: u32,

    fn stageOf(d: *const sim.Drone) u32 {
        if (d.state != .outbound and d.state != .returning) return 0;
        // Nonzero marks flight. The high bits let the CPU check the waypoint index.
        var stage: u32 = 1;
        if (d.route.avoid_events) stage |= 2;
        if (d.route.index == d.route.len) stage |= 4;
        return stage | @as(u32, @intCast(d.route.index)) << 3;
    }

    fn from(id: usize, d: *const sim.Drone) Agent {
        const next = d.route.next(d.target);
        return .{
            .pos = .{ d.pos.x, d.pos.z },
            .dest = .{ next.x, next.z },
            .battery = d.battery,
            .payload = d.payload,
            .stage = stageOf(d),
            .id = @intCast(id),
        };
    }
};

const Sample = extern struct {
    pos: Vec align(8),
    battery: f32,
    used: f32,
    flags: u32,
    pad: u32,

    pub fn advanced(self: *const Sample) bool {
        return self.flags & 2 != 0;
    }

    pub fn apply(self: *const Sample, drone: *sim.Drone, elapsed: f32) World.Motion {
        drone.pos = .{ .x = self.pos[0], .z = self.pos[1] };
        drone.battery = self.battery;
        if (self.flags & 4 != 0) drone.signal(elapsed);
        if (self.advanced()) _ = drone.route.advance();
        return .{ .used = self.used, .arrived = self.flags & 1 != 0 };
    }
};

// Workers append at most one change per aircraft per tick. Swap-remove
// keeps GPU work dense. Only the CPU uses the inverse ID map.
const Batch = extern struct {
    count: u32,
    wind: f32,
    factor: f32,
    active: u32,
    changes: [capacity]Agent,
    ids: [capacity]u16,
    inverse: [capacity]u16,

    fn include(self: *Batch, id: usize) void {
        self.inverse[id] = @intCast(self.active);
        self.ids[self.active] = @intCast(id);
        self.active += 1;
    }

    pub fn add(self: *Batch, id: usize, d: *const sim.Drone, launch: bool) void {
        var change = Agent.from(id, d);
        if (launch) {
            self.include(id);
            change.id |= 1 << 16; // Only launch replaces resident position and battery.
        } else if (change.stage == 0) {
            const index = self.inverse[id];
            self.active -= 1;
            const tail = self.ids[self.active];
            self.ids[index] = tail;
            self.inverse[tail] = index;
        }
        self.changes[self.count] = change;
        self.count += 1;
    }
};

comptime {
    if (@sizeOf(Agent) != 32 or @sizeOf(Batch) != 216016 or @offsetOf(Batch, "ids") != 192016 or @sizeOf(Sample) != 24)
        @compileError("Check the batch.metal flight layout");
}

extern fn batchInit(source: [*:0]const u8, sizes: *const [5]usize, map: ?*const anyopaque, map_bytes: usize) bool;
pub extern fn batchDeinit() void;
extern fn batchBuffer(slot: u32, index: u32) [*]align(16) u8;
extern fn batchSubmit(slot: u32, width: u32, worlds: u32, verify: bool) bool;
extern fn batchReady(slot: u32) c_int;
extern fn batchFinish() bool;
extern fn waitCpu(address: *Atomic, minimum: usize) void;
extern fn wakeCpu(address: *Atomic) void;
pub extern fn now() f64;

extern fn batchProfileFinish() f64;

pub const Profile = struct {
    pack_us: f64,
    command_us: f64,
    gpu_us: f64,
};

// One synchronous world in slot zero. Only the packed IDs have defined output.
pub fn profileForces(drones: []const sim.Drone, reference: anytype, tracks: usize) !Profile {
    std.debug.assert(drones.len <= capacity);
    const input: *Input = @ptrCast(batchBuffer(0, 0));
    const output: *Output = @ptrCast(batchBuffer(0, 1));
    const start = now();
    input.pack(drones);
    const packed_at = now();
    if (input.count != tracks) return error.TrackCountMismatch;
    if (!batchSubmit(0, @max(input.count, 1), 1, true)) return error.SubmitFailed;
    const gpu_us = batchProfileFinish();
    const end = now();
    if (gpu_us <= 0) return error.MetalTimingUnavailable;
    for (input.raw[0..input.count]) |track| {
        const expected = &reference.forces[track.id];
        const actual = &output.field.forces[track.id];
        if (!std.mem.eql(u8, std.mem.asBytes(expected), std.mem.asBytes(actual))) return error.ForceMismatch;
    }
    return .{ .pack_us = packed_at - start, .command_us = end - packed_at, .gpu_us = gpu_us };
}

const Slot = struct {
    // Consecutive CSV rows rotate through the four slots, so mixed
    // workloads share dense worlds evenly. Each slot advances its own IDs.
    worlds: []World,
    output: []Output,
    work: union(Mode) {
        forces: [*]Input,
        flight: struct { updates: [*]Batch, samples: [*][capacity]Sample },
    },
    done: Atomic align(128) = .init(0),

    fn init(worlds: []World, index: u32, mode: Mode, check: bool) Slot {
        const count = (worlds.len + slots - 1) / slots;
        const output: [*]Output = @ptrCast(batchBuffer(index, 1));
        var slot: Slot = .{ .worlds = worlds, .output = output[0..count], .work = undefined };
        switch (mode) {
            .forces => {
                const inputs: [*]Input = @ptrCast(batchBuffer(index, 0));
                for (inputs[0..count], 0..) |*input, i| {
                    input.pack(&worlds[i * slots].drones);
                }
                slot.work = .{ .forces = inputs };
            },
            .flight => {
                const states: [*][capacity]Agent = @ptrCast(batchBuffer(index, 2));
                const updates: [*]Batch = @ptrCast(batchBuffer(index, 3));
                const samples: [*][capacity]Sample = @ptrCast(batchBuffer(index, 4));
                if (check) @memset(std.mem.sliceAsBytes(samples[0..count]), 0);
                for (updates[0..count], 0..) |*batch, i| {
                    const s = &worlds[i * slots];
                    batch.count = 0;
                    batch.active = 0;
                    batch.wind = s.weather.wind();
                    batch.factor = s.weather.power(0);
                    for (&s.drones, 0..) |*d, id| {
                        if (d.state != .outbound and d.state != .returning) continue;
                        states[i][id] = Agent.from(id, d);
                        batch.include(id);
                    }
                }
                slot.work = .{ .flight = .{ .updates = updates, .samples = samples } };
            },
        }
        return slot;
    }

    fn verify(self: *Slot) !void {
        var reference: Field = undefined;
        for (self.output, 0..) |*row, i| {
            const s = &self.worlds[i * slots];
            reference.buildFor(&s.drones, false);
            for (&s.drones, 0..) |*d, id| {
                if (self.work == .flight) {
                    const sample = &self.work.flight.samples[i][id];
                    const stage = Agent.stageOf(d);
                    if (stage == 0) {
                        if (sample.flags != 0) return error.StaleSample;
                        continue;
                    }
                    if (sample.flags >> 8 != stage) return error.StaleSample;
                    var a = d.*;
                    var b = d.*;
                    const cpu_motion = World.move(&reference, id, &a, s.weather, s.elapsed + 0.25, 0.25);
                    const gpu_motion = sample.apply(&b, s.elapsed + 0.25);
                    if (!std.mem.eql(u8, std.mem.asBytes(&a.pos), std.mem.asBytes(&b.pos)) or
                        @as(u32, @bitCast(a.battery)) != @as(u32, @bitCast(b.battery)) or
                        @as(u32, @bitCast(cpu_motion.used)) != @as(u32, @bitCast(gpu_motion.used)) or
                        cpu_motion.arrived != gpu_motion.arrived or a.pulse_start != b.pulse_start or
                        (a.route.index != d.route.index) != sample.advanced())
                        return error.MotionMismatch;
                } else {
                    if (d.state != .outbound and d.state != .returning) continue;
                    const next = d.route.next(d.target);
                    if (d.pos.x == next.x and d.pos.z == next.z) continue;
                }
                const expected = &reference.forces[id];
                const actual = &row.field.forces[id];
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
            if (i >= slot.output.len) continue;
            const world = &slot.worlds[i * slots];
            switch (slot.work) {
                .forces => |inputs| {
                    inputs[i].count = 0;
                    world.stepWithForces(purpose, 0.25, &slot.output[i].field, &inputs[i]);
                },
                .flight => |flight| {
                    flight.updates[i].count = 0;
                    world.stepWithMotion(&flight.samples[i], &flight.updates[i]);
                },
            }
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
            if (sent < total and group.done.load(.acquire) == sent / slots * group.output.len) {
                var width: u32 = 1;
                for (0..group.output.len) |i| {
                    width = @max(width, switch (group.work) {
                        .forces => |inputs| inputs[i].count,
                        .flight => |flight| flight.updates[i].active,
                    });
                }
                if (check) {
                    for (group.output) |*row| @memset(std.mem.asBytes(&row.field.forces), 0xff);
                }
                if (!batchSubmit(index, width, @intCast(group.output.len), check)) return error.MetalSubmission;
                sent += 1;
            } else std.atomic.spinLoopHint();
        }
        if (!batchFinish()) return error.MetalExecution;
    }
};

pub fn initMetal(n: usize, mode: Mode) !void {
    const geometry = @import("metal_geometry.zig");
    const width = (n + slots - 1) / slots;
    const sizes = [_]usize{
        @sizeOf(Input) * width,
        @sizeOf(Output) * width,
        @sizeOf([capacity]Agent) * width,
        @sizeOf(Batch) * width,
        @sizeOf([capacity]Sample) * width,
    };
    const shader = @embedFile("batch.metal");
    const ready = switch (mode) {
        .forces => batchInit(shader, &sizes, null, 0),
        .flight => batchInit("#define FLIGHT 1\n" ++ shader, &sizes, &geometry.data, @sizeOf(@TypeOf(geometry.data))),
    };
    if (!ready) return error.MetalUnavailable;
}

pub fn hybrid(comptime purpose: sim.Purpose, worlds: []World, ticks: usize, workers: usize, check: bool, mode: Mode) !void {
    std.debug.assert(worlds.len >= slots and worlds.len <= max_worlds and workers > 0 and workers <= max_worlds);
    std.debug.assert(purpose == .sweep or mode == .forces);
    const width = (worlds.len + slots - 1) / slots;
    var pool = Pool{ .width = width, .tasks = ticks * slots * width };
    for (&pool.groups, 0..) |*slot, j| slot.* = Slot.init(worlds[j..], @intCast(j), mode, check);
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
    try initMetal(n, .forces);
    start[0] = World.start();
    start[0].rate = @floatFromInt(rate);
    for (start, 0..) |*s, i| {
        if (i != 0) s.* = start[0];
        s.random = std.Random.DefaultPrng.init(42 + i);
    }
    try cpu(start, 600);
    @memcpy(reference, start);
    @memcpy(candidate, start);
    try cpu(reference, 16);
    try hybrid(.full, candidate, 16, workers, true, .forces);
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
            if (use_gpu) try hybrid(.full, states, 1200, workers, false, .forces) else try cpu(states, 1200);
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
    actual[0] = World.start();
    for (actual, 0..) |*s, i| {
        if (i != 0) s.* = actual[0];
        s.random = std.Random.DefaultPrng.init(42 + i);
        s.policy = sim.policies[i % sim.policies.len];
        s.weather = @fromBackingInt(@intCast(i % 3));
        s.rate = if (i == 0) 0 else 6000;
    }
    for (actual) |*s| for (0..96) |_| s.stepSweep(0.25, false);
    const start = try alloc.dupe(World, actual);
    defer alloc.free(start);
    @memcpy(expected, actual);
    for (expected) |*s| for (96..256) |_| s.stepSweep(0.25, false);
    defer batchDeinit();
    for ([_]Mode{ .forces, .flight }) |mode| {
        @memcpy(actual, start);
        try initMetal(actual.len, mode);
        try hybrid(.sweep, actual, 32, 3, true, mode);
        for (actual) |*s| for (0..16) |_| s.stepSweep(0.25, false);
        try hybrid(.sweep, actual, 112, 3, false, mode);
        try compare(expected, actual);
    }
}

test "Metal sweep switches the last active ID from a zero-length waypoint to an empty flight list" {
    const worlds = try std.testing.allocator.alloc(World, slots);
    defer std.testing.allocator.free(worlds);
    worlds[0] = World.start();
    worlds[0].rate = 0;
    for (worlds[1..]) |*s| s.* = worlds[0];
    const drone = &worlds[0].drones[capacity - 1];
    drone.state = .returning;
    drone.route.len = 1;
    drone.route.waypoints[0] = drone.pos;

    defer batchDeinit();
    try initMetal(worlds.len, .flight);
    // Advance, land at the same point, then verify no stale flags on the idle tick.
    try hybrid(.sweep, worlds, 3, 2, true, .flight);
    try std.testing.expectEqual(1, drone.route.index);
    try std.testing.expectEqual(.idle, drone.state);
    try std.testing.expectEqual(1, drone.battery);
}

test "Metal sweep switches retain equal-distance turns at the wrapped bucket and an arriving neighbour" {
    const worlds = try std.testing.allocator.alloc(World, slots + 1);
    defer std.testing.allocator.free(worlds);
    worlds[0] = World.start();
    worlds[0].rate = 0;
    for (worlds[1..]) |*s| s.* = worlds[0];
    const ids = [_]usize{ 0, 8, capacity - 1, 2 };
    for (worlds[0..4], 0..) |*s, i| {
        s.weather = @fromBackingInt(@intCast(i % 3));
        for (ids, 0..) |id, j| {
            const d = &s.drones[id];
            d.state = .returning;
            d.pos = .{ .x = if (j == 0) 0 else 24, .z = switch (j) {
                1 => 4,
                2 => -6,
                else => -1,
            } };
            d.target = .{ .x = if (j == 0) 100 else -100, .z = d.pos.z };
            if (j == 3) {
                d.route.len = 1;
                d.route.waypoints[0] = d.pos;
            }
        }
    }
    var reference: Field = undefined;
    reference.buildFor(&worlds[0].drones, false);
    try std.testing.expectEqual(@Vector(2, f32){ 24, 5 }, reference.forces[0].nearest);
    try std.testing.expect(reference.forces[0].predicted < 0);
    try initMetal(worlds.len, .flight);
    defer batchDeinit();
    try hybrid(.sweep, worlds, 8, 2, true, .flight);
    try std.testing.expectEqual(1, worlds[0].drones[2].route.index);
}
