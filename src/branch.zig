const std = @import("std");
const sim = @import("sim.zig");
const replay = @import("replay.zig");
const metrics = @import("metrics.zig");
const Io = std.Io;
const ticks_per_second = @import("timeline.zig").ticks_per_second;

const Event = enum { recorded, squall, front };
const events = std.enums.values(Event);

fn policiesPerEvent(mode: replay.Samples.Mode) usize {
    return if (mode == .weather) 1 else sim.policies.len;
}

fn futures(comptime Model: type, source: replay.Source, alloc: std.mem.Allocator, start: usize, horizon: usize, samples: replay.Samples, out: *Io.Writer) ![]Model {
    if (Model.thesis and samples.mode != .policies) return error.InvalidWeather;
    try source.checkWindow(start, horizon);
    const interval = samples.interval orelse horizon;
    if (interval == 0) return error.InvalidInterval;
    const playback = try replay.Playback(Model).init(source, alloc, .verify);
    const scenarios: usize = if (samples.mode == .policies) 1 else events.len;
    const states = try alloc.alloc(Model, scenarios * policiesPerEvent(samples.mode));
    try playback.restoreAt(&states[0], start);
    const recorded = states[0].policy;
    // Clone the RNG, backlog and flights before any worker can advance.
    for (states[1..]) |*s| s.* = states[0];
    for (states, 0..) |*s, i| {
        if (samples.mode != .weather) s.policy = sim.policies[i % sim.policies.len];
        switch (events[i / policiesPerEvent(samples.mode)]) {
            .recorded => {},
            .squall => s.events.toggleStorm(&s.weather, s.elapsed),
            .front => s.events.toggleFront(&s.weather, s.elapsed, Model.metro),
        }
    }
    const Worker = struct {
        fn drain(s: *Model) void {
            s.rate = 0;
            var run = s.run();
            // Stop after one extra day even if a depot can no longer launch.
            for (0..replay.max_minutes * 60 * ticks_per_second) |_| {
                if (s.queued == 0 and s.active() == 0) break;
                run.step(false);
            }
        }

        fn advance(s: *Model, ticks: usize) void {
            var run = s.run();
            for (0..ticks) |_| run.step(false);
        }
    };
    // Earlier cutoffs finish on a reusable copy. The last can consume the live branches.
    const scratch = if (samples.drain == .each and interval < horizon) try alloc.alloc(Model, states.len) else null;
    var elapsed: usize = 0;
    while (elapsed < horizon) {
        const ticks = @min(interval, horizon - elapsed);
        // With --drain-each the preceding batch already advanced the live states.
        if (elapsed == 0 or samples.drain != .each) {
            var group: Io.Group = .init;
            for (states) |*s| group.async(source.io, Worker.advance, .{ s, ticks });
            try group.await(source.io);
        }
        for (states[1..]) |*s| {
            if (s.requested != states[0].requested or !std.meta.eql(s.random, states[0].random)) return error.DivergentDemand;
        }
        if (elapsed == 0) try header(out, samples);
        elapsed += ticks;
        try report(out, states, recorded, samples, start, start + elapsed, .sample);

        if (samples.drain == .none or (samples.drain == .last and elapsed != horizon)) continue;
        const finishing = if (elapsed == horizon) states else scratch.?;
        if (elapsed != horizon) @memcpy(finishing, states);
        var batch: Io.Group = .init;
        for (finishing) |*s| batch.async(source.io, Worker.drain, .{s});
        if (elapsed != horizon) {
            const next = @min(interval, horizon - elapsed);
            for (states) |*s| batch.async(source.io, Worker.advance, .{ s, next });
        }
        try batch.await(source.io);
        for (finishing) |*s| {
            if (s.queued != 0 or s.active() != 0 or s.requested != s.delivered + s.dropped) return error.IncompleteDrain;
        }
        try report(out, finishing, recorded, samples, start, start + elapsed, .drained);
    }
    return states;
}

fn packs(s: anytype, row: usize) f64 {
    if (row != 0) return s.stats[row - 1].energy;
    var total: f64 = 0;
    for (s.stats) |hub| total += hub.energy;
    return total;
}

fn header(out: *Io.Writer, samples: replay.Samples) !void {
    try out.writeAll("start_tick,end_tick,recorded_policy,policy,hub,profit_gbp,delivered,dropped,mean_wait_s,delta_profit_gbp,delta_delivered,delta_dropped,delta_mean_wait_s");
    if (samples.mode != .policies) try out.writeAll(",recorded_wind,event");
    if (samples.mode != .policies or samples.drain != .none) try out.writeAll(",energy_packs,delta_energy_packs");
    if (samples.drain != .none) try out.writeAll(",phase,drain_ticks,queued,in_flight");
    try out.writeByte('\n');
}

