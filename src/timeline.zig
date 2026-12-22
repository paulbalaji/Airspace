const std = @import("std");
const sim = @import("sim.zig");
const metrics = @import("metrics.zig");

pub const Settings = struct {
    policy: sim.Policy,
    rate: f32,
    sharing: bool,
    weather: sim.Weather,
    events: sim.Interventions = .{},

    pub fn read(s: anytype) Settings {
        return .{ .policy = s.policy, .rate = s.rate, .sharing = s.sharing, .weather = s.weather, .events = s.events };
    }
    pub fn apply(self: Settings, s: anytype) void {
        s.policy = self.policy;
        s.rate = self.rate;
        s.sharing = self.sharing;
        s.weather = self.weather;
        s.events = self.events;
    }

    pub fn restart(s: anytype) Settings {
        var result = read(s);
        if (result.events.squall) |event| result.weather = event.previous;
        result.events = .{};
        return result;
    }
};

pub const ticks_per_second = 4;
pub const sample_ticks = 10 * ticks_per_second;

// Store mutable state sparsely and record the controls at each tick. A seek
// restores RNG, queues and aircraft together, then replays the short tail.
pub fn Timeline(comptime Model: type) type {
    return struct {
        const Self = @This();
        const interactive_spacing = 30 * ticks_per_second;
        pub const seconds = if (Model.thesis) (@import("history.zig").minutes - 1) * 60 else 15 * 60;
        pub const end = seconds * ticks_per_second;
        // Scenario geometry and route assignments stay fixed for a run.
        // New model fields participate in replay by default.
        pub const Checkpoint = blk: {
            const fields = @typeInfo(Model).@"struct".field_names;
            const Field = std.meta.FieldEnum(Model);
            var names: [fields.len][:0]const u8 = undefined;
            var types: [fields.len]type = undefined;
            var n: usize = 0;
            for (fields) |field| {
                switch (@field(Field, field)) {
                    .assignments, .homes, .depots => continue,
                    .events => continue, // Restored from controls at the exact edit tick.
                    else => {},
                }
                names[n] = field;
                types[n] = @FieldType(Model, field);
                n += 1;
            }
            break :blk @Struct(.auto, null, names[0..n], types[0..n], &@splat(.{}));
        };
        fn copyState(dest: anytype, source: anytype) void {
            inline for (@typeInfo(Checkpoint).@"struct".field_names) |field| {
                @field(dest, field) = @field(source, field);
            }
        }

        state: Model,
        // Fixed for a whole run, including every replayed tick after a seek.
        repulsion: bool,
        // In a saved run this timeline covers the current disk interval.
        origin: usize,
        tick: usize,
        frontier: usize,
        checkpoints: [end / interactive_spacing + 1]Checkpoint,
        // Retain the preceding chart sample and a closer point for fine
        // backward steps. Extending the frontier skips both copies.
        recent: [2]struct { tick: usize, state: Checkpoint },
        controls: [end + 1]Settings,
        samples: [end / sample_ticks + 1][Model.hubs + 1]metrics.Sample,

        pub fn reset(self: *Self, settings: Settings) void {
            self.resetWithRepulsion(settings, true);
        }
        pub fn resetWithRepulsion(self: *Self, settings: Settings, enabled: bool) void {
            self.state = Model.start();
            settings.apply(&self.state);
            self.begin(0);
            self.repulsion = enabled;
        }
        pub fn position(self: *const Self) usize {
            return self.origin + self.tick;
        }
        pub fn begin(self: *Self, origin: usize) void {
            self.repulsion = true;
            self.origin = origin;
            self.tick = 0;
            self.frontier = 0;
            for (&self.recent) |*mark| mark.tick = 0;
            self.controls[0] = Settings.read(&self.state);
            copyState(&self.checkpoints[0], &self.state);
            self.sample();
        }
        fn sample(self: *Self) void {
            self.samples[self.tick / sample_ticks] = metrics.samples(&self.state);
        }
        pub fn edited(self: *Self) void {
            const settings = Settings.read(&self.state);
            if (std.meta.eql(settings, self.controls[self.tick])) return;
            self.frontier = self.tick;
            for (&self.recent) |*mark| mark.tick = 0;
            self.controls[self.tick] = settings;
        }
        pub fn seek(self: *Self, target: usize) void {
            self.seekBounded(target, end);
        }
        pub fn seekBounded(self: *Self, target: usize, budget: usize) void {
            self.advance(target, budget, interactive_spacing);
        }
        // A recorded run only needs to span one two-minute disk interval.
        // Use the existing slots for five-second checkpoints, including every chart sample.
        pub fn seekRecorded(self: *Self, target: usize, budget: usize) void {
            self.advance(target, budget, sample_ticks / 2);
        }
        fn advance(self: *Self, target: usize, budget: usize, comptime interval: usize) void {
            std.debug.assert(target <= end and target / interval < self.checkpoints.len);
            const base = @min(target, self.frontier) / interval;
            if (target < self.tick or base * interval > self.tick) {
                var source = &self.checkpoints[base];
                self.tick = base * interval;
                for (&self.recent) |*mark| {
                    if (mark.tick > self.tick and mark.tick <= target) {
                        source = &mark.state;
                        self.tick = mark.tick;
                    }
                }
                copyState(&self.state, source);
                self.controls[self.tick].apply(&self.state);
            }
            const stop = @min(target, self.tick + budget);
            while (self.tick < stop) {
                self.state.stepWithRepulsion(0.25, self.repulsion);
                self.tick += 1;
                if (self.tick <= self.frontier) {
                    self.controls[self.tick].apply(&self.state);
                    if (self.tick < target and self.tick % sample_ticks == 0 and self.tick % interval != 0) {
                        self.recent[0].tick = self.tick;
                        copyState(&self.recent[0].state, &self.state);
                    } else if (target - self.tick == 2 * ticks_per_second) {
                        self.recent[1].tick = self.tick;
                        copyState(&self.recent[1].state, &self.state);
                    }
                } else {
                    self.frontier = self.tick;
                    self.controls[self.tick] = Settings.read(&self.state);
                    if (self.tick % interval == 0) copyState(&self.checkpoints[self.tick / interval], &self.state);
                    if (self.tick % sample_ticks == 0) self.sample();
                }
            }
        }
    };
}

