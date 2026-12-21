// Hunt class passenger catamarans, in metres. Local +X points downstream
// along the bridge opening, with the two lanes 21 m off its centreline.
const std = @import("std");
const r = @import("ray.zig").r;
const city = @import("city.zig");
const v = city.v;
const color = city.color;
const Vec = r.Vector3;
const sides = [_]f32{ -1, 1 };
const pearl = 0xf2f4ef;
const ink = 0x101925;
const glass = 0x203446;
const rail = 0xc8d7df;

fn box(x: f32, y: f32, z: f32, w: f32, h: f32, d: f32, tint: u32) void {
    r.DrawCube(v(x, y, z), w / 100, h / 100, d / 100, color(tint));
}
fn face(a: Vec, b: Vec, c: Vec, d: Vec, tint: r.Color) void {
    r.DrawTriangle3D(a, b, c, tint);
    r.DrawTriangle3D(a, c, d, tint);
}

// Taper each deck from a wider lower rectangle to a smaller upper one.
fn deck(base: f32, top: f32, stern: f32, bow: f32, width: f32, inset: f32, rake: f32, tint: u32) void {
    const a = v(stern, base, width);
    const b = v(bow, base, width);
    const c = v(bow, base, -width);
    const d = v(stern, base, -width);
    const e = v(stern + inset, top, width - inset);
    const f = v(bow - rake, top, width - inset);
    const g = v(bow - rake, top, inset - width);
    const h = v(stern + inset, top, inset - width);
    face(a, b, f, e, color(tint));
    face(b, c, g, f, color(tint));
    face(c, d, h, g, color(tint));
    face(d, a, e, h, color(tint));
    face(e, f, g, h, color(tint));
}

fn catamaran(accent: u32) void {
    for (sides) |side| {
        const z = side * 3.05;
        box(-2.25, 0.43, z, 30.87, 1.04, 2.18, ink);
        box(-2.25, 0.31, z, 30.87, 0.18, 2.2, 0xd93440);
        box(-1.3, 1.22, z, 28.97, 1.44, 2.2, pearl);
        // Twin projecting knife bows leave a visible tunnel under the foredeck.
        const tip = v(17.685, 2.06, z);
        const foot = v(16.78, -0.06, z);
        const a = v(13.18, 1.94, z + 1.1);
        const b = v(13.18, 1.94, z - 1.1);
        face(v(13.18, -0.06, z + 1.1), foot, tip, a, color(pearl));
        face(foot, v(13.18, -0.06, z - 1.1), b, tip, color(rail));
        r.DrawTriangle3D(a, tip, b, color(accent));
        box(10.8, 1.89, side * 4.16, 4.85, 0.21, 0.04, accent);
        box(-13.1, 1.07, side * 4.16, 8.1, 1.15, 0.06, ink);
        for (0..5) |i| {
            const x = -17 + @as(f32, @floatFromInt(i)) * 1.25;
            box(x, 1.96, side * 3.94, 0.09, 0.96, 0.09, rail);
        }
        box(-14.5, 2.42, side * 3.94, 5.2, 0.08, 0.09, pearl);
    }
    box(-2, 1.18, 0, 30.3, 0.63, 7.85, pearl);
    box(0, 1.79, 0, 24.3, 0.62, 8.08, pearl);
    deck(2.05, 3.56, -12.6, 12.5, 4.06, 0.45, 3.35, glass);
    box(-1.5, 3.61, 0, 21.8, 0.15, 7.4, pearl);
    // Wraparound glazing, aft canopy and raised wheelhouse.
    for (sides) |side| {
        for (0..12) |i| {
            const x = -11 + @as(f32, @floatFromInt(i)) * 1.78;
            r.DrawCylinderEx(v(x, 2.06, side * 4.07), v(x - 0.3, 3.57, side * 3.62), 0.0007, 0.0007, 4, color(ink));
        }
        box(-13.5, 2.72, side * 3.28, 0.16, 1.77, 0.16, rail);
        box(-6.7, 3.87, side * 2.05, 4.9, 0.39, 1.15, rail);
        box(-6.7, 4.08, side * 2.05, 4.25, 0.06, 0.82, glass);
        box(7.6, 3.89, side * 2.42, 0.8, 0.38, 0.35, if (side > 0) 0x58e7ab else 0xff4b47);
    }
    box(-13.16, 3.57, 0, 2.55, 0.12, 6.91, pearl);
    deck(3.67, 4.5, 3.2, 8.6, 2.33, 0.22, 0.86, ink);
    box(5.55, 4.56, 0, 4.66, 0.13, 4.52, pearl);
    box(1.25, 4.05, 0, 0.24, 0.95, 0.24, rail);
    box(1.25, 4.58, 0, 0.28, 0.16, 2.55, pearl);
    box(-15.1, 1.92, 0, 0.65, 0.84, 6.25, glass);
}