fn report(out: *Io.Writer, states: anytype, recorded: sim.Policy, samples: replay.Samples, start: usize, cutoff: usize, phase: enum { sample, drained }) !void {
    const width = policiesPerEvent(samples.mode);
    for (states, 0..) |*s, arm| {
        // Matrix rows compare policies under the same event. Weather alone compares events.
        const event = arm / width;
        const baseline = &states[if (samples.mode == .weather) 0 else event * width + @backingInt(recorded)];
        const reference = metrics.summaries(baseline);
        const end: usize = @intFromFloat(s.elapsed * ticks_per_second);
        for (metrics.summaries(s), reference, 0..) |row, ref, i| {
            if (samples.network and i != 0) break;
            const name = if (i == 0) "network" else @TypeOf(s.*).names[i - 1];
            const dropped: i64 = if (i == 0) s.dropped else s.stats[i - 1].dropped;
            const original: i64 = if (i == 0) baseline.dropped else baseline.stats[i - 1].dropped;
            try out.print("{d},{d},{s},{s},{s},{d:.4},{d:.0},{d},{d:.4},{d:.4},{d:.0},{d},{d:.4}", .{
                start,           end,                @tagName(recorded), @tagName(s.policy), name,
                row[2],          row[4],             dropped,            row[7],             row[2] - ref[2],
                row[4] - ref[4], dropped - original, row[7] - ref[7],
            });
            if (samples.mode != .policies) try out.print(",{s},{s}", .{ @tagName(states[0].weather), @tagName(events[event]) });
            if (samples.mode != .policies or samples.drain != .none) {
                const energy = packs(s, i);
                try out.print(",{d:.4},{d:.4}", .{ energy, energy - packs(baseline, i) });
            }
            if (samples.drain != .none) try out.print(",{s},{d},{d:.0},{d:.0}", .{ @tagName(phase), end - cutoff, row[0], row[1] });
            try out.writeByte('\n');
        }
    }
}

pub fn main(init: std.process.Init) !void {
    const source, const start, const horizon, const samples = try replay.windowArgs(init, .branch);
    defer source.close();
    var buf: [8192]u8 = undefined;
    var stdout = Io.File.stdout().writer(init.io, &buf);
    const out = &stdout.interface;
    switch (source.kind) {
        inline else => |kind| _ = try futures(kind.model(), source, init.arena.allocator(), start, horizon, samples, out),
    }
    try out.flush();
}

test "branch before a closure, keep the recorded policy exact through the last tick" {
    const io = std.testing.io;
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const original = try alloc.create(sim.Metro);
    original.* = sim.Metro.start();
    original.policy = .sjf;
    original.weather = .storm;
    original.rate = 6000;
    try replay.record(io, std.testing.allocator, tmp.dir, "run", 3, original);
    const source = try replay.Source.open(io, tmp.dir, "run");
    defer source.close();

    var csv: Io.Writer.Allocating = .init(alloc);
    const start = 479;
    try std.testing.expectError(error.InvalidHorizon, futures(sim.Metro, source, alloc, start, 0, .{}, &csv.writer));
    try std.testing.expectError(error.InvalidHorizon, futures(sim.Metro, source, alloc, source.end, 1, .{}, &csv.writer));
    try std.testing.expectError(error.InvalidHorizon, futures(sim.Metro, source, alloc, start, std.math.maxInt(usize), .{}, &csv.writer));
    const states = try futures(sim.Metro, source, alloc, start, source.end - start, .{ .interval = 120 }, &csv.writer);
    try expectSeries(sim.Metro, source, alloc, start, .{}, csv.written());
    const unchanged = &states[@backingInt(original.policy)];
    try std.testing.expectEqualDeep(original.stats, unchanged.stats);
    try std.testing.expectEqualDeep(metrics.samples(original), metrics.samples(unchanged));
    for (&original.drones, &unchanged.drones) |*a, *b| {
        try std.testing.expectEqual(a.pos, b.pos);
        try std.testing.expectEqual(a.altitude, b.altitude);
        try std.testing.expectEqual(a.battery, b.battery);
    }
    for (states, sim.policies) |*s, policy| {
        try std.testing.expectEqual(policy, s.policy);
        try std.testing.expectEqual(original.weather, s.weather);
        try std.testing.expectEqualDeep(original.random, s.random);
        try std.testing.expectEqual(original.requested, s.requested);
    }
}

