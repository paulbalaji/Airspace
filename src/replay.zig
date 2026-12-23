// Saved runs use the same fixed ticks and mutable fields as the interactive
// timeline. A file contains a header, length-prefixed checkpoints and chart
// samples. Keep the index, charts and one disk buffer. The interactive
// timeline holds the short-range snapshots within the active interval.
const std = @import("std");
const sim = @import("sim.zig");
const timeline = @import("timeline.zig");
const metrics = @import("metrics.zig");
const Io = std.Io;
const flate = std.compress.flate;
const heat = @import("heat_index.zig");
const magic = "AIRSPACE";
// London keeps v3. Direct routes use v5 for battery-aware dispatch.
// Preserve the original motion and dispatch rules in v4 recordings.
const format_version = 5;
pub const interval = 120 * timeline.ticks_per_second;
pub const max_minutes = 24 * 60;
const ticks_per_minute = 60 * timeline.ticks_per_second;
const header_len = magic.len + 4;
const Hash = std.hash.Wyhash;

fn row(comptime Model: type) type {
    return [Model.hubs + 1]metrics.Sample;
}

// Walk fields in declaration order. Never write struct padding, inactive
// orders, unused waypoints or empty queue slots to a recording.
fn transfer(stream: anytype, ptr: anytype) !void {
    const reading = @TypeOf(stream) == *Io.Reader;
    const T = @TypeOf(ptr.*);
    switch (@typeInfo(T)) {
        .@"struct" => inline for (@typeInfo(T).@"struct".field_names) |field| try transfer(stream, &@field(ptr, field)),
        .array => for (ptr) |*v| try transfer(stream, v),
        .@"enum" => if (reading) {
            ptr.* = std.enums.fromInt(T, try stream.takeByte()) orelse return error.InvalidReplay;
        } else try stream.writeByte(@backingInt(ptr.*)),
        .bool => if (reading) {
            ptr.* = switch (try stream.takeByte()) {
                0 => false,
                1 => true,
                else => return error.InvalidReplay,
            };
        } else try stream.writeByte(@intFromBool(ptr.*)),
        .int => if (reading) {
            ptr.* = try stream.takeInt(T, .little);
        } else try stream.writeInt(T, ptr.*, .little),
        .float => {
            const Bits = @Int(.unsigned, @bitSizeOf(T));
            if (reading) {
                ptr.* = @bitCast(try stream.takeInt(Bits, .little));
                if (!std.math.isFinite(ptr.*) or @abs(ptr.*) > 1e10) return error.InvalidReplay;
            } else try stream.writeInt(Bits, @bitCast(ptr.*), .little);
        },
        else => @compileError("unsupported checkpoint field " ++ @typeName(T)),
    }
}

// Recordings use 64-bit slots for stop, waypoint and dock indices.
fn transferIndex(stream: anytype, ptr: anytype) !void {
    if (@TypeOf(stream) == *Io.Reader) {
        ptr.* = std.math.cast(@TypeOf(ptr.*), try stream.takeInt(u64, .little)) orelse return error.InvalidReplay;
    } else try stream.writeInt(u64, ptr.*, .little);
}

fn transferOrder(stream: anytype, order: anytype) !void {
    inline for (@typeInfo(@TypeOf(order.*)).@"struct".field_names) |field| {
        if (comptime std.mem.eql(u8, field, "stop")) {
            try transferIndex(stream, &order.stop);
        } else try transfer(stream, &@field(order, field));
    }
}