test "seeking restores state, edits and samples and replaces only the edited future" {
    const T = Timeline(sim.Thesis);
    const t = try std.testing.allocator.create(T);
    defer std.testing.allocator.destroy(t);
    var reference = sim.Thesis.start();
    t.reset(Settings.read(&reference));
    t.seek(120);
    t.state.policy = .rate;
    t.state.sharing = true;
    t.edited();
    t.seek(7221);
    for (0..7221) |i| {
        if (i == 120) {
            reference.policy = .rate;
            reference.sharing = true;
        }
        reference.step(0.25);
    }
    t.seek(119);
    try std.testing.expectEqual(sim.Policy.fcfs, t.state.policy);
    t.seek(120);
    try std.testing.expect(t.state.sharing);
    t.seek(7221);
    try std.testing.expectEqualDeep(reference.random, t.state.random);
    try std.testing.expectEqualDeep(metrics.metrics(&reference, null), metrics.metrics(&t.state, null));
    for (&reference.drones, &t.state.drones) |*a, *b| try std.testing.expectEqual(a.pos, b.pos);
    t.seek(7200);
    try std.testing.expectEqualDeep(t.samples[180][0], metrics.metrics(&t.state, null));
    t.seek(30);
    t.state.rate = 0;
    t.edited();
    t.seek(7221);
    try std.testing.expectEqual(1, t.state.requested);
    try std.testing.expectEqual(sim.Policy.fcfs, t.state.policy);
    try std.testing.expectEqual(1, t.samples[180][0][4]);
    t.seek(0);
    try std.testing.expectEqual(0, t.state.elapsed);
}

test "repulsion stays off through a rewind and resets for a new run" {
    const Fleet = sim.Fleet(60);
    const t = try std.testing.allocator.create(Timeline(Fleet));
    defer std.testing.allocator.destroy(t);
    var reference = Fleet.start();
    reference.rate = 300;
    const settings = Settings.read(&reference);
    t.resetWithRepulsion(settings, false);
    t.seek(400);
    t.seek(75);
    t.seek(217);
    for (0..217) |_| reference.stepWithRepulsion(0.25, false);
    try std.testing.expectEqualDeep(reference.random, t.state.random);
    for (&reference.drones, &t.state.drones) |*a, *b| try std.testing.expectEqual(a.pos, b.pos);
    t.reset(settings);
    try std.testing.expect(t.repulsion);
    t.seek(217);
    try std.testing.expectEqual(reference.requested, t.state.requested);
    for (&reference.drones, &t.state.drones) |*a, *b| {
        if (!std.meta.eql(a.pos, b.pos)) return;
    }
    return error.ExpectedRepulsion;
}

