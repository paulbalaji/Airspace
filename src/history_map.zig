const std = @import("std");
const r = @import("ray.zig").r;
const ui = @import("ui.zig");
const city = @import("city.zig");
const map = @import("heatmap.zig");
const Index = @import("heat_index.zig").Index;
const interval = @import("replay.zig").interval;
const ticks = @import("timeline.zig").ticks_per_second;
const History = @This();

pub const Layer = enum {
    off,
    airborne,
    pulses,
    queued,
    pub fn next(self: Layer) Layer {
        return switch (self) {
            .off => .airborne,
            .airborne => .pulses,
            .pulses => .queued,
            .queued => .off,
        };
    }
    fn count(self: Layer, c: map.Cell) u32 {
        return switch (self) {
            .off => unreachable,
            .airborne => c.airborne,
            .pulses => c.pulses,
            .queued => c.queued,
        };
    }
};

start: ?usize = null,
done: usize = 0,
prefix_left: usize = 0,
skipped: bool = false,
grid: map.Grid = undefined,
peak: map.Cell = .{},
checked: bool = false,
index: ?Index = null,

pub fn deinit(self: *History) void {
    if (self.index) |*index| index.deinit();
}

fn window(start: usize, end: usize) usize {
    return @min(300 * ticks, end - start);
}

fn addInterval(self: *History, tick: usize, playback: anytype, arena: std.mem.Allocator) bool {
    if (!self.checked) {
        self.index = Index.open(playback, arena) catch null;
        self.checked = true;
    }
    const index = self.index orelse return false;
    index.add(tick, &self.grid) catch return false;
    return true;
}

pub fn update(self: *History, at: anytype, scratch: anytype, start: usize, playback: anytype, arena: std.mem.Allocator) !bool {
    const duration = window(start, playback.source.end);
    if (duration == 0) return false;
    if (self.start != start) {
        self.start = start;
        self.done = 0;
        self.prefix_left = 0;
        self.skipped = false;
        self.grid = @splat(@splat(.{}));
        // A prefix of at most a third of the interval saves at least
        // five 32-tick updates on a full five-minute selection.
        const offset = start % interval;
        if (offset > 0 and offset <= interval / 3 and duration > interval - offset and self.addInterval(start - offset, playback, arena)) {
            try playback.restoreAt(scratch, start - offset);
            self.prefix_left = offset;
        } else scratch.* = at.*;
    }
    if (self.done == duration) return true;
    var budget: usize = 32;
    if (self.prefix_left != 0) {
        var excluded: map.Grid = @splat(@splat(.{}));
        const step = @min(budget, self.prefix_left);
        try map.advance(&excluded, scratch, step);
        budget -= step;
        self.prefix_left -= step;
        if (!map.subtract(&self.grid, &excluded)) {
            // Discard the whole summary, including earlier prefix chunks.
            self.grid = @splat(@splat(.{}));
            self.prefix_left = 0;
            scratch.* = at.*;
        } else if (self.prefix_left != 0) {
            return false;
        } else {
            self.done = interval - start % interval;
            self.skipped = true;
        }
    }
    while (self.done < duration and budget != 0) {
        const tick = start + self.done;
        const left = duration - self.done;
        if (tick % interval == 0 and left >= interval and self.addInterval(tick, playback, arena)) {
            self.done += interval;
            self.skipped = true;
            continue;
        }
        // A summary advances counts only. Resume from disk once after any
        // consecutive hits, before simulating a missing block or partial tail.
        if (self.skipped) try playback.restoreAt(scratch, tick);
        self.skipped = false;
        const step = @min(budget, left, interval - tick % interval);
        try map.advance(&self.grid, scratch, step);
        self.done += step;
        budget -= step;
    }
    if (self.done < duration) return false;
    self.peak = .{};
    for (&self.grid) |*row| for (row) |cell| {
        inline for (@typeInfo(map.Cell).@"struct".field_names) |field| {
            const peak = &@field(self.peak, field);
            peak.* = @max(peak.*, @field(cell, field));
        }
    };
    return true;
}

const elevation = 0.06;
const palette = [_]u32{ 0x168799, 0x10b3bb, 0x45e7c3, 0xffdd72, 0xff9254, 0xff4565 };