fn checkpoint(stream: anytype, s: anytype, version: u8) !void {
    const Model = @TypeOf(s.*);
    const Field = std.meta.FieldEnum(Model);
    inline for (@typeInfo(timeline.Timeline(Model).Checkpoint).@"struct".field_names) |field| {
        switch (@field(Field, field)) {
            .enforce_range => if (@TypeOf(stream) == *Io.Reader) {
                s.enforce_range = version >= 5;
            },
            .range_drops, .grounded => if (version >= 5) {
                try transfer(stream, &@field(s, field));
            } else if (@TypeOf(stream) == *Io.Reader) {
                @field(s, field) = 0;
            },
            // Versions 1 and 2 stored the five accumulators as f32.
            .stats => if (version < 3) {
                for (&s.stats) |*stats| {
                    inline for (@typeInfo(sim.Stats).@"struct".field_names) |f| {
                        const value = &@field(stats, f);
                        if (@TypeOf(value.*) == f64) {
                            var old: f32 = if (@TypeOf(stream) == *Io.Reader) undefined else @floatCast(value.*);
                            try transfer(stream, &old);
                            if (@TypeOf(stream) == *Io.Reader) value.* = old;
                        } else try transfer(stream, value);
                    }
                }
            } else try transfer(stream, &s.stats),
            .drones => for (&s.drones) |*d| {
                try transfer(stream, &d.state);
                try transfer(stream, &d.pos);
                try transfer(stream, &d.battery);
                try transfer(stream, &d.altitude);
                try transfer(stream, &d.pulse_start);
                // Depot is fixed by scenario initialisation. A new dispatch
                // overwrites all leg-specific fields before using them.
                if (d.state != .outbound and d.state != .returning) continue;
                try transfer(stream, &d.target);
                try transfer(stream, &d.dispatched);
                try transfer(stream, &d.payload);
                try transferOrder(stream, &d.order);
                if (d.order.stop >= s.homes.len) return error.InvalidReplay;
                try transfer(stream, &d.route.avoid_events);
                try transfer(stream, &d.route.distance);
                try transferIndex(stream, &d.route.index);
                try transferIndex(stream, &d.route.len);
                if (d.route.len > d.route.waypoints.len or d.route.index > d.route.len) return error.InvalidReplay;
                for (d.route.waypoints[0..d.route.len]) |*pt| try transfer(stream, pt);
            },
            .queues => for (&s.queues) |*q| {
                try transfer(stream, &q.len);
                if (q.len >= q.items.len) return error.InvalidReplay;
                for (q.items[0..q.len]) |*order| {
                    try transferOrder(stream, order);
                    if (order.stop >= s.homes.len) return error.InvalidReplay;
                }
            },
            .docks => for (&s.docks, 0..) |*dock, hub| {
                try transfer(stream, &dock.busy);
                try transfer(stream, &dock.head);
                try transfer(stream, &dock.count);
                const fleet = Model.fleetAt(hub);
                if (dock.head >= dock.line.len or dock.count > fleet or dock.busy > fleet - dock.count) return error.InvalidReplay;
                for (0..dock.count) |i| {
                    const id = &dock.line[(dock.head + i) % dock.line.len];
                    try transferIndex(stream, id);
                    if (id.* >= s.drones.len or s.drones[id.*].depot != hub) return error.InvalidReplay;
                }
            },
            else => try transfer(stream, &@field(s, field)),
        }
    }
    for (&s.docks, 0..) |*dock, hub| {
        if (dock.busy > s.padsAt(hub)) return error.InvalidReplay;
    }
    if (s.range_drops > s.dropped or s.grounded > s.drones.len) return error.InvalidReplay;
    if (s.rate < 0 or s.rate > 7500 or s.until_next < 0) return error.InvalidReplay;
}

pub fn compress(data: []const u8, output: *Io.Writer.Allocating, window: []u8) ![]const u8 {
    output.clearRetainingCapacity();
    var encoder = try flate.Compress.init(&output.writer, window, .raw, .fastest);
    try encoder.writer.writeAll(data);
    try encoder.finish();
    // Equal lengths mark an uncompressed block.
    return if (output.written().len < data.len) output.written() else data;
}

pub fn block(w: *Io.Writer, len: usize, payload: []const u8, hash: u64) !void {
    try w.writeInt(u32, @intCast(payload.len), .little);
    try w.writeInt(u32, @intCast(len), .little);
    try w.writeInt(u64, hash, .little);
    try w.writeAll(payload);
}

pub fn createNew(io: Io, dir: Io.Dir, path: []const u8) !Io.File.Atomic {
    // Fail early on a reused filename. Atomic.link also guards races at publish time.
    if (dir.access(io, path, .{})) |_| return error.PathAlreadyExists else |err| switch (err) {
        error.FileNotFound => {},
        else => return err,
    }
    return dir.createFileAtomic(io, path, .{});
}

pub fn record(io: Io, alloc: std.mem.Allocator, dir: Io.Dir, path: []const u8, minutes: u16, s: anytype) !void {
    return writeRecording(io, alloc, dir, path, minutes, s, null);
}

pub fn recordIndexed(io: Io, alloc: std.mem.Allocator, dir: Io.Dir, path: []const u8, minutes: u16, s: anytype) !void {
    if (minutes < 2 or minutes > max_minutes) return error.InvalidDuration;
    const name = try std.fmt.allocPrint(alloc, "{s}.heatmap", .{path});
    defer alloc.free(name);
    var out = try createNew(io, dir, name);
    defer out.deinit(io);
    var buffer: [65536]u8 = undefined;
    var file = out.file.writer(io, &buffer);
    const index = try alloc.create(heat.Builder);
    defer alloc.destroy(index);
    index.* = .{ .writer = &file.interface };
    try writeRecording(io, alloc, dir, path, minutes, s, index);
    try out.link(io);
}