test "stress replay preserves weather changes and charging queues" {
    const Fleet = sim.Fleet(60);
    const t = try std.testing.allocator.create(Timeline(Fleet));
    defer std.testing.allocator.destroy(t);
    var s = Fleet.start();
    t.reset(Settings.read(&s));
    t.seek(153);
    t.state.weather = .storm;
    t.edited();
    t.seek(Timeline(Fleet).end);
    t.seek(0);
    try std.testing.expectEqual(sim.Weather.calm, t.state.weather);
    t.seek(1121);
    for (0..1121) |i| {
        if (i == 153) s.weather = .storm;
        s.step(0.25);
    }
    try std.testing.expectEqualDeep(metrics.metrics(&s, null), metrics.metrics(&t.state, null));
    try std.testing.expectEqual(s.waiting(), t.state.waiting());
    for (&s.drones, &t.state.drones) |*a, *b| {
        try std.testing.expectEqual(a.battery, b.battery);
        try std.testing.expectEqual(a.altitude, b.altitude);
        try std.testing.expectEqual(a.pos, b.pos);
        try std.testing.expectEqual(a.pulse_start, b.pulse_start);
        try std.testing.expectEqual(a.state, b.state);
    }
}

test "Metro rewind restores closure, fleet and network totals" {
    const T = Timeline(sim.Metro);
    const t = try std.testing.allocator.create(T);
    defer std.testing.allocator.destroy(t);
    t.reset(.{ .policy = .fcfs, .rate = 3000, .weather = .calm, .sharing = false });
    t.seek(480);
    const row = t.samples[t.tick / sample_ticks];
    try std.testing.expectEqualDeep(metrics.metrics(&t.state, null), row[0]);
    for (row[1..], 0..) |hub, i| {
        var flying: usize = 0;
        for (&t.state.drones) |*d| {
            if (d.depot == i and (d.state == .outbound or d.state == .returning)) flying += 1;
        }
        try std.testing.expectEqual(@as(f32, @floatFromInt(flying)), hub[1]);
    }
    t.seek(485);
    const delivered = t.state.delivered;
    const stats = t.state.stats;
    try std.testing.expect(delivered > 0);
    t.seek(479);
    try std.testing.expect(!@import("metro.zig").active(t.state.elapsed, 0));
    t.seek(485);
    try std.testing.expect(@import("metro.zig").active(t.state.elapsed, 0));
    try std.testing.expectEqual(delivered, t.state.delivered);
    try std.testing.expectEqualDeep(stats, t.state.stats);
    var outbound: usize = 0;
    for (&t.state.drones) |*d| if (d.state == .outbound) {
        outbound += 1;
    };
    try std.testing.expectEqual(t.state.requested, t.state.dropped + t.state.delivered + t.state.queued + outbound);
}

test "backward steps reuse only the current run and edited future" {
    const T = Timeline(sim.Fleet(60));
    const t = try std.testing.allocator.create(T);
    defer std.testing.allocator.destroy(t);
    t.reset(.{ .policy = .fcfs, .rate = 60, .weather = .calm, .sharing = false });
    t.seek(240);
    t.seek(115);
    const expected = t.state.stats;
    t.seek(114);
    t.seek(115);
    try std.testing.expectEqualDeep(expected, t.state.stats);

    t.seek(20);
    const count = t.state.requested;
    t.state.rate = 0;
    t.edited();
    t.seek(240);
    t.seek(111);
    try std.testing.expectEqual(count, t.state.requested);

    t.reset(Settings.read(&t.state));
    t.seek(240);
    t.seek(110);
    try std.testing.expectEqual(0, t.state.requested);
}

