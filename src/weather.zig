const std = @import("std");
const Weather = @import("sim.zig").Weather;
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
    const rain = weather == .storm;
    const wind = drift(view, weather);
    const x: i32 = @intFromFloat(area.x);
    const y: i32 = @intFromFloat(area.y);
    const w: i32 = @intFromFloat(area.width);
    const h: i32 = @intFromFloat(area.height);
    r.BeginScissorMode(x, y, w, h);
    defer r.EndScissorMode();
    if (rain) r.DrawRectangleGradientV(x, y, w, h, r.Fade(color(0x849fc2), 0.19), r.Fade(color(0x455e83), 0.04));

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
        const fade = 4 * phase * (1 - phase);
        const alpha = fade * (0.17 + depth * 0.28) * @as(f32, if (rain) 1 else 0.55);
        r.DrawLineEx(.{ .x = head.x - dx * length, .y = head.y - dy * length }, head, 0.65 + depth * 0.7, r.Fade(ink, alpha));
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