pub fn draw(self: *const History, layer: Layer) void {
    const peak = layer.count(self.peak);
    if (peak == 0) return;
    for (&self.grid, 0..) |*row, z| for (row, 0..) |cell, x| {
        const n = layer.count(cell);
        if (n == 0) continue;
        const ratio = @as(f32, @floatFromInt(n)) / @as(f32, @floatFromInt(peak));
        // A fourth-root scale keeps low traffic visible next to the busiest depots.
        const level = @min(palette.len - 1, @as(usize, @intFromFloat(@sqrt(@sqrt(ratio)) * palette.len)));
        const tint = r.Fade(city.color(palette[level]), 0.9);
        const a: f32 = @floatFromInt(@as(i32, @intCast(x)) + map.west);
        const b: f32 = @floatFromInt(@as(i32, @intCast(z)) + map.north);
        r.DrawPlane(.{ .x = a + 0.5, .y = elevation, .z = b + 0.5 }, .{ .x = 0.97, .y = 0.97 }, tint);
    };
}

pub fn controls(x: i32, width: i32, layer: *Layer) bool {
    const col = @divTrunc(width + 7, 3);
    ui.label(x, 599, 13, ui.muted, "NEXT 5 MIN   /   B");
    for ([_][:0]const u8{ "Density", "Pulses", "Queues" }, 0..) |name, i| {
        const choice: Layer = @fromBackingInt(@intCast(i + 1));
        if (ui.button(x + @as(i32, @intCast(i)) * col, 621, col - 7, name, layer.* == choice)) {
            layer.* = if (layer.* == choice) .off else choice;
            return true;
        }
    }
    return false;
}

pub fn legend(self: *const History, x_origin: i32, layer: Layer, ready: bool, start: usize, end: usize) void {
    const duration = window(start, end);
    const x = x_origin + 31;
    const mint = ui.mint;
    ui.rect(x_origin + 18, 83, 292, 99, ui.base);
    if (!ready) {
        if (duration == 0) ui.label(x, 97, 15, mint, "Rewind to select a window") else {
            const done = if (self.start == start) self.done else 0;
            ui.number(x, 97, 16, mint, "Sampling  /  {d}%", .{100 * done / duration});
            ui.rect(x, 134, 260, 5, ui.line);
            ui.rect(x, 134, @intCast(260 * done / duration), 5, mint);
        }
        return;
    }
    const from = start / ticks;
    const to = (start + duration) / ticks;
    ui.number(x, 93, 15, ui.white, "{d:0>2}:{d:0>2}:{d:0>2}.{d:0>2}  -  {d:0>2}:{d:0>2}:{d:0>2}.{d:0>2}   /   100 m", .{ from / 3600, from / 60 % 60, from % 60, (start % ticks) * 25, to / 3600, to / 60 % 60, to % 60, ((start + duration) % ticks) * 25 });
    const count: f32 = @floatFromInt(layer.count(self.peak));
    if (layer == .pulses) ui.number(x, 116, 15, mint, "Peak  /  {d:.0} avoidance pulses", .{count}) else ui.number(x, 116, 15, mint, "Peak  /  {d:.2} {s}", .{ count / @as(f32, @floatFromInt(duration)), if (layer == .airborne) @as([]const u8, "avg airborne") else "avg queued" });
    for (palette, 0..) |tint, i| ui.rect(x + @as(i32, @intCast(i)) * 44, 140, 42, 9, tint);
    ui.label(x, 155, 13, ui.muted, "0");
    ui.label(x + 80, 155, 13, ui.muted, "Fourth-root scale");
    ui.label(x + 234, 155, 13, ui.muted, "Peak");
}