fn writeRecording(io: Io, alloc: std.mem.Allocator, dir: Io.Dir, path: []const u8, minutes: u16, s: anytype, index: ?*heat.Builder) !void {
    if (minutes == 0 or minutes > max_minutes) return error.InvalidDuration;
    // Headless recordings have fixed inputs and no interactive control stream.
    if (s.events.holds.count() != 0 or s.events.squall != null or s.events.front != null) return error.InteractiveRun;
    if (!@TypeOf(s.*).kind.isLondon() and !s.enforce_range) return error.UnsupportedReplay;
    var out = try createNew(io, dir, path);
    defer out.deinit(io);
    const Model = @TypeOf(s.*);
    const end = @as(usize, minutes) * ticks_per_minute;
    const samples = try alloc.alloc(row(Model), end / timeline.sample_ticks + 1);
    defer alloc.free(samples);
    var buf = try Io.Writer.Allocating.initCapacity(alloc, @sizeOf(Model));
    defer buf.deinit();
    var output = try Io.Writer.Allocating.initCapacity(alloc, @sizeOf(Model));
    defer output.deinit();
    var window: [flate.max_window_len]u8 = undefined;
    var buffer: [65536]u8 = undefined;
    var file = out.file.writer(io, &buffer);
    const w = &file.interface;
    try w.writeAll(magic);
    const version: u8 = if (comptime Model.kind.isLondon()) 3 else format_version;
    try w.writeByte(version);
    try w.writeByte(@backingInt(Model.kind));
    try w.writeInt(u16, minutes, .little);
    if (comptime !Model.kind.isLondon()) try w.writeInt(u64, Model.kind.sweepId(), .little);
    const indexed_end = end - end % interval;
    if (index) |idx| try idx.writer.writeAll(heat.magic);
    var run = s.run();
    for (0..end + 1) |tick| {
        if (tick != 0) {
            run.step(true);
            if (index) |idx| {
                if (tick <= indexed_end) try @import("heatmap.zig").sampleTick(&idx.grid, s, run.limit);
            }
        }
        if (tick % interval == 0) {
            buf.clearRetainingCapacity();
            try checkpoint(&buf.writer, s, version);
            const bytes = buf.written();
            const payload = try compress(bytes, &output, &window);
            const hash = Hash.hash(0, bytes);
            try block(w, bytes.len, payload, hash);
            if (index) |idx| {
                // The completed grid belongs to the previous checkpoint.
                const seed = heat.checksum(Model.kind, tick, bytes.len, hash, payload);
                if (tick != 0) try heat.flushGrid(idx.writer, &idx.grid, idx.seed, &output, &window);
                idx.seed = seed;
            }
        }
        if (tick % timeline.sample_ticks == 0) samples[tick / timeline.sample_ticks] = metrics.samples(s);
    }
    const charts = std.mem.sliceAsBytes(samples);
    try block(w, charts.len, charts, Hash.hash(0, charts));
    if (index) |idx| try idx.writer.flush();
    try w.flush();
    try out.link(io);
}

pub const Samples = struct {
    pub const Mode = enum { policies, weather, matrix };

    mode: Mode = .policies,
    interval: ?usize = null,
    drain: enum { none, last, each } = .none,
    network: bool = false,

    fn parse(args: anytype) !Samples {
        var samples: Samples = .{};
        var next = args.next();
        if (next) |arg| {
            if (std.mem.eql(u8, arg, "--weather")) samples.mode = .weather;
            if (std.mem.eql(u8, arg, "--matrix")) samples.mode = .matrix;
            if (samples.mode != .policies or std.mem.eql(u8, arg, "--policies")) {
                next = args.next();
                if (next != null and !std.mem.startsWith(u8, next.?, "--")) {
                    samples.interval = try std.fmt.parseInt(usize, next.?, 10);
                    next = args.next();
                } else if (samples.mode == .policies) return error.MissingInterval;
            }
        }
        if (next) |arg| {
            if (std.mem.eql(u8, arg, "--drain")) {
                samples.drain = .last;
                next = args.next();
            } else if (std.mem.eql(u8, arg, "--drain-each")) {
                if (samples.interval == null) return error.MissingInterval;
                samples.drain = .each;
                next = args.next();
            }
        }
        if (next) |arg| {
            if (!std.mem.eql(u8, arg, "--network") or args.next() != null) return error.UnexpectedArgument;
            samples.network = true;
        }
        return samples;
    }
};

pub fn windowArgs(init: std.process.Init, comptime command: enum { branch, heatmap }) !struct { Source, usize, usize, Samples } {
    var args = init.minimal.args.iterate();
    _ = args.skip();
    const path = args.next() orelse {
        std.debug.print("usage: zig build {s} -- FILE START_TICK HORIZON_TICKS{s}\n", .{ @tagName(command), if (command == .branch) " [--policies INTERVAL_TICKS | --weather [INTERVAL_TICKS] | --matrix [INTERVAL_TICKS]] [--drain | --drain-each] [--network]\n--drain-each requires INTERVAL_TICKS" else "" });
        return error.MissingPath;
    };
    const start = try std.fmt.parseInt(usize, args.next() orelse return error.MissingStart, 10);
    const horizon = try std.fmt.parseInt(usize, args.next() orelse return error.MissingHorizon, 10);
    if (command == .heatmap and args.next() != null) return error.UnexpectedArgument;
    const samples = if (command == .branch) try Samples.parse(&args) else Samples{};
    const source = try Source.open(init.io, .cwd(), path);
    return .{ source, start, horizon, samples };
}