test "rewinding and editing a squall and two dispatch holds preserves the order stream" {
    const Model = sim.Fleet(60);
    const T = Timeline(Model);
    const t = try std.testing.allocator.create(T);
    defer std.testing.allocator.destroy(t);
    var normal = Model.start();
    t.reset(Settings.read(&normal));
    t.seek(119);
    t.state.events.holds.set(0);
    t.state.events.toggleStorm(&t.state.weather, t.state.elapsed);
    t.edited();
    t.seek(120);
    t.state.events.holds.set(2);
    t.edited();
    t.seek(238);
    try std.testing.expectEqual(sim.Weather.breeze, t.state.weather);
    t.seek(239);
    try std.testing.expectEqual(sim.Weather.storm, t.state.weather);
    t.seek(310);
    t.state.events.holds.unset(0);
    t.edited();
    t.seek(479);
    try std.testing.expectEqual(sim.Weather.breeze, t.state.weather);
    t.seek(599);
    try std.testing.expectEqual(sim.Weather.calm, t.state.weather);
    try std.testing.expect(t.state.events.squall == null);
    const stats = t.state.stats;
    const drones = t.state.drones;
    for (0..599) |_| normal.step(0.25);
    try std.testing.expectEqualDeep(normal.random, t.state.random);
    try std.testing.expectEqual(normal.requested, t.state.requested);
    try std.testing.expect(t.state.queues[2].len > 0);
    t.seek(118);
    try std.testing.expectEqual(0, t.state.events.holds.count());
    try std.testing.expectEqual(sim.Weather.calm, t.state.weather);
    t.seek(119);
    try std.testing.expectEqual(1, t.state.events.holds.count());
    t.seek(120);
    try std.testing.expectEqual(2, t.state.events.holds.count());
    t.seek(309);
    try std.testing.expectEqual(2, t.state.events.holds.count());
    t.seek(310);
    try std.testing.expect(!t.state.events.holds.isSet(0) and t.state.events.holds.isSet(2));
    t.seek(599);
    try std.testing.expectEqualDeep(stats, t.state.stats);
    for (&drones, &t.state.drones) |*a, *b| {
        try std.testing.expectEqual(a.pos, b.pos);
        try std.testing.expectEqual(a.battery, b.battery);
    }
    t.seek(240);
    const restart = Settings.restart(&t.state);
    try std.testing.expectEqualDeep(Settings.read(&normal), restart);
    t.state.events.toggleStorm(&t.state.weather, t.state.elapsed);
    t.edited();
    t.seek(310);
    try std.testing.expectEqual(sim.Weather.calm, t.state.weather);
    try std.testing.expectEqual(2, t.state.events.holds.count());
}

test "moving weather replays through edits and restores the underlying preset" {
    const Model = sim.Fleet(60);
    const T = Timeline(Model);
    const t = try std.testing.allocator.create(T);
    defer std.testing.allocator.destroy(t);
    const s = &t.state;
    s.* = Model.start();
    s.weather = .breeze;
    t.begin(0);
    t.seek(119);
    s.events.toggleStorm(&s.weather, s.elapsed);
    t.edited();
    t.seek(241);
    try std.testing.expectEqual(sim.Weather.storm, s.weather);
    s.events.toggleFront(&s.weather, s.elapsed, false);
    t.edited();
    try std.testing.expect(s.events.squall == null);
    try std.testing.expectEqual(sim.Weather.breeze, Settings.restart(s).weather);
    t.seek(721);
    try std.testing.expectEqual(sim.Weather.storm, s.weatherAt(0, s.elapsed));
    try std.testing.expectEqual(sim.Weather.calm, s.weatherAt(3100, s.elapsed));
    const drones = s.drones;
    t.seek(1201);
    try std.testing.expect(s.events.front == null);
    try std.testing.expectEqual(sim.Weather.breeze, s.weather);
    const stats = s.stats;
    t.seek(240);
    try std.testing.expect(s.events.squall != null and s.events.front == null);
    t.seek(721);
    for (&drones, &s.drones) |*a, *b| {
        try std.testing.expectEqual(a.pos, b.pos);
        try std.testing.expectEqual(a.battery, b.battery);
    }
    t.seek(1201);
    try std.testing.expectEqualDeep(stats, s.stats);
    t.seek(481);
    s.events.toggleStorm(&s.weather, s.elapsed);
    t.edited();
    try std.testing.expect(s.events.squall != null and s.events.front == null);
    t.seek(721);
    try std.testing.expectEqual(sim.Weather.storm, s.weather);
}
