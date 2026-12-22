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
    front: u32,
    center: f32,
    changes: [capacity]Agent,
    ids: [capacity]u16,
    inverse: [capacity]u16,

    // The paired command predicts the next tick before the CPU has applied
    // the first. Sample the front at each tick, including the expiry edge.
    fn setWeather(self: *Batch, s: anytype, second: bool) void {
        var weather = s.weather;
        var events = s.events;
        const elapsed = s.elapsed + @as(f32, if (second) 0.5 else 0.25);
        if (second) events.advance(&weather, s.elapsed + 0.25);
        self.wind = weather.wind();
        self.factor = weather.power(0);
        self.front = 0;
        self.center = 0;
        if (events.front) |f| {
            if (elapsed < f.end()) {
                self.front = 1;
                self.center = f.center(elapsed);
            }
        }
    }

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
    if (@sizeOf(Agent) != 32 or @sizeOf(Batch) != 216024 or @offsetOf(Batch, "ids") != 192024 or @sizeOf(Sample) != 24)
        @compileError("Check the batch.metal flight layout");
}

extern fn batchInit(source: [*:0]const u8, sizes: *const [5]usize, map: ?*const anyopaque, map_bytes: usize) bool;
pub extern fn batchDeinit() void;
extern fn batchBuffer(slot: u32, index: u32) [*]align(16) u8;
extern fn batchSecondBuffer(slot: u32, index: u32) [*]align(16) u8;
extern fn batchSubmit(slot: u32, width: u32, worlds: u32, second: u32, verify: bool) bool;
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
    if (!batchSubmit(0, @max(input.count, 1), 1, 0, true)) return error.SubmitFailed;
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

fn SlotFor(comptime Model: type) type {
    return struct {
        const Slot = @This();
        // Consecutive CSV rows rotate through the four slots, so mixed
        // workloads share dense worlds evenly. Each slot advances its own IDs.
        worlds: []Model,
        output: []Output,
        work: union(Mode) {
            forces: [*]Input,
            flight: struct {
                updates: [*]Batch,
                samples: [*][capacity]Sample,
                predicted: [*]Batch,
                following: [*][capacity]Sample,
                fields: [*]Output,
            },
        },
        launches: [16]Model.Launches = @splat(.{}),
        done: Atomic align(128) = .init(0),

        fn init(worlds: []Model, index: u32, mode: Mode, check: bool) Slot {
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
                        batch.setWeather(s, false);
                        for (&s.drones, 0..) |*d, id| {
                            if (d.state != .idle) slot.launches[i].limit = id + 1;
                            if (d.state != .outbound and d.state != .returning) continue;
                            states[i][id] = Agent.from(id, d);
                            batch.include(id);
                        }
                    }
                    slot.work = .{ .flight = .{
                        .updates = updates,
                        .samples = samples,
                        .predicted = @ptrCast(batchSecondBuffer(index, 3)),
                        .following = @ptrCast(batchSecondBuffer(index, 4)),
                        .fields = @ptrCast(batchSecondBuffer(index, 1)),
                    } };
                },
            }
            return slot;
        }

        // Workers own a world through preparation. Keep the live membership
        // untouched until the first set of samples has been applied in ID order.
        fn prepare(self: *Slot, i: usize) void {
            const flight = self.work.flight;
            const current = &flight.updates[i];
            const next = &flight.predicted[i];
            next.count = 0;
            next.active = current.active;
            const s = &self.worlds[i * slots];
            current.setWeather(s, false);
            next.setWeather(s, true);
            @memcpy(next.ids[0..current.active], current.ids[0..current.active]);
            @memcpy(&next.inverse, &current.inverse);
            s.prepareMotion(next, &self.launches[i]);
        }

        fn finishFirst(self: *Slot, i: usize) void {
            const flight = self.work.flight;
            flight.updates[i].count = 0;
            self.worlds[i * slots].finishMotion(&flight.samples[i], &flight.updates[i], &self.launches[i]);
        }

        fn checkFirst(self: *Slot) !void {
            const flight = self.work.flight;
            for (0..self.output.len) |i| {
                self.finishFirst(i);
                const planned = &flight.predicted[i];
                const actual = &flight.updates[i];
                if (actual.count != planned.count or actual.active != planned.active or
                    !std.mem.eql(u16, actual.ids[0..actual.active], planned.ids[0..planned.active])) return error.MembershipMismatch;
                for (actual.ids[0..actual.active]) |id| {
                    if (actual.inverse[id] != planned.inverse[id]) return error.InverseMismatch;
                }
                for (actual.changes[0..actual.count], planned.changes[0..planned.count]) |a, b| {
                    if (a.id != b.id or a.stage != b.stage or a.payload != b.payload or !std.meta.eql(a.dest, b.dest)) return error.RoutePlanMismatch;
                    if (a.id & 0x10000 != 0 and (a.battery != b.battery or !std.meta.eql(a.pos, b.pos))) return error.LaunchPlanMismatch;
                }
            }
        }

        fn verify(self: *Slot, second: bool) !void {
            var reference: Field = undefined;
            for (self.output, 0..) |*row, i| {
                const s = &self.worlds[i * slots];
                reference.buildFor(&s.drones, null);
                for (&s.drones, 0..) |*d, id| {
                    if (self.work == .flight) {
                        const sample = if (second) &self.work.flight.following[i][id] else &self.work.flight.samples[i][id];
                        const stage = Agent.stageOf(d);
                        if (stage == 0) {
                            if (sample.flags != 0) return error.StaleSample;
                            continue;
                        }
                        if (sample.flags >> 8 != stage) return error.StaleSample;
                        var a = d.*;
                        var b = d.*;
                        const cpu_motion = Model.move(&reference, id, &a, s.weatherAt(a.pos.x, s.elapsed + 0.25), s.elapsed + 0.25, 0.25);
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
                    const actual = if (second) &self.work.flight.fields[i].field.forces[id] else &row.field.forces[id];
                    if (!std.mem.eql(u8, std.mem.asBytes(expected), std.mem.asBytes(actual)))
                        return error.ForceMismatch;
                }
            }
        }
    };
}