test "drain follows an optional branch mode and interval" {
    const parse = struct {
        fn options(text: []const u8) !Samples {
            var args = std.mem.tokenizeScalar(u8, text, ' ');
            return Samples.parse(&args);
        }
    }.options;
    try std.testing.expectEqual(Samples{}, try parse(""));
    try std.testing.expectEqual(Samples{ .drain = .last }, try parse("--drain"));
    try std.testing.expectEqual(Samples{ .mode = .weather }, try parse("--weather"));
    try std.testing.expectEqual(Samples{ .mode = .weather, .drain = .last }, try parse("--weather --drain"));
    try std.testing.expectEqual(Samples{ .mode = .weather, .interval = 1, .drain = .last }, try parse("--weather 1 --drain"));
    try std.testing.expectEqual(Samples{ .interval = 240 }, try parse("--policies 240"));
    try std.testing.expectEqual(Samples{ .interval = 240, .drain = .last }, try parse("--policies 240 --drain"));
    try std.testing.expectEqual(Samples{ .interval = 240, .drain = .each }, try parse("--policies 240 --drain-each"));
    try std.testing.expectEqual(Samples{ .mode = .weather, .interval = 1, .drain = .each }, try parse("--weather 1 --drain-each"));
    try std.testing.expectEqual(Samples{ .mode = .matrix }, try parse("--matrix"));
    try std.testing.expectEqual(Samples{ .mode = .matrix, .interval = 240, .drain = .each }, try parse("--matrix 240 --drain-each"));
    try std.testing.expectEqual(Samples{ .network = true }, try parse("--network"));
    try std.testing.expectEqual(Samples{ .mode = .matrix, .interval = 240, .drain = .each, .network = true }, try parse("--matrix 240 --drain-each --network"));
    try std.testing.expectError(error.UnexpectedArgument, parse("--network --network"));
    try std.testing.expectError(error.UnexpectedArgument, parse("--network --drain"));
    try std.testing.expectError(error.MissingInterval, parse("--matrix --drain-each"));
    try std.testing.expectError(error.UnexpectedArgument, parse("--matrix --weather"));
    try std.testing.expectError(error.MissingInterval, parse("--drain-each"));
    try std.testing.expectError(error.MissingInterval, parse("--weather --drain-each"));
    try std.testing.expectError(error.UnexpectedArgument, parse("--policies 1 --drain --drain-each"));
    try std.testing.expectError(error.MissingInterval, parse("--policies --drain"));
    try std.testing.expectError(error.UnexpectedArgument, parse("--weather 10 --drain 1"));
    try std.testing.expectError(error.UnexpectedArgument, parse("--drain --drain"));
    try std.testing.expectError(error.UnexpectedArgument, parse("--unknown"));
}

pub const Source = struct {
    // Borrowed from the caller for optional sibling files.
    dir: Io.Dir,
    path: []const u8,
    file: Io.File,
    io: Io,
    kind: sim.Kind,
    end: usize,
    version: u8,

    pub fn read(self: Source, offset: u64, bytes: []u8) !void {
        if (try self.file.readPositionalAll(self.io, bytes, offset) != bytes.len) return error.TruncatedReplay;
    }

    pub fn open(io: Io, dir: Io.Dir, path: []const u8) !Source {
        const file = try dir.openFile(io, path, .{});
        errdefer file.close(io);
        var header: [header_len]u8 = undefined;
        if (try file.readPositionalAll(io, &header, 0) != header.len or !std.mem.eql(u8, header[0..magic.len], magic)) return error.UnsupportedReplay;
        const version = header[magic.len];
        if (version == 0 or version > format_version) return error.UnsupportedReplay;
        const kind = std.enums.fromInt(sim.Kind, header[magic.len + 1]) orelse return error.InvalidReplay;
        const minutes = std.mem.readInt(u16, header[magic.len + 2 ..][0..2], .little);
        if (minutes == 0 or minutes > max_minutes) return error.InvalidDuration;
        if (kind.isLondon() == (version >= 4)) return error.InvalidScenario;
        const source = Source{ .dir = dir, .path = path, .file = file, .io = io, .version = version, .kind = kind, .end = @as(usize, minutes) * ticks_per_minute };
        if (!kind.isLondon()) {
            var fingerprint: [8]u8 = undefined;
            try source.read(header_len, &fingerprint);
            const expected = if (version == 4) kind.mapId() else kind.sweepId();
            if (std.mem.readInt(u64, &fingerprint, .little) != expected) return error.ScenarioMismatch;
        }
        return source;
    }

    pub fn checkWindow(source: Source, start: usize, horizon: usize) !void {
        if (start >= source.end or horizon == 0 or horizon > source.end - start) return error.InvalidHorizon;
    }

    pub fn close(self: Source) void {
        self.file.close(self.io);
    }
};