test "weather branches keep the saved scheduler and apply viewer events at the chosen tick" {
    const io = std.testing.io;
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const s = try alloc.create(sim.Lisbon);
    s.* = sim.Lisbon.start();
    s.policy = .rate;
    s.weather = .breeze;
    try replay.record(io, std.testing.allocator, tmp.dir, "run", 3, s);
    const source = try replay.Source.open(io, tmp.dir, "run");
    defer source.close();

    var csv: Io.Writer.Allocating = .init(alloc);
    const start = 479;
    const horizon = source.end - start;
    try std.testing.expectError(error.InvalidInterval, futures(sim.Lisbon, source, alloc, start, horizon, .{ .mode = .weather, .interval = 0 }, &csv.writer));
    const states = try futures(sim.Lisbon, source, alloc, start, horizon, .{ .mode = .weather, .interval = 120 }, &csv.writer);
    try std.testing.expectEqualDeep(s.stats, states[0].stats);
    for (states) |*state| {
        try std.testing.expectEqual(s.policy, state.policy);
        try std.testing.expectEqualDeep(s.random, state.random);
        try std.testing.expectEqual(s.requested, state.requested);
    }
    try std.testing.expectEqual(sim.Weather.storm, states[1].weather);
    try std.testing.expectEqual(sim.Weather.breeze, states[1].events.squall.?.previous);
    const front = states[2].events.front.?;
    try std.testing.expectEqual(119.75, front.start);
    try std.testing.expect(front.metro);
    try std.testing.expect(packs(&states[1], 0) != packs(s, 0));
    try std.testing.expect(packs(&states[2], 0) != packs(s, 0));

    try expectSeries(sim.Lisbon, source, alloc, start, .{ .mode = .weather }, csv.written());
    for (events) |event| {
        const marker = try std.fmt.allocPrint(alloc, ",breeze,{s},", .{@tagName(event)});
        try std.testing.expectEqual(3 * (sim.Lisbon.hubs + 1), std.mem.count(u8, csv.written(), marker));
    }
}

test "matrix compares against the saved policy in each event" {
    const io = std.testing.io;
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const s = try alloc.create(sim.Sim);
    s.* = sim.Sim.start();
    s.policy = .rate;
    s.weather = .breeze;
    s.rate = 500;
    try replay.record(io, std.testing.allocator, tmp.dir, "run", 2, s);
    const source = try replay.Source.open(io, tmp.dir, "run");
    defer source.close();

    var csv: Io.Writer.Allocating = .init(alloc);
    const matrix = try futures(sim.Sim, source, alloc, 240, 240, .{ .mode = .matrix }, &csv.writer);
    try std.testing.expectEqual(events.len * sim.policies.len, matrix.len);
    var reference: Io.Writer.Allocating = .init(alloc);
    const weather = try futures(sim.Sim, source, alloc, 240, 240, .{ .mode = .weather }, &reference.writer);
    for (weather, 0..) |*state, i| {
        const first = i * sim.policies.len;
        try std.testing.expectEqualDeep(state.stats, matrix[first + @backingInt(s.policy)].stats);
        for (matrix[first..][0..sim.policies.len], sim.policies) |*arm, policy| {
            try std.testing.expectEqual(policy, arm.policy);
            try std.testing.expectEqualDeep(state.events, arm.events);
            try std.testing.expectEqual(state.weather, arm.weather);
        }
        const marker = try std.fmt.allocPrint(alloc, ",0.0000,0,0,0.0000,breeze,{s},", .{@tagName(events[i])});
        var lines = std.mem.tokenizeScalar(u8, csv.written(), '\n');
        while (lines.next()) |line| {
            if (std.mem.indexOf(u8, line, ",rate,rate,network,") != null and std.mem.indexOf(u8, line, marker) != null) {
                try std.testing.expect(std.mem.endsWith(u8, line, ",0.0000"));
                break;
            }
        } else return error.MissingEventBaseline;
    }
}

// Cross a checkpoint on the first sample and finish with a one-tick tail.
fn expectSeries(comptime Model: type, source: replay.Source, alloc: std.mem.Allocator, start: usize, options: replay.Samples, actual: []const u8) !void {
    var expected: Io.Writer.Allocating = .init(alloc);
    for ([_]usize{ 120, 240, 241 }, 0..) |ticks, i| {
        var single: Io.Writer.Allocating = .init(alloc);
        _ = try futures(Model, source, alloc, start, ticks, options, &single.writer);
        const rows = single.written();
        const offset = if (i == 0) 0 else std.mem.indexOfScalar(u8, rows, '\n').? + 1;
        try expected.writer.writeAll(rows[offset..]);
    }
    try std.testing.expectEqualStrings(expected.written(), actual);
}

