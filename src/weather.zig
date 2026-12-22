const std = @import("std");
const sim = @import("sim.zig");
const Weather = sim.Weather;
const Orbit = @import("orbit.zig").Orbit;
const r = @import("ray.zig").r;
const color = @import("city.zig").color;

// Orthographic projection of eastward wind and falling rain. Screen Y points down.
fn drift(view: Orbit, weather: Weather) [2]f32 {
    const basis = view.basis();
    const fall: f32 = if (weather == .storm) 10 else 0;
    return .{ weather.wind() * basis.right[0], fall * basis.up[1] - weather.wind() * basis.up[0] };
}

pub fn draw(view: Orbit, area: r.Rectangle, weather: Weather, seconds: f64) void {
    if (weather == .calm) return;
    const x: i32 = @intFromFloat(area.x);
    const y: i32 = @intFromFloat(area.y);
    const w: i32 = @intFromFloat(area.width);
    const h: i32 = @intFromFloat(area.height);
    r.BeginScissorMode(x, y, w, h);
    defer r.EndScissorMode();
    if (weather == .storm) r.DrawRectangleGradientV(x, y, w, h, r.Fade(color(0x849fc2), 0.19), r.Fade(color(0x455e83), 0.04));

    streaks(view, area, weather, seconds, null);
}

// Ground easting is affine in screen coordinates for the orthographic camera.
// Include pivot height so the band stays on the ground in landmark views.
const Band = struct {
    front: sim.Front,
    elapsed: f32,
    mid: struct { x: f32, y: f32 },
    east: f32,
    dx: f32,
    dy: f32,

    fn init(view: Orbit, area: anytype, front: sim.Front, elapsed: f32) Band {
        const b = view.basis();
        const scale = Orbit.baseScale(area.width, area.height) * 100 / view.zoom;
        return .{
            .front = front,
            .elapsed = elapsed,
            .mid = .{ .x = area.x + area.width / 2, .y = area.y + area.height / 2 },
            .east = (view.pivot[0] - view.pivot[1] * b.back[0] / b.back[1]) * 100,
            .dx = b.right[0] * scale,
            .dy = -b.right[2] * scale / b.back[1],
        };
    }

    fn at(self: Band, point: anytype) Weather {
        const x = self.east + (point.x - self.mid.x) * self.dx + (point.y - self.mid.y) * self.dy;
        return self.front.at(x, self.elapsed);
    }

    // Four translucent strips, perpendicular to the screen gradient of x.
    fn shade(self: Band, area: r.Rectangle) void {
        const radius = @sqrt(area.width * area.width + area.height * area.height) / 2;
        const scale = @sqrt(self.dx * self.dx + self.dy * self.dy);
        const ux = self.dx / scale;
        const uy = self.dy / scale;
        const offset = self.front.center(self.elapsed) - self.east;
        const stops = [_]f32{ -sim.Front.outer, -sim.Front.core, 0, sim.Front.core, sim.Front.outer };
        const alpha = [_]u8{ 0, 29, 57, 29, 0 };
        r.rlSetTexture(r.rlGetTextureIdDefault());
        r.rlBegin(r.RL_QUADS);
        for (0..stops.len - 1) |i| {
            for ([_]usize{ i, i + 1 }) |j| {
                const distance = (offset + stops[j]) / scale;
                const x = self.mid.x + distance * ux;
                const y = self.mid.y + distance * uy;
                const span = if (i == j) radius else -radius;
                r.rlColor4ub(132, 159, 194, alpha[j]);
                r.rlVertex2f(x + span * uy, y - span * ux);
                r.rlVertex2f(x - span * uy, y + span * ux);
            }
        }
        r.rlEnd();
        r.rlSetTexture(0);
    }
};

pub fn drawFront(view: Orbit, area: r.Rectangle, front: sim.Front, elapsed: f32, seconds: f64) void {
    const band = Band.init(view, area, front, elapsed);
    r.BeginScissorMode(@intFromFloat(area.x), @intFromFloat(area.y), @intFromFloat(area.width), @intFromFloat(area.height));
    defer r.EndScissorMode();
    band.shade(area);
    streaks(view, area, .storm, seconds, band);
    streaks(view, area, .breeze, seconds, band);
}

