const std = @import("std");
const ui = @import("ui.zig");
const sim = @import("sim.zig");
const r = @import("ray.zig").r;
const c = @import("city.zig").color;
const archive = @import("history.zig");
const metrics = @import("metrics.zig");

const colors = [_]u32{ ui.blue, ui.gold, ui.mint, 0xc99bff, ui.pink, 0xc9e77e };
const accents = [metrics.titles.len]u32{ ui.gold, ui.blue, ui.pink, ui.mint, ui.mint, ui.gold, ui.blue, ui.gold, ui.blue, ui.pink };
const muted = ui.muted;
const white = ui.white;
const Sample = metrics.Sample;
const Series = struct {
    data: [archive.minutes]Sample = undefined,
    count: usize = 0,
    fn push(self: *Series, s: Sample) void {
        if (self.count == self.data.len) {
            std.mem.copyForwards(Sample, self.data[0 .. self.count - 1], self.data[1..]);
            self.count -= 1;
        }
        self.data[self.count] = s;
        self.count += 1;
    }
};
const Mode = enum { live, original, replay };
var original: [3]Series = undefined;
var replays: [6]Series = @splat(.{});
var sims: [6]sim.Thesis = undefined;
var live: [sim.Metro.hubs + 1]Series = @splat(.{});
var hub: usize = 0;
var mode: Mode = .live;
var page: usize = 0;
var minute: usize = 0;
var shown: [6]bool = @splat(true);
var next_sample: f32 = 0;
var last_sample: ?usize = null;