pub fn inspect(self: *History, layer: Layer, view: @import("orbit.zig").Orbit, viewport: r.Rectangle, height: f32, depots: []const @import("sim.zig").Point, names: []const [:0]const u8) void {
    const scale = height / viewport.height;
    const basis = view.basis();
    const mouse = r.GetMousePosition();
    const on_map = r.CheckCollisionPointRec(mouse, viewport);
    const right: i32 = @intFromFloat(viewport.x + viewport.width);
    const cx = viewport.x + viewport.width / 2;
    const cy = viewport.y + viewport.height / 2;
    const duration: f32 = @floatFromInt(self.done);
    if (layer == .queued) {
        const origin: i32 = @intFromFloat(viewport.x);
        for (depots, names) |p, name| {
            const offset = @Vector(3, f32){ p.x / 100, elevation, p.z / 100 } - view.pivot;
            const x: i32 = @intFromFloat(cx + @reduce(.Add, offset * basis.right) / scale);
            const y: i32 = @intFromFloat(cy - @reduce(.Add, offset * basis.up) / scale);
            const count = (map.cell(&self.grid, p) catch continue).queued;
            const mean = @as(f32, @floatFromInt(count)) / duration;
            const y_label = if (x < origin + 325 and y < 210) y + 7 else y - 27;
            if (x < origin + 15 or x > right - 18 or y_label < 66 or y_label + 24 > @as(i32, @intFromFloat(viewport.y + viewport.height))) continue;
            if (x < origin + 325 and y_label < 183) continue;
            if (on_map and ui.inside(x - 20, @min(y, y_label) - 4, 40, 39)) {
                const left = @min(x - 15, right - 170);
                ui.rect(left, y_label, 170, 23, ui.base);
                ui.number(left + 5, y_label + 4, 14, 0xffdd72, "{s}   {d:.2}", .{ name, mean });
            } else {
                ui.rect(x - 15, y_label, 33, 20, ui.base);
                ui.number(x - 9, y_label + 3, 14, 0xffdd72, "{d:.0}", .{mean});
            }
        }
        return;
    }
    if (!on_map) return;
    const hit = view.ground(mouse.x - cx, mouse.y - cy + (elevation - view.pivot[1]) * basis.up[1] / scale, scale);
    const value = layer.count((map.cell(&self.grid, .{ .x = hit[0] * 100, .z = hit[2] * 100 }) catch return).*);
    if (value == 0) return;
    const x = @min(r.GetMouseX() + 10, right - 165);
    const y = @max(r.GetMouseY() - 30, 68);
    ui.rect(x, y, 149, 24, ui.base);
    if (layer == .pulses) ui.number(x + 7, y + 4, 15, ui.mint, "{d} pulses", .{value}) else ui.number(x + 7, y + 4, 15, ui.mint, "{d:.2} avg airborne", .{@as(f32, @floatFromInt(value)) / duration});
}

test "offscreen viewer counts partial heatmap ends around indexed intervals" {
    const replay = @import("replay.zig");
    const Model = @import("sim.zig").Thesis;
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();
    var scratch = Model.start();
    scratch.rate = 60;
    try replay.recordIndexed(io, alloc, tmp.dir, "flight", 8, &scratch);
    const source = try replay.Source.open(io, tmp.dir, "flight");
    defer source.close();
    const playback = try replay.Playback(Model).init(source, alloc, .keep);
    var history: History = .{};
    defer history.deinit();
    const expected = try alloc.create(map.Grid);
    var at: Model = undefined;
    const cases = [_][2]usize{
        .{ source.end - 1, 1 },
        .{ source.end - interval + 1, 15 },
        .{ 0, 8 },
        .{ 1, 8 },
        .{ 32, 10 },
        .{ 160, 18 },
        .{ 161, 23 },
        .{ 239, 23 },
        .{ 240, 8 },
        .{ interval - 1, 8 },
        .{ interval, 8 },
        .{ source.end - interval, 1 },
    };
    for (cases) |case| {
        const start, const frames = case;
        try playback.restoreAt(&at, start);
        for (1..frames + 1) |frame| {
            try std.testing.expectEqual(frame == frames, try history.update(&at, &scratch, start, playback, alloc));
        }
        if (start > source.end - interval) try std.testing.expect(!history.checked);
        expected.* = @splat(@splat(.{}));
        try map.advance(expected, &at, window(start, source.end));
        try std.testing.expectEqualSlices(u8, std.mem.asBytes(expected), std.mem.asBytes(&history.grid));
    }

    // Force subtraction to fail on the second chunk. The remaining 31 ticks
    // in this frame must be sampled from the actual playhead.
    const failed_start = interval + 33;
    try playback.restoreAt(&at, failed_start);
    try std.testing.expect(!try history.update(&at, &scratch, failed_start, playback, alloc));
    try std.testing.expectEqual(1, history.prefix_left);
    history.grid = @splat(@splat(.{}));
    try std.testing.expect(!try history.update(&at, &scratch, failed_start, playback, alloc));
    try std.testing.expectEqual(31, history.done);
    while (!try history.update(&at, &scratch, failed_start, playback, alloc)) {}
    expected.* = @splat(@splat(.{}));
    try map.advance(expected, &at, window(failed_start, source.end));
    try std.testing.expectEqualSlices(u8, std.mem.asBytes(expected), std.mem.asBytes(&history.grid));
}