fn streaks(view: Orbit, area: r.Rectangle, weather: Weather, seconds: f64, band: ?Band) void {
    const rain = weather == .storm;
    const wind = drift(view, weather);
    // Give each streak a short, staggered life around a fixed screen anchor.
    // Rotating the camera only turns its local path, even hours into a replay.
    const count: u32 = @intFromFloat(@min(1600, area.width * area.height / @as(f32, if (rain) 1450 else 16000)));
    const cycles = seconds / @as(f64, if (rain) 0.48 else 1.8);
    const ink = color(0xd0edff);
    for (0..count) |index| {
        const id: u32 = @intCast(index);
        const age = cycles + @as(f64, @floatFromInt(std.hash.int(id))) / 4294967296;
        const phase: f32 = @floatCast(age - @floor(age));
        const generation: u32 = @intFromFloat(age);
        const bits = std.hash.int(generation *% 2048 +% id);
        const depth = @as(f32, @floatFromInt(bits >> 24)) / 255;
        const dx = wind[0] * (0.55 + depth);
        const dy = wind[1] * (0.55 + depth);
        const distance = (phase - 0.5) * @as(f32, if (rain) 17 else 62);
        const head = r.Vector2{
            .x = area.x + @as(f32, @floatFromInt(bits & 4095)) / 4096 * area.width + dx * distance,
            .y = area.y + @as(f32, @floatFromInt((bits >> 12) & 4095)) / 4096 * area.height + dy * distance,
        };
        const length: f32 = if (rain) 1.2 else 15;
        const tail = r.Vector2{ .x = head.x - dx * length, .y = head.y - dy * length };
        if (band) |b| {
            if (b.at(head) != weather or b.at(tail) != weather) continue;
            // At minimum zoom one gust can span both shoulders across the storm.
            if (!rain and b.at(.{ .x = (tail.x + head.x) / 2, .y = (tail.y + head.y) / 2 }) != weather) continue;
        }
        const fade = 4 * phase * (1 - phase);
        const alpha = fade * (0.17 + depth * 0.28) * @as(f32, if (rain) 1 else 0.55);
        r.DrawLineEx(tail, head, 0.65 + depth * 0.7, r.Fade(ink, alpha));
    }
}

test "wind turns with the map and rain falls towards the ground" {
    const east = Orbit{ .yaw = 0, .elevation = 6 };
    try std.testing.expectEqual([2]f32{ 0, 0 }, drift(east, .calm));
    try std.testing.expectEqual([2]f32{ 3, 0 }, drift(east, .breeze));
    try std.testing.expect(drift(east, .storm)[1] > 9);
    const overhead = Orbit{ .yaw = std.math.pi, .elevation = 90 };
    try std.testing.expectApproxEqAbs(@as(f32, -7), drift(overhead, .storm)[0], 0.001);
    try std.testing.expectApproxEqAbs(@as(f32, 0), drift(overhead, .storm)[1], 0.001);
}

test "offscreen viewer maps rain to ground through yaw, tilt and elevated pivots" {
    const front = sim.Front{ .start = 0, .metro = true };
    const area = .{ .x = 280.0, .y = 65.0, .width = @as(f32, 1640), .height = @as(f32, 807) };
    for ([_]f32{ 6, 26, 90 }, [_]f32{ -1.5, 0.505, 2.7 }) |tilt, yaw| {
        const view = Orbit{ .pivot = .{ 22.27, 0.14, 4.76 }, .yaw = yaw, .elevation = tilt, .zoom = 0.34 };
        const b = view.basis();
        const scale = Orbit.baseScale(area.width, area.height) / view.zoom;
        const band = Band.init(view, area, front, 240);
        for ([_]f32{ -11, -9, 4, 6, 34, 36, 49, 51 }) |east| {
            const delta = @Vector(3, f32){ east, 0, -2 } - view.pivot;
            const p = .{
                .x = area.x + area.width / 2 + @reduce(.Add, delta * b.right) / scale,
                .y = area.y + area.height / 2 - @reduce(.Add, delta * b.up) / scale,
            };
            try std.testing.expectEqual(front.at(east * 100, 240), band.at(p));
        }
    }
}