pub const Block = struct {
    offset: u64,
    len: u32,
    stored: u32,
    hash: u64,

    pub fn index(source: Source, offset: *u64) !Block {
        var header: [16]u8 = undefined;
        // Version 1 omitted the stored size and always wrote raw bytes.
        const bytes = if (source.version == 1) header[4..] else header[0..];
        try source.read(offset.*, bytes);
        const len = std.mem.readInt(u32, header[4..8], .little);
        const stored = if (source.version == 1) len else std.mem.readInt(u32, header[0..4], .little);
        if (stored == 0 or stored > len) return error.InvalidReplay;
        offset.* += bytes.len;
        const result = Block{ .offset = offset.*, .len = len, .stored = stored, .hash = std.mem.readInt(u64, header[8..16], .little) };
        offset.* += stored;
        return result;
    }

    // Hash stored bytes without materializing a block. Chart rows are raw,
    // while the heatmap index binds to the checkpoint as stored on disk.
    pub fn storedHash(self: Block, source: Source, scratch: []u8, seed: u64) !u64 {
        std.debug.assert(scratch.len != 0);
        var hash = Hash.init(seed);
        var pos: usize = 0;
        while (pos < self.stored) {
            const bytes = scratch[0..@min(scratch.len, self.stored - pos)];
            try source.read(self.offset + pos, bytes);
            hash.update(bytes);
            pos += bytes.len;
        }
        return hash.final();
    }

    pub fn load(self: Block, source: Source, bytes: []u8, scratch: []u8, seed: u64) !void {
        if (self.len != bytes.len) return error.InvalidReplay;
        if (self.stored == self.len) {
            try source.read(self.offset, bytes);
        } else {
            if (self.stored > scratch.len) return error.InvalidReplay;
            const payload = scratch[0..self.stored];
            try source.read(self.offset, payload);
            var input = Io.Reader.fixed(payload);
            var window: [flate.max_window_len]u8 = undefined;
            var decoder = flate.Decompress.init(&input, .raw, &window);
            var out = Io.Writer.fixed(bytes);
            const n = decoder.reader.streamRemaining(&out) catch return error.CorruptReplay;
            if (n != bytes.len or input.bufferedLen() != 0) return error.CorruptReplay;
        }
        if (Hash.hash(seed, bytes) != self.hash) return error.CorruptReplay;
    }
};

pub fn Playback(comptime Model: type) type {
    return struct {
        const Self = @This();
        const T = timeline.Timeline(Model);
        source: Source,
        blocks: []Block,
        samples: []row(Model),
        scratch: []u8,

        pub fn init(source: Source, arena: std.mem.Allocator, comptime charts: enum { keep, verify }) !Self {
            if (source.kind != Model.kind) return error.InvalidScenario;
            const blocks = try arena.alloc(Block, source.end / interval + 1);
            var offset: u64 = header_len + if (comptime Model.kind.isLondon()) 0 else @sizeOf(u64);
            var largest: usize = 0;
            for (blocks) |*b| {
                b.* = try Block.index(source, &offset);
                if (b.len < 8 or b.len > @sizeOf(Model)) return error.InvalidReplay;
                largest = @max(largest, @as(usize, b.len) + if (b.stored < b.len) b.stored else 0);
            }
            const chart = try Block.index(source, &offset);
            if (offset != try source.file.length(source.io)) return error.InvalidReplay;
            const rows = source.end / timeline.sample_ticks + 1;
            if (chart.stored != chart.len or chart.len != rows * @sizeOf(row(Model))) return error.InvalidReplay;
            const scratch = try arena.alloc(u8, largest);
            const samples: []row(Model) = if (charts == .keep) try arena.alloc(row(Model), rows) else &.{};
            if (charts == .keep) {
                try chart.load(source, std.mem.sliceAsBytes(samples), &.{}, 0);
            } else if (try chart.storedHash(source, scratch, 0) != chart.hash) return error.CorruptReplay;
            return .{ .source = source, .blocks = blocks, .samples = samples, .scratch = scratch };
        }

        fn decode(self: Self, s: *Model, index: usize) !void {
            if (index >= self.blocks.len) return error.InvalidTick;
            const b = self.blocks[index];
            const bytes = self.scratch[0..b.len];
            try b.load(self.source, bytes, self.scratch[b.len..], 0);
            var reader = Io.Reader.fixed(bytes);
            try checkpoint(&reader, s, self.source.version);
            if (reader.bufferedLen() != 0 or s.elapsed != @as(f32, @floatFromInt(index * interval)) * 0.25) return error.InvalidReplay;
        }

        // Valid only for the most recent decode, before scratch is reused.
        // Block.load keeps compressed input after the decoded bytes.
        pub fn restoredPayload(self: Self, index: usize) []const u8 {
            const b = self.blocks[index];
            const start = if (b.stored < b.len) b.len else 0;
            return self.scratch[start..][0..b.stored];
        }

        // A one-off branch has no need for the viewer's rewind storage.
        pub fn restoreAt(self: Self, s: *Model, tick: usize) !void {
            if (tick > self.source.end) return error.InvalidTick;
            s.* = Model.start();
            try self.decode(s, tick / interval);
            var run = s.run();
            for (0..tick % interval) |_| run.step(true);
        }

        pub fn restore(self: Self, t: *T, index: usize) !void {
            try self.decode(&t.state, index);
            t.begin(index * interval);
        }

        pub fn seek(self: Self, t: *T, target: usize) !void {
            if (target > self.source.end) return error.InvalidTick;
            // Only cross a file checkpoint when leaving the current interval.
            // Reuse the viewer's short-range snapshots for reverse stepping.
            const index = target / interval;
            if (index * interval != t.origin) try self.restore(t, index);
            t.seekRecorded(target - t.origin, 80);
        }
    };
}