// Each slot owns disjoint worlds. The submitter releases a consecutive range
// of tickets only after Metal signals the slot. The next generation waits
// for every CPU write to that slot, without waiting for the other slots.
fn PoolFor(comptime Model: type) type {
    return struct {
        const Pool = @This();
        groups: [slots]SlotFor(Model) = undefined,
        width: usize,
        tasks: usize,
        paired: bool,
        check: bool,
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
                        if (self.paired and !self.check) slot.finishFirst(i);
                        flight.updates[i].count = 0;
                        const samples = if (self.paired) flight.following else flight.samples;
                        world.stepWithMotion(&samples[i], &flight.updates[i], &slot.launches[i].limit);
                        if (self.paired and ticket + slots * self.width < self.tasks) slot.prepare(i);
                    },
                }
                _ = slot.done.fetchAdd(1, .acq_rel);
            }
        }

        fn drive(self: *Pool) !void {
            const check = self.check;
            var sent: usize = 0;
            var released: usize = 0;
            const total = self.tasks / self.width;
            while (released < total) {
                if (released < sent) {
                    const index: u32 = @intCast(released % slots);
                    const status = batchReady(index);
                    if (status < 0) return error.MetalExecution;
                    if (status > 0) {
                        if (check) {
                            try self.groups[index].verify(false);
                            if (self.paired) {
                                try self.groups[index].checkFirst();
                                try self.groups[index].verify(true);
                            }
                        }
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
                    var second: u32 = 0;
                    if (self.paired) {
                        const f = group.work.flight;
                        second = 1;
                        for (0..group.output.len) |i| {
                            second = @max(second, f.predicted[i].active);
                            if (check) {
                                @memset(std.mem.asBytes(&f.fields[i].field.forces), 0xff);
                                @memset(std.mem.asBytes(&f.samples[i]), 0);
                                @memset(std.mem.asBytes(&f.following[i]), 0);
                            }
                        }
                    }
                    if (!batchSubmit(index, width, @intCast(group.output.len), second, check)) return error.MetalSubmission;
                    sent += 1;
                } else std.atomic.spinLoopHint();
            }
            if (!batchFinish()) return error.MetalExecution;
        }
    };
}

pub fn initMetal(comptime Model: type, n: usize, mode: Mode) !void {
    if (!Model.metro) @compileError("Unsupported Metal world");
    if (@typeInfo(@FieldType(Model, "drones")).array.len != capacity) @compileError("Check the batch.metal fleet size");
    const geometry = @import("metal_geometry.zig");
    const restrictions = if (Model == sim.Metro) "#define RESTRICTED 1\n" else "#define RESTRICTED 0\n";
    const width = (n + slots - 1) / slots;
    // Resident flight reads agents directly and omits the CPU packing area.
    const input_bytes: usize = if (mode == .flight) @sizeOf(Input) - @sizeOf(@FieldType(Input, "raw")) else @sizeOf(Input);
    const sizes = [_]usize{
        input_bytes * width,
        @sizeOf(Output) * width,
        @sizeOf([capacity]Agent) * width,
        @sizeOf(Batch) * width,
        @sizeOf([capacity]Sample) * width,
    };
    const shader = @embedFile("batch.metal");
    const ready = switch (mode) {
        .forces => batchInit(shader, &sizes, null, 0),
        .flight => batchInit("#define FLIGHT 1\n" ++ restrictions ++ shader, &sizes, &geometry.data, @sizeOf(@TypeOf(geometry.data))),
    };
    if (!ready) return error.MetalUnavailable;
}