fn wake(seconds: f32, speed: f32) void {
    // Waterjet turbulence and the two outer bow waves fade independently.
    for (sides) |side| {
        var inner = v(-17.65, 0.14, side * 2.22);
        var outer = v(-17.65, 0.14, side * 3.93);
        for (1..25) |i| {
            const t = @as(f32, @floatFromInt(i)) / 24;
            const x = -17.65 - t * speed * 6;
            const ripple = @sin(57 * t - seconds * 6 + side);
            const a = v(x, 0.14, side * (2.22 - 1.95 * t + 0.22 * ripple));
            const b = v(x, 0.14, side * (3.93 + 4 * t + 0.42 * ripple));
            const froth = r.Fade(color(0xe1fbff), (0.66 + 0.19 * ripple) * (1 - t));
            if (side > 0) face(inner, a, b, outer, froth) else face(outer, b, a, inner, froth);
            inner = a;
            outer = b;
        }
        const a = v(16, 0.16, side * 3.9);
        const b = v(-24, 0.16, side * 12.2);
        const c = v(9, 0.16, side * 4.05);
        if (side > 0) r.DrawTriangle3D(a, c, b, color(0xa3d6dc)) else r.DrawTriangle3D(a, b, c, color(0xa3d6dc));
    }
}

const lane = 21;
const turn = std.math.pi * lane / 2.5;
const half_trip = 232 + turn;
fn ferry(seconds: f32, accent: u32) void {
    // Cruise at 7.5 m/s. Each 12 s ramp covers 60 m, easing down to
    // 2.5 m/s for the semicircle before accelerating into the other lane.
    const phase = @mod(seconds, 2 * half_trip);
    const t = @mod(phase, half_trip);
    const sign: f32 = if (phase < half_trip) 1 else -1;
    const ramp = @max(0, 12 - @min(t, 232 - t));
    const speed = 7.5 - 5 * @min(ramp / 12, 1);
    const angle = @max(0, t - 232) * 180 / turn;
    const radians = angle * std.math.pi / 180;
    const offset = if (t > 232) 840 + lane * @sin(radians) else (t - 116) * 7.5 + std.math.copysign(2.5 * ramp * ramp / 12, 116 - t);
    r.rlPushMatrix();
    defer r.rlPopMatrix();
    r.rlTranslatef((160 + sign * offset) / 100, 0, sign * lane * @cos(radians) / 100);
    r.rlRotatef(angle + @as(f32, if (sign > 0) 0 else 180), 0, 1, 0);
    wake(seconds, speed);
    catamaran(accent);
}

pub fn draw(seconds: f32) void {
    r.rlPushMatrix();
    defer r.rlPopMatrix();
    r.rlTranslatef(24.04, 0.03, 4.99);
    r.rlRotatef(-23, 0, 1, 0);
    ferry(seconds + 116 - 275.0 / 7.5, 0xffdc20); // Galaxy
    ferry(seconds + half_trip + 116 + 490.0 / 7.5, 0xbb70ed); // Neptune
}