test "compact indices preserve 64-bit checkpoint slots and reject truncation" {
    inline for (.{ u8, u16, std.math.IntFittingRange(0, 6000) }) |Index| {
        var bytes: [8]u8 = undefined;
        var out = Io.Writer.fixed(&bytes);
        var value: Index = std.math.maxInt(Index);
        try transferIndex(&out, &value);
        try std.testing.expectEqual(8, out.end);
        try std.testing.expectEqual(value, std.mem.readInt(u64, &bytes, .little));
        var reader = Io.Reader.fixed(&bytes);
        value = 0;
        try transferIndex(&reader, &value);
        try std.testing.expectEqual(std.math.maxInt(Index), value);
        std.mem.writeInt(u64, &bytes, @as(u64, 1) << @bitSizeOf(Index), .little);
        reader = Io.Reader.fixed(&bytes);
        try std.testing.expectError(error.InvalidReplay, transferIndex(&reader, &value));
    }
}

test "saved runs restore the exact tick, chart history and settings across checkpoint boundaries" {
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    inline for (std.enums.values(sim.Kind)) |kind| try checkSavedRun(kind, io, tmp.dir);
}

// Keep each city's model temporaries in a separate stack frame.
noinline fn checkSavedRun(comptime kind: sim.Kind, io: Io, dir: Io.Dir) !void {
    const Model = kind.model();
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();
    const name = @tagName(Model.kind);
    const reference = try alloc.create(Model);
    reference.* = Model.start();
    reference.policy = .llv;
    // One fractional penny below f32 resolution at this magnitude.
    reference.stats[0].revenue = 1_000_000.001;
    if (Model.thesis) reference.sharing = true else reference.weather = .storm;
    try record(io, std.testing.allocator, dir, name, 3, reference);
    const source = try Source.open(io, dir, name);
    defer source.close();
    try std.testing.expectEqual(if (comptime kind.isLondon()) 3 else format_version, source.version);
    try std.testing.expectEqual(Model.kind, source.kind);
    try std.testing.expectEqual(720, source.end);
    const run = try Playback(Model).init(source, alloc, .keep);
    const t = try alloc.create(timeline.Timeline(Model));
    const s = &t.state;
    s.* = Model.start();
    try run.restore(t, 0);
    try std.testing.expectEqual(@as(f64, 1_000_000.001), s.stats[0].revenue);
    try std.testing.expectEqualDeep(timeline.Settings.read(reference), timeline.Settings.read(s));
    for ([_]usize{ 481, 479, 0, 720, 480, 720 }) |target| {
        while (t.position() != target) try run.seek(t, target);
        try std.testing.expectEqual(@as(f32, @floatFromInt(target)) / 4, s.elapsed);
        if (target % timeline.sample_ticks == 0) try std.testing.expectEqualDeep(run.samples[target / timeline.sample_ticks], metrics.samples(s));
    }
    try std.testing.expectEqualDeep(reference.random, s.random);
    try std.testing.expectEqualDeep(reference.stats, s.stats);
    try std.testing.expectEqual(reference.enforce_range, s.enforce_range);
    try std.testing.expectEqual(reference.range_drops, s.range_drops);
    try std.testing.expectEqual(reference.grounded, s.grounded);
    for (&reference.drones, &s.drones) |*a, *b| {
        try std.testing.expectEqual(a.pos, b.pos);
        try std.testing.expectEqual(a.battery, b.battery);
        try std.testing.expectEqual(a.pulse_start, b.pulse_start);
        try std.testing.expectEqual(a.altitude, b.altitude);
        try std.testing.expectEqual(a.state, b.state);
        if (a.state == .outbound or a.state == .returning) {
            try std.testing.expectEqual(a.order.stop, b.order.stop);
            try std.testing.expectEqual(a.route.index, b.route.index);
            try std.testing.expectEqual(a.route.len, b.route.len);
        }
    }
    try std.testing.expectError(error.InvalidTick, run.seek(t, 721));

    // The decoded interval remains usable without rereading the file.
    run.blocks[1].hash ^= 1;
    // An already visited chart sample needs no simulation work.
    t.seekRecorded(200, 0);
    try std.testing.expectEqual(680, t.position());
    try std.testing.expectEqualDeep(run.samples[680 / timeline.sample_ticks], metrics.samples(s));
    try run.seek(t, 719);
    try std.testing.expectEqual(719, t.position());
    try run.seek(t, 0);
    try std.testing.expectEqual(0, t.position());
    try run.seek(t, 479);
    try std.testing.expectEqual(80, t.position());
    try std.testing.expectError(error.CorruptReplay, run.seek(t, 480));
}