// A failed command may leave partially advanced worlds. Discard them on error.
pub fn hybrid(comptime purpose: sim.Purpose, worlds: anytype, ticks: usize, workers: usize, check: bool, mode: Mode) !void {
    std.debug.assert(worlds.len >= slots and worlds.len <= max_worlds and workers > 0 and workers <= max_worlds);
    std.debug.assert(purpose == .sweep or mode == .forces);
    const paired = mode == .flight and ticks >= 2;
    try runPool(purpose, worlds, if (paired) ticks / 2 else ticks, workers, check, mode, paired);
    if (paired and ticks % 2 == 1) try runPool(purpose, worlds, 1, workers, check, mode, false);
}

fn runPool(comptime purpose: sim.Purpose, worlds: anytype, steps: usize, workers: usize, check: bool, mode: Mode, paired: bool) !void {
    const width = (worlds.len + slots - 1) / slots;
    const Model = @TypeOf(worlds[0]);
    const Pool = PoolFor(Model);
    var pool = Pool{ .width = width, .tasks = steps * slots * width, .paired = paired, .check = check };
    for (&pool.groups, 0..) |*slot, j| {
        slot.* = SlotFor(Model).init(worlds[j..], @intCast(j), mode, check);
        if (paired) for (0..slot.output.len) |i| slot.prepare(i);
    }
    var threads: [max_worlds]std.Thread = undefined;
    var count: usize = 0;
    defer for (threads[0..count]) |thread| thread.join();
    errdefer {
        pool.ready.store(cancelled, .release);
        wakeCpu(&pool.ready);
    }
    while (count < workers) : (count += 1) threads[count] = try std.Thread.spawn(.{}, Pool.worker, .{ &pool, purpose });
    try pool.drive();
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

fn compare(reference: anytype, candidate: []const @TypeOf(reference[0])) !void {
    for (reference, candidate) |*a, *b| {
        inline for (.{ "elapsed", "weather", "events", "random", "stats", "delivered", "dropped", "range_drops", "grounded", "queued", "requested", "until_next" }) |key| {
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
    try initMetal(World, n, .forces);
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
    try compareSwitches(sim.Metro);
}

test "Metal sweep switches preserve Lisbon across weather, uneven slots and an odd flight tail" {
    try compareSwitches(sim.Lisbon);
}

fn compareSwitches(comptime Model: type) !void {
    const alloc = std.testing.allocator;
    const actual = try alloc.alloc(Model, 7);
    defer alloc.free(actual);
    const expected = try alloc.alloc(Model, actual.len);
    defer alloc.free(expected);
    actual[0] = Model.start();
    for (actual, 0..) |*s, i| {
        if (i != 0) s.* = actual[0];
        s.random = std.Random.DefaultPrng.init(42 + i);
        s.policy = sim.policies[i % sim.policies.len];
        s.weather = @fromBackingInt(@intCast(i % 3));
        s.rate = switch (i) {
            0 => 0,
            1 => 60,
            else => 6000,
        };
    }
    for (actual) |*s| for (0..96) |_| s.stepSweep(0.25, false);
    try std.testing.expectEqual(0, actual[0].active());
    try std.testing.expect(actual[1].active() > 0 and actual[1].active() < 100);
    try std.testing.expect(actual[2].active() > 1000);
    // Exercise both sides of the front, including an expiry on the second
    // staged tick and a uniform squall entering its storm phase.
    for (actual[3..6], [_]f32{ 180, 270, 479.5 }) |*s, age|
        s.events.front = .{ .start = s.elapsed - age, .metro = true };
    actual[6].events.toggleStorm(&actual[6].weather, actual[6].elapsed - 29.75);
    const start = try alloc.dupe(Model, actual);
    defer alloc.free(start);
    @memcpy(expected, actual);
    for (expected) |*s| for (96..257) |_| s.stepSweep(0.25, false);
    defer batchDeinit();
    for ([_]Mode{ .forces, .flight }) |mode| {
        @memcpy(actual, start);
        try initMetal(Model, actual.len, mode);
        try hybrid(.sweep, actual, 32, 3, true, mode);
        for (actual) |*s| for (0..16) |_| s.stepSweep(0.25, false);
        try hybrid(.sweep, actual, 113, 3, false, mode);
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
    try initMetal(World, worlds.len, .flight);
    // Advance, land at the same point, then verify no stale flags on the idle tick.
    try hybrid(.sweep, worlds, 3, 2, true, .flight);
    try std.testing.expectEqual(1, drone.route.index);
    try std.testing.expectEqual(.idle, drone.state);
    try std.testing.expectEqual(1, drone.battery);
}

test "Metal sweep switches the last waiting drone onto a pad across idle gaps" {
    const worlds = try std.testing.allocator.alloc(World, slots);
    defer std.testing.allocator.free(worlds);
    worlds[0] = World.start();
    worlds[0].rate = 0;
    worlds[0].pads_per_depot = 1;
    for (worlds[1..]) |*s| s.* = worlds[0];

    // No aircraft are flying. The first tick frees a pad and the second
    // must charge its replacement, even across a gap of idle IDs.
    const s = &worlds[0];
    const last = &s.drones[capacity - 1];
    const first = &s.drones[last.depot];
    const dock = &s.docks[last.depot];
    first.state = .charging;
    first.battery = 0.9999;
    dock.busy = 1;
    last.state = .waiting;
    last.battery = 0.9999;
    dock.line[0] = capacity - 1;
    dock.count = 1;

    defer batchDeinit();
    try initMetal(World, worlds.len, .flight);
    try hybrid(.sweep, worlds, 2, 2, false, .flight);
    try std.testing.expectEqual(.idle, last.state);
    try std.testing.expectEqual(1, last.battery);
    try std.testing.expectEqual(0, dock.busy);
    try std.testing.expectEqual(0, dock.count);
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
    reference.buildFor(&worlds[0].drones, null);
    try std.testing.expectEqual(@Vector(2, f32){ 24, 5 }, reference.forces[0].nearest);
    try std.testing.expect(reference.forces[0].predicted < 0);
    try initMetal(World, worlds.len, .flight);
    defer batchDeinit();
    try hybrid(.sweep, worlds, 8, 2, true, .flight);
    try std.testing.expectEqual(1, worlds[0].drones[2].route.index);
}

test "Metal sweep switches paired commands across full landing lists, wind equality and same-block relaunch" {
    const alloc = std.testing.allocator;
    const worlds = try alloc.alloc(World, slots + 1);
    defer alloc.free(worlds);
    worlds[0] = World.start();
    for (worlds[1..]) |*s| s.* = worlds[0];
    for (worlds, 0..) |*s, i| {
        s.weather = .storm;
        s.rate = if (i == 0) 7500 else 0;
        for (&s.drones, 0..) |*d, j| {
            d.state = .returning;
            d.battery = if (i == 0) 1 else 0.5;
            if (i == 2) d.pos.x += if (j % 2 == 0) @as(f32, -5.75) else 2.25;
            if (i == 3) d.pos.x -= 5.751;
            if (i == 4) {
                d.route.len = 1;
                d.route.waypoints[0] = d.pos;
            }
        }
    }
    const expected = try alloc.dupe(World, worlds);
    defer alloc.free(expected);
    for (expected) |*s| for (0..5) |_| s.stepSweep(0.25, false);
    try initMetal(World, worlds.len, .flight);
    defer batchDeinit();
    try hybrid(.sweep, worlds, 5, 3, true, .flight);
    try compare(expected, worlds);
    try std.testing.expect(worlds[0].active() > 0);
    for (worlds[1..]) |*s| try std.testing.expectEqual(5000, s.waiting());
}

test "Metal sweep switches remove a grounded drone from the second tick" {
    const worlds = try std.testing.allocator.alloc(sim.Lisbon, slots);
    defer std.testing.allocator.free(worlds);
    worlds[0] = sim.Lisbon.start();
    worlds[0].rate = 0;
    const d = &worlds[0].drones[0];
    d.pos.x += 120;
    d.battery = 0.0001;
    d.state = .returning;
    for (worlds[1..]) |*s| s.* = worlds[0];
    const start = d.pos;
    defer batchDeinit();
    try initMetal(sim.Lisbon, worlds.len, .flight);
    try hybrid(.sweep, worlds, 3, 2, true, .flight);
    try std.testing.expectEqual(1, worlds[0].grounded);
    try std.testing.expectEqual(.grounded, d.state);
    try std.testing.expectEqual(start, d.pos);
    try std.testing.expectEqual(0, d.battery);
}
