// A Thames spritsail barge. Local metres above the water, bow along +X.
const std = @import("std");
const r = @import("ray.zig").r;
const city = @import("city.zig");
const color = city.color;
const V = @Vector(3, f32);
const sides = [_]f32{ -1, 1 };
const pitch = 0x18212c;
const oak = 0xb77442;
const flax = 0xffdc9c;

fn point(p: V) r.Vector3 {
    return city.v(p[0], p[1], p[2]);
}
fn spar(a: V, b: V, radius: f32, tint: u32) void {
    r.DrawCylinderEx(point(a), point(b), radius / 100, radius / 100, 6, color(tint));
}
fn rope(a: V, b: V) void {
    r.DrawLine3D(point(a), point(b), color(0x82634a));
}
fn box(center: V, size: V, tint: u32) void {
    r.DrawCube(point(center), size[0] / 100, size[1] / 100, size[2] / 100, color(tint));
}
fn face(a: V, b: V, c: V, d: V, tint: u32) void {
    r.DrawTriangle3D(point(a), point(b), point(c), color(tint));
    r.DrawTriangle3D(point(a), point(c), point(d), color(tint));
}

fn hull() void {
    // Stations give the sheer and half beam of the flat-bottomed hull.
    const stations = [_]V{
        .{ -13, 2.2, 1.6 }, .{ -11, 2.0, 2.5 }, .{ -7, 1.8, 3 }, .{ 6, 1.8, 3 },
        .{ 9, 1.9, 2.55 },  .{ 12, 2.15, 1.1 }, .{ 13, 2.4, 0 },
    };
    const reflect: V = .{ 1, 1, -1 };
    for (stations[0 .. stations.len - 1], stations[1..]) |a, b| {
        face(a, b, b * reflect, a * reflect, 0xa77850);
        for (sides) |side| {
            const left = if (side > 0) a else b * reflect;
            const right = if (side > 0) b else a * reflect;
            const foot = V{ 0, -0.25, 0 };
            const taper = V{ 0.97, 0, 0.92 };
            face(left * taper + foot, right * taper + foot, right, left, pitch);
            spar(left, right, 0.12, flax);
            const drop = V{ 0, 0.36, 0 };
            spar(left - drop, right - drop, 0.085, 0xb33e24);
        }
    }
    box(.{ -12.8, 1, 0 }, .{ 0.4, 2.35, 3.2 }, pitch);
    box(.{ -10.3, 2.5, 0 }, .{ 3.3, 1.2, 3.6 }, 0x824735);
    box(.{ -10.3, 3.17, 0 }, .{ 3.55, 0.2, 3.9 }, flax);
    for (sides) |side| {
        for (0..3) |i| box(.{ -11.35 + @as(f32, @floatFromInt(i)), 2.66, 1.82 * side }, .{ 0.67, 0.54, 0.09 }, 0x204058);
        // Raised timber leeboards on the outside of the gunwales.
        spar(.{ 1.6, 1.56, 3.13 * side }, .{ -3.2, 0.89, 3.13 * side }, 0.37, oak);
        spar(.{ 1.6, 1.56, 3.13 * side }, .{ 1.6, 1.56, 3.56 * side }, 0.21, pitch);
    }
    box(.{ -2.8, 2.11, 0 }, .{ 10.6, 0.58, 4.45 }, 0x435864);
    for (0..7) |i| box(.{ -7.6 + @as(f32, @floatFromInt(i)) * 1.6, 2.46, 0 }, .{ 0.14, 0.12, 4.5 }, oak);
    box(.{ 7.1, 2.11, 0 }, .{ 3.8, 0.56, 3.6 }, 0x435864);
}

fn sail(tack: V, clew: V, throat: V, peak: V, belly: f32) void {
    // A cambered strip of canvas between each seam. The top edge can
    // collapse to a single point for triangular staysails.
    const panels = [_]u32{ 0x9f3825, 0xb64227, 0xc9552d, 0xd96234, 0xe57340, 0xdb6031, 0xc84a2b, 0xaf3523 };
    var low = tack;
    var high = throat;
    for (panels, 1..) |tint, i| {
        const t = @as(f32, @floatFromInt(i)) / panels.len;
        const weight: V = @splat(t);
        const billow = 4 * t * (1 - t) * belly;
        const foot = tack + (clew - tack) * weight + V{ 0, -billow * 0.15, billow };
        const head = throat + (peak - throat) * weight + V{ 0, 0, if (@reduce(.And, throat == peak)) 0 else billow * 0.45 };
        face(low, foot, head, high, tint);
        face(low, high, head, foot, tint);
        low = foot;
        high = head;
    }
}

fn canvas() void {
    const mast = V{ 3, 24, 0 };
    const hounds = V{ 3, 15, 0 };
    const peak = V{ -7.8, 17.2, 3.2 };
    const clew = V{ -8.5, 4.1, 3.45 };
    const jib = V{ 16, 3, 0 };
    spar(.{ 3, 1.7, 0 }, mast, 0.16, oak);
    spar(.{ 9, 2, 0 }, jib, 0.11, oak);
    spar(.{ 3, 3, 0 }, peak, 0.13, oak);
    sail(.{ 3, 3.65, 0 }, clew, hounds, peak, 1.15);
    sail(.{ 3, 15.35, 0 }, .{ -7.3, 17.5, 3.05 }, .{ 3, 23.25, 0 }, .{ 3, 23.25, 0 }, 0.7);
    sail(.{ 4, 4.2, 0.7 }, .{ 12.6, 2.6, 0 }, hounds, hounds, 0.85);
    sail(.{ 8.2, 10, 0.8 }, jib, .{ 3, 22.7, 0 }, .{ 3, 22.7, 0 }, 0.55);
    rope(mast, jib);
    rope(mast, peak);
    rope(clew, .{ -10, 2, 2 });
    for (sides) |side| {
        rope(hounds, .{ 1, 1.8, side * 3 });
        rope(hounds, .{ 4.5, 1.8, side * 3 });
        rope(mast, .{ -6, 1.8, side * 3 });
    }
    const mizzen = V{ -11.8, 10, 0 };
    spar(.{ -11.8, 1.8, 0 }, mizzen, 0.11, oak);
    spar(.{ -11.8, 3.4, 0 }, .{ -15, 3.7, 1.2 }, 0.08, oak);
    sail(.{ -11.8, 3.5, 0 }, .{ -15, 3.8, 1.2 }, .{ -11.8, 9.6, 0 }, .{ -14.4, 8.7, 1 }, 0.3);
    const tip = point(.{ -0.6, 23.65, 0.35 });
    const lower = point(.{ 3, 23.1, 0 });
    r.DrawTriangle3D(point(mast), lower, tip, color(0xffc44d));
    r.DrawTriangle3D(point(mast), tip, lower, color(0xffc44d));
}

pub fn draw(x: f32, z: f32, heading: f32) void {
    r.rlPushMatrix();
    defer r.rlPopMatrix();
    r.rlTranslatef(x / 100, 0.03, z / 100);
    r.rlRotatef(-heading * 180 / std.math.pi, 0, 1, 0);
    for (sides) |side| {
        const off: V = .{ 0, 0, 0.28 };
        const bow = V{ 12, 0.12, side * 0.55 };
        const shoulder = V{ 6, 0.12, side * 3.3 };
        const trail = V{ -26, 0.12, side * 9.4 };
        face(bow, shoulder, shoulder + off, bow + off, 0x91dbe0);
        face(shoulder, trail, trail + off, shoulder + off, 0x4696a9);
    }
    hull();
    canvas();
}