test "reject a stale map, a missing fingerprint and swapped city IDs" {
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const name = "city.airspace";
    var header = magic.* ++ [_]u8{ 4, @backingInt(sim.Kind.lisbon), 1, 0 } ++ @as([8]u8, @splat(0));
    std.mem.writeInt(u64, header[header_len..], sim.Kind.lisbon.mapId() ^ 1, .little);
    try tmp.dir.writeFile(io, .{ .sub_path = name, .data = &header });
    try std.testing.expectError(error.ScenarioMismatch, Source.open(io, tmp.dir, name));
    try tmp.dir.writeFile(io, .{ .sub_path = name, .data = header[0..header_len] });
    try std.testing.expectError(error.TruncatedReplay, Source.open(io, tmp.dir, name));
    header[magic.len] = 3;
    try tmp.dir.writeFile(io, .{ .sub_path = name, .data = header[0..header_len] });
    try std.testing.expectError(error.InvalidScenario, Source.open(io, tmp.dir, name));
    header[magic.len] = format_version;
    std.mem.writeInt(u64, header[header_len..], sim.Kind.lisbon.mapId(), .little);
    try tmp.dir.writeFile(io, .{ .sub_path = name, .data = &header });
    try std.testing.expectError(error.ScenarioMismatch, Source.open(io, tmp.dir, name));
    std.mem.writeInt(u64, header[header_len..], sim.Kind.lisbon.sweepId(), .little);
    header[magic.len + 1] = @backingInt(sim.Kind.newyork);
    try tmp.dir.writeFile(io, .{ .sub_path = name, .data = &header });
    try std.testing.expectError(error.ScenarioMismatch, Source.open(io, tmp.dir, name));
    header[magic.len + 1] = @backingInt(sim.Kind.metro);
    try tmp.dir.writeFile(io, .{ .sub_path = name, .data = &header });
    try std.testing.expectError(error.InvalidScenario, Source.open(io, tmp.dir, name));
}

test "Lisbon checkpoint rejects excess charging and waiting aircraft from another depot" {
    const alloc = std.testing.allocator;
    const s = try alloc.create(sim.Lisbon);
    defer alloc.destroy(s);
    s.* = sim.Lisbon.start();
    var buffer = Io.Writer.Allocating.init(alloc);
    defer buffer.deinit();
    const hub = s.drones[0].depot;
    const dock = &s.docks[hub];
    dock.busy = s.padsAt(hub) + 1;
    try std.testing.expectError(error.InvalidReplay, checkpoint(&buffer.writer, s, format_version));
    buffer.clearRetainingCapacity();
    dock.busy = 0;
    const other = &s.docks[(hub + 1) % s.docks.len];
    other.count = 1;
    other.line[0] = 0;
    try std.testing.expectError(error.InvalidReplay, checkpoint(&buffer.writer, s, format_version));
}

test "reject invalid durations, accidental overwrites, truncated and damaged recordings" {
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const name = "test.airspace";
    var s = sim.Thesis.start();
    for ([_]u16{ 0, max_minutes + 1 }) |duration| try std.testing.expectError(error.InvalidDuration, record(io, std.testing.allocator, tmp.dir, name, duration, &s));
    try record(io, std.testing.allocator, tmp.dir, name, 1, &s);
    try std.testing.expectError(error.PathAlreadyExists, record(io, std.testing.allocator, tmp.dir, name, 1, &s));
    const data = try tmp.dir.readFileAlloc(io, name, std.testing.allocator, .limited(1024 * 1024));
    defer std.testing.allocator.free(data);
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const Player = Playback(sim.Thesis);
    try tmp.dir.writeFile(io, .{ .sub_path = name, .data = data[0 .. data.len - 1] });
    {
        const truncated = try Source.open(io, tmp.dir, name);
        defer truncated.close();
        try std.testing.expectError(error.InvalidReplay, Player.init(truncated, arena.allocator(), .keep));
    }
    data[header_len + 16] ^= 1;
    try tmp.dir.writeFile(io, .{ .sub_path = name, .data = data });
    const damaged = try Source.open(io, tmp.dir, name);
    defer damaged.close();
    const run = try Player.init(damaged, arena.allocator(), .keep);
    const t = try arena.allocator().create(timeline.Timeline(sim.Thesis));
    try std.testing.expectError(error.CorruptReplay, run.restore(t, 0));
    try std.testing.expectError(error.CorruptReplay, run.restoreAt(&t.state, 1));
    try std.testing.expectError(error.InvalidTick, run.restoreAt(&t.state, damaged.end + 1));
}

test "reject oversized stored and decoded lengths before allocating, and bound inflation" {
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const name = "size.airspace";
    var s = sim.Thesis.start();
    try record(io, std.testing.allocator, tmp.dir, name, 1, &s);
    const data = try tmp.dir.readFileAlloc(io, name, std.testing.allocator, .limited(1024 * 1024));
    defer std.testing.allocator.free(data);
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const Player = Playback(sim.Thesis);
    const stored = data[header_len..][0..4];
    const decoded = data[header_len + 4 ..][0..4];
    const len = std.mem.readInt(u32, decoded, .little);
    try std.testing.expect(std.mem.readInt(u32, stored, .little) < len);
    for ([_]*[4]u8{ stored, stored, decoded }, [_]u32{ 0, len + 1, @sizeOf(sim.Thesis) + 1 }) |field, n| {
        const saved = field.*;
        defer field.* = saved;
        std.mem.writeInt(u32, field, n, .little);
        try tmp.dir.writeFile(io, .{ .sub_path = name, .data = data });
        const bad = try Source.open(io, tmp.dir, name);
        defer bad.close();
        try std.testing.expectError(error.InvalidReplay, Player.init(bad, arena.allocator(), .keep));
    }
    std.mem.writeInt(u32, decoded, len - 1, .little);
    try tmp.dir.writeFile(io, .{ .sub_path = name, .data = data });
    const bad = try Source.open(io, tmp.dir, name);
    defer bad.close();
    const run = try Player.init(bad, arena.allocator(), .keep);
    const t = try arena.allocator().create(timeline.Timeline(sim.Thesis));
    try std.testing.expectError(error.CorruptReplay, run.restore(t, 0));
}