pub fn init() void {
    for (&original, 0..) |*line, i| {
        line.count = 0;
        for (0..archive.minutes) |m| line.push(archive.sample(i, m));
    }
    startReplay(false);
}
fn startReplay(sharing: bool) void {
    minute = 0;
    for (&sims, 0..) |*s, i| {
        replays[i].count = 0;
        s.* = sim.Thesis.start();
        s.policy = @fromBackingInt(@intCast(i));
        s.sharing = sharing;
        replays[i].push(metrics.metrics(s, null));
    }
}
pub fn reset() void {
    last_sample = null;
    for (&live) |*line| line.count = 0;
    next_sample = 0;
    hub = 0;
    mode = .live;
}
pub fn record(s: anytype) void {
    if (s.elapsed < next_sample) return;
    next_sample += 10;
    for (metrics.samples(s), 0..) |sample, i| live[i].push(sample);
}
fn f(i: anytype) f32 {
    return @floatFromInt(i);
}
// Submit a whole series together. Plot x coordinates always increase.
fn curve(points: []const r.Vector2, bottom: f32, color: r.Color, single: bool) void {
    if (points.len < 2) return;
    r.rlSetTexture(r.rlGetTextureIdDefault());
    r.rlBegin(r.RL_QUADS);
    if (single) for (points[0 .. points.len - 1], points[1..]) |a, b| {
        r.rlColor4ub(color.r, color.g, color.b, 52);
        r.rlVertex2f(a.x, a.y);
        r.rlColor4ub(color.r, color.g, color.b, 2);
        r.rlVertex2f(a.x, bottom);
        r.rlVertex2f(b.x, bottom);
        r.rlColor4ub(color.r, color.g, color.b, 52);
        r.rlVertex2f(b.x, b.y);
    };
    r.rlColor4ub(color.r, color.g, color.b, color.a);
    const radius: f32 = if (single) 1.125 else 0.9;
    for (points[0 .. points.len - 1], points[1..]) |a, b| {
        const dx = b.x - a.x;
        const dy = b.y - a.y;
        const scale = radius / @sqrt(dx * dx + dy * dy);
        const x = dy * scale;
        const y = dx * scale;
        r.rlVertex2f(a.x + x, a.y - y);
        r.rlVertex2f(a.x - x, a.y + y);
        r.rlVertex2f(b.x - x, b.y + y);
        r.rlVertex2f(b.x + x, b.y - y);
    }
    r.rlEnd();
    r.rlSetTexture(0);
}
fn plot(x: i32, y: i32, w: i32, h: i32, idx: usize, lines: []const Series, compact: bool) void {
    const count = lines[0].count;
    if (count == 0) return;
    var low: f32 = 0;
    var high: f32 = 0.01;
    const single = lines.len == 1;
    for (lines, 0..) |*line, i| {
        if (!single and !shown[i]) continue;
        for (line.data[0..count]) |row| {
            high = @max(high, row[idx]);
            low = @min(low, row[idx]);
        }
    }
    const l = x + 13;
    const right = x + w - 14;
    // Reserve room for the time label without making the curve jump on resize.
    const footer = if (compact) std.math.clamp(h - 107, 11, 33) else 33;
    const bottom = y + h - footer;
    const top = y + (if (compact) @as(i32, 38) else if (single) @as(i32, 55) else 74);
    const dx = f(right - l) / f(@max(1, count - 1));
    const dy = f(bottom - top) / (high - low);
    const hover = footer == 33 and ui.inside(l, top, right - l, bottom - top);
    const selected = if (hover) @min(count - 1, @as(usize, @intFromFloat(@round(f(r.GetMouseX() - l) / dx)))) else count - 1;
    const background: u32 = if (compact and ui.inside(x, y, w, h)) ui.raised else ui.panel;
    r.DrawRectangleRounded(.{ .x = f(x), .y = f(y), .width = f(w), .height = f(h) }, 20 / f(h), 4, c(background));
    const title: [:0]const u8 = if (compact and w < 240 and idx == 8) "Avg time / s" else metrics.titles[idx];
    ui.label(l, y + 12, if (compact) 13 else 19, if (compact) muted else white, title);
    for (0..3) |i| ui.rect(l, top + @divTrunc((bottom - top) * @as(i32, @intCast(i)), 2), right - l, 1, ui.line);
    if (hover) ui.rect(l + @as(i32, @intFromFloat(@round(f(selected) * dx))), top, 1, bottom - top, muted);
    var vertices: [archive.minutes]r.Vector2 = undefined;
    const points = vertices[0..count];
    for (lines, 0..) |*line, i| {
        if (!single and !shown[i]) continue;
        const tint = if (single) accents[idx] else colors[i];
        const ink = c(tint);
        for (line.data[0..count], points, 0..) |row, *pt, j| {
            pt.* = .{ .x = f(l) + dx * f(j), .y = f(bottom) - (row[idx] - low) * dy };
        }
        curve(points, f(bottom), ink, single);
        const marker = points[selected];
        r.DrawCircleV(marker, 6, r.Fade(ink, 0.24));
        r.DrawCircleV(marker, 3, ink);
        const value = line.data[selected][idx];
        var buf: [40]u8 = undefined;
        const text = if (idx == 0 or idx == 1 or idx == 4) std.fmt.bufPrintSentinel(&buf, "{d:.0}", .{value}, 0) catch unreachable else std.fmt.bufPrintSentinel(&buf, "{d:.2}", .{value}, 0) catch unreachable;
        if (single) {
            var size: i32 = if (compact) 19 else 24;
            if (compact and ui.textWidth(size, text) + ui.textWidth(13, title) + 6 > right - l) size = 14;
            ui.label(right - ui.textWidth(size, text), y + @divTrunc((if (compact) @as(i32, 36) else 44) - size, 2), size, tint, text);
        } else {
            const xx = l + @divTrunc((right - l) * @as(i32, @intCast(i)), @as(i32, @intCast(lines.len)));
            ui.label(xx, y + 40, 17, tint, text);
        }
    }
    if (footer < 33) return;
    if (compact) {
        if (hover) {
            ui.number(l, bottom + 10, 13, muted, "{d:.1} min ago", .{f(count - 1 - selected) / 6});
        } else {
            ui.number(l, bottom + 10, 13, muted, "Last {d:.1} min", .{f(count - 1) / 6});
        }
    } else {
        ui.number(l, bottom + 10, 13, muted, "{d:.1} min", .{if (single) f(selected) / 6 else f(selected)});
        var buf: [80]u8 = undefined;
        const range = std.fmt.bufPrintSentinel(&buf, "Range  {d:.1} to {d:.1}", .{ low, high }, 0) catch unreachable;
        ui.label(right - ui.textWidth(13, range), bottom + 10, 13, muted, range);
    }
}
pub fn strip(x_origin: i32, width: i32, y: i32, height: i32) bool {
    const w = @divTrunc(width - 15, 4);
    for ([_]usize{ 0, 4, 2, 8 }, 0..) |idx, i| {
        const x = x_origin + 5 + @as(i32, @intCast(i)) * (w + 2);
        plot(x, y, w, height, idx, live[0..1], true);
        if (ui.inside(x, y, w, height) and r.IsMouseButtonPressed(0)) {
            page = switch (i) {
                0, 1 => 0,
                2 => 1,
                else => 2,
            };
            mode = .live;
            hub = 0;
            return true;
        }
    }
    return false;
}
pub fn draw(s: anytype, w: i32, h: i32, saved: bool) bool {
    ui.rect(0, 0, w, h, ui.base);
    ui.label(24, 22, 25, white, "Network results");
    inline for ([_][:0]const u8{ "Live", "Original logs", "Simulate" }, 0..) |name, i| {
        if (ui.button(260 + 130 * i, 18, 122, if (i == 0 and saved) "Saved run" else name, @backingInt(mode) == i)) {
            mode = @fromBackingInt(@intCast(i));
            shown = @splat(true);
        }
    }
    if (ui.button(w - 134, 18, 110, "Map    G", false)) return false;
    if (mode == .replay and ui.button(w - 267, 65, 243, if (sims[0].sharing) "Share overflow   /   On" else "Share overflow   /   Off", sims[0].sharing)) startReplay(!sims[0].sharing);
    if (mode == .replay and minute + 1 < archive.minutes) {
        for (&sims, 0..) |*model, i| {
            for (0..240) |_| model.step(0.25);
            replays[i].push(metrics.metrics(model, null));
        }
        minute += 1;
    }
    const lines: []const Series = switch (mode) {
        .original => &original,
        .live => live[hub .. hub + 1],
        .replay => &replays,
    };
    switch (mode) {
        .live => {
            ui.number(24, 76, 16, muted, "Current policy   {s}   /   10 s samples   /   last {d:.1} min", .{ sim.labels[@backingInt(s.policy)], f(lines[0].count - 1) / 6 });
            const names = @TypeOf(s.*).names;
            if (ui.button(w - 267, 65, 243, if (hub == 0) "All hubs" else names[hub - 1], true)) hub = (hub + 1) % (names.len + 1);
        },
        .original => ui.label(24, 76, 16, muted, "Original SpatialOS runs   /   16 June   /   both controllers   /   359 min"),
        .replay => ui.number(24, 76, 16, muted, "Zig   /   small London   /   identical arrivals   /   {d} of 359 min", .{minute}),
    }
    if (mode != .live) for (lines, 0..) |_, i| {
        const x = 24 + @as(i32, @intCast(i)) * 100;
        ui.rect(x, 113, 12, 12, if (shown[i]) colors[i] else ui.line);
        ui.label(x + 19, 110, 16, if (shown[i]) white else muted, sim.labels[i]);
        if (ui.inside(x, 102, 92, 33) and r.IsMouseButtonPressed(0)) shown[i] = !shown[i];
    };
    const groups = [_][4]usize{ .{ 0, 1, 4, 2 }, .{ 2, 3, 5, 6 }, .{ 7, 8, 9, 4 } };
    for ([_][:0]const u8{ "Load", "Profit", "Timing" }, 0..) |name, i| if (ui.button(w - 300 + @as(i32, @intCast(i)) * 93, 102, 87, name, page == i)) {
        page = i;
    };
    const cw = @divTrunc(w - 58, 2);
    const ch = @divTrunc(h - 190, 2);
    for (groups[page], 0..) |idx, i| plot(24 + @as(i32, @intCast(i % 2)) * (cw + 10), 150 + @as(i32, @intCast(i / 2)) * (ch + 10), cw, ch, idx, lines, false);
    ui.label(24, h - 23, 13, muted, if (mode == .live) "Hover to inspect   /   Click the hub selector to cycle sites   /   Time relative to start of visible window" else "Click a policy to toggle   /   Hover to inspect   /   Minutes from start");
    return true;
}

// Keep the real-time window independent of the simulated playhead.
var realtime: [sim.Metro.hubs + 1]Series = @splat(.{});
var realtime_next: f32 = 0;
pub fn beginSession() void {
    realtime_next = 0;
    for (&realtime) |*line| line.count = 0;
    reset();
}
pub fn switchClock(simulated: bool) void {
    last_sample = null;
    hub = 0;
    mode = .live;
    if (simulated) {
        realtime = live;
        realtime_next = next_sample;
    } else {
        live = realtime;
        next_sample = realtime_next;
    }
}
pub fn follow(tick: usize, samples: anytype) void {
    const end = tick / @import("timeline.zig").sample_ticks + 1;
    if (last_sample == end) return;
    last_sample = end;
    const start = end -| archive.minutes;
    for (0..samples[0].len) |i| {
        live[i].count = end - start;
        for (samples[start..end], 0..) |*row, j| live[i].data[j] = row[i];
    }
}