test "finishing each cutoff matches independent policy and weather runs" {
    const io = std.testing.io;
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const s = try alloc.create(sim.Sim);
    s.* = sim.Sim.start();
    s.policy = .rate;
    s.rate = 500;
    try replay.record(io, std.testing.allocator, tmp.dir, "run", 3, s);
    const source = try replay.Source.open(io, tmp.dir, "run");
    defer source.close();

    const start = 479;
    for (std.enums.values(replay.Samples.Mode)) |mode| {
        var csv: Io.Writer.Allocating = .init(alloc);
        _ = try futures(sim.Sim, source, alloc, start, source.end - start, .{ .mode = mode, .interval = 120, .drain = .each }, &csv.writer);
        try expectSeries(sim.Sim, source, alloc, start, .{ .mode = mode, .drain = .last }, csv.written());

        var network: Io.Writer.Allocating = .init(alloc);
        _ = try futures(sim.Sim, source, alloc, start, source.end - start, .{ .mode = mode, .interval = 120, .drain = .each, .network = true }, &network.writer);
        var full = std.mem.tokenizeScalar(u8, csv.written(), '\n');
        var totals = std.mem.tokenizeScalar(u8, network.written(), '\n');
        try std.testing.expectEqualStrings(full.next().?, totals.next().?);
        while (full.next()) |line| {
            if (std.mem.indexOf(u8, line, ",network,") != null) try std.testing.expectEqualStrings(line, totals.next().?);
        }
        try std.testing.expect(totals.next() == null);
    }
}

test "drain stops arrivals at the cutoff and includes the last return beyond the recording" {
    const io = std.testing.io;
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var original = sim.Thesis.start();
    original.policy = .rate;
    original.rate = 30;
    try replay.record(io, std.testing.allocator, tmp.dir, "run", 1, &original);
    const source = try replay.Source.open(io, tmp.dir, "run");
    defer source.close();
    try std.testing.expect(original.queued > 0 and original.active() > 0);

    var csv: Io.Writer.Allocating = .init(alloc);
    try std.testing.expectError(error.InvalidWeather, futures(sim.Thesis, source, alloc, 1, source.end - 1, .{ .mode = .matrix }, &csv.writer));
    const states = try futures(sim.Thesis, source, alloc, 1, source.end - 1, .{ .interval = 120, .drain = .last }, &csv.writer);
    const count = sim.policies.len * (sim.Thesis.hubs + 1);
    try std.testing.expectEqual(2 * count, std.mem.count(u8, csv.written(), ",sample,0,"));
    try std.testing.expectEqual(count, std.mem.count(u8, csv.written(), ",drained,"));
    for (states) |*s| {
        try std.testing.expectEqual(original.requested, s.delivered + s.dropped);
        try std.testing.expectEqualDeep(original.random, s.random);
        try std.testing.expectEqual(0, s.active());
        try std.testing.expectEqual(0, s.queued);
    }

    original.rate = 0;
    while (original.queued != 0 or original.active() != 0) original.step(0.25);
    const baseline = &states[@backingInt(original.policy)];
    try std.testing.expectEqual(original.elapsed, baseline.elapsed);
    const ticks: usize = @intFromFloat(original.elapsed * ticks_per_second);
    const marker = try std.fmt.allocPrint(alloc, ",drained,{d},0,0", .{ticks - source.end});
    var lines = std.mem.tokenizeScalar(u8, csv.written(), '\n');
    while (lines.next()) |line| {
        if (std.mem.indexOf(u8, line, ",rate,rate,network,") != null and std.mem.endsWith(u8, line, marker)) break;
    } else return error.MissingDrainedBaseline;
    try std.testing.expectEqualDeep(original.stats, baseline.stats);
}

test "draining a weather comparison keeps event labels and completes even an empty run" {
    const io = std.testing.io;
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const s = try alloc.create(sim.Sim);
    s.* = sim.Sim.start();
    s.rate = 0;
    try replay.record(io, std.testing.allocator, tmp.dir, "empty", 1, s);
    const source = try replay.Source.open(io, tmp.dir, "empty");
    defer source.close();

    var csv: Io.Writer.Allocating = .init(alloc);
    _ = try futures(sim.Sim, source, alloc, 0, source.end, .{ .mode = .weather, .drain = .last }, &csv.writer);
    var lines = std.mem.tokenizeScalar(u8, csv.written(), '\n');
    const columns = std.mem.countScalar(u8, lines.next().?, ',');
    var drained: usize = 0;
    while (lines.next()) |line| {
        try std.testing.expectEqual(columns, std.mem.countScalar(u8, line, ','));
        if (std.mem.endsWith(u8, line, ",drained,0,0,0")) drained += 1;
    }
    try std.testing.expectEqual(events.len * (sim.Sim.hubs + 1), drained);
    for (events) |event| {
        const marker = try std.fmt.allocPrint(alloc, ",calm,{s},", .{@tagName(event)});
        try std.testing.expectEqual(2 * (sim.Sim.hubs + 1), std.mem.count(u8, csv.written(), marker));
    }
}