test "versions 1 and 2 widen checkpoint statistics and preserve chart samples" {
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();
    var s = sim.Thesis.start();
    s.policy = .sjf;
    s.stats[1] = .{ .delivered = 5, .dropped = 2, .wait_seconds = 1.25, .delivery_seconds = 50.5, .revenue = 12.75, .evicted_value = 3.5, .energy = 0.125 };
    var state = Io.Writer.Allocating.init(alloc);
    try checkpoint(&state.writer, &s, 2);
    // Pin the original wire layout independently of the reader.
    const legacy = [_]u32{ 5, 2, 0x3fa00000, 0x424a0000, 0x414c0000, 0x40600000, 0x3e000000 };
    try std.testing.expect(std.mem.indexOf(u8, state.written(), std.mem.asBytes(&legacy)) != null);
    const rows: [ticks_per_minute / timeline.sample_ticks + 1]row(sim.Thesis) = @splat(metrics.samples(&s));

    for ([_]u8{ 1, 2 }) |version| {
        var file = Io.Writer.Allocating.init(alloc);
        const w = &file.writer;
        try w.writeAll(magic);
        try w.writeByte(version);
        try w.writeByte(@backingInt(sim.Thesis.kind));
        try w.writeInt(u16, 1, .little);
        for ([_][]const u8{ state.written(), std.mem.sliceAsBytes(&rows) }) |bytes| {
            if (version == 2) try w.writeInt(u32, @intCast(bytes.len), .little);
            try w.writeInt(u32, @intCast(bytes.len), .little);
            try w.writeInt(u64, Hash.hash(0, bytes), .little);
            try w.writeAll(bytes);
        }
        try tmp.dir.writeFile(io, .{ .sub_path = "legacy", .data = file.written() });
        const source = try Source.open(io, tmp.dir, "legacy");
        defer source.close();
        const run = try Playback(sim.Thesis).init(source, alloc, .keep);
        var restored: sim.Thesis = undefined;
        try run.restoreAt(&restored, 0);
        try std.testing.expectEqualSlices(u8, state.written(), run.restoredPayload(0));
        try std.testing.expectEqual(s.policy, restored.policy);
        try std.testing.expectEqualDeep(s.stats, restored.stats);
        try std.testing.expectEqualSlices(row(sim.Thesis), &rows, run.samples);
        const headless = try Playback(sim.Thesis).init(source, alloc, .verify);
        try std.testing.expectEqual(0, headless.samples.len);
        try headless.restoreAt(&restored, 0);
        try std.testing.expectEqualDeep(s.stats, restored.stats);
    }
}

test "headless replay checks the entire chart block without retaining it" {
    const io = std.testing.io;
    const alloc = std.testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var arena = std.heap.ArenaAllocator.init(alloc);
    defer arena.deinit();
    var state = sim.Thesis.start();
    try record(io, alloc, tmp.dir, "run", 12, &state);
    const source = try Source.open(io, tmp.dir, "run");
    defer source.close();
    const Player = Playback(sim.Thesis);
    const replayed = try Player.init(source, arena.allocator(), .verify);
    try std.testing.expectEqual(0, replayed.samples.len);
    const last = replayed.blocks[replayed.blocks.len - 1];
    var pos = last.offset + last.stored;
    const chart = try Block.index(source, &pos);
    try std.testing.expect(chart.len > replayed.scratch.len);
    const file = try tmp.dir.openFile(io, "run", .{ .mode = .write_only });
    defer file.close(io);
    var byte: [1]u8 = undefined;
    try source.read(pos - 1, &byte);
    byte[0] ^= 1;
    try file.writePositionalAll(io, &byte, pos - 1);
    inline for (.{ .keep, .verify }) |mode| {
        try std.testing.expectError(error.CorruptReplay, Player.init(source, arena.allocator(), mode));
    }
}

test "version 4 checkpoints retain the original direct flight rules" {
    const t = std.testing;
    const s = try t.allocator.create(sim.Lisbon);
    defer t.allocator.destroy(s);
    s.* = sim.Lisbon.start();
    s.stepSerial(0.25);
    s.rate = 0;
    const d = for (&s.drones) |*drone| {
        if (drone.state == .outbound) break drone;
    } else return error.NoLaunch;
    d.battery = 0;
    d.pos = d.target;
    d.pos.x += 120;
    var buffer = Io.Writer.Allocating.init(t.allocator);
    defer buffer.deinit();
    try checkpoint(&buffer.writer, s, 4);
    var reader = Io.Reader.fixed(buffer.written());
    try checkpoint(&reader, s, 4);
    try t.expect(!s.enforce_range);
    const x = d.pos.x;
    s.stepSerial(0.25);
    try t.expectEqual(x - 4, d.pos.x);
}
