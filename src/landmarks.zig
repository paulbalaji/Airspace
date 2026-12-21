// Original parametric models. All local dimensions in metres, Y up.
// Geographic anchors and design references are in docs/landmarks.md.
const std = @import("std");
const r = @import("ray.zig").r;
const city = @import("city.zig");
const v = city.v;
const color = city.color;
const Vec = r.Vector3;
const tau = std.math.tau;
const ivory = 0xe8e0c7;
const stone = 0xbba990;
const shadow = 0x827663;
const slate = 0x38516a;
const steel = 0x7bb6de;
const silver = 0xd2e5ed;
const gold = 0xf4bd56;
const sides = [_]f32{ -1, 1 };

fn place(x: f32, z: f32, angle: f32) void {
    r.rlPushMatrix();
    r.rlTranslatef(x / 100, 0, z / 100);
    r.rlRotatef(angle, 0, 1, 0);
}
fn block(x: f32, y: f32, z: f32, w: f32, h: f32, d: f32, tint: u32) void {
    r.DrawCube(v(x, y + h / 2, z), w / 100, h / 100, d / 100, color(tint));
}
fn rod(a: Vec, b: Vec, radius: f32, tint: u32) void {
    r.DrawCylinderEx(a, b, radius / 100, radius / 100, 5, color(tint));
}
fn drum(x: f32, y: f32, z: f32, base: f32, top: f32, h: f32, n: i32, tint: u32) void {
    r.DrawCylinder(v(x, y, z), top / 100, base / 100, h / 100, n, color(tint));
}
fn phase(i: usize, div: f32) f32 {
    return @as(f32, @floatFromInt(i)) * tau / div;
}

fn rim(angle: f32, x: f32, radius: f32) Vec {
    return v(x, 71 + radius * @cos(angle), radius * @sin(angle));
}
fn eye() void {
    place(-672, 740, -7.3);
    defer r.rlPopMatrix();
    for (sides) |s| {
        rod(v(39, 3, 32 * s), v(6, 71, 0), 1.7, ivory);
        rod(v(6, 71, 0), v(61, 1, 15 * s), 0.36, stone);
    }
    rod(v(-5, 71, 0), v(10, 71, 0), 3.4, silver);
    for (0..64) |i| {
        const a = phase(i, 64);
        const b = phase(i + 1, 64);
        for (sides) |s| {
            rod(rim(a, s * 1.5, 59), rim(b, s * 1.5, 59), 0.54, silver);
            rod(rim(a, s * 1.5, 59), rim(b, -s * 1.5, 59), 0.15, steel);
        }
        rod(v(if (i % 2 == 0) -4 else 5, 71, 0), rim(a, 0, 59), 0.095, 0x88a7bc);
        if (i % 2 == 0) {
            const y = 71 + 61 * @cos(a);
            const z = 61 * @sin(a);
            rod(v(-3, y, z), v(3, y, z), 2.45, ivory);
            rod(v(-2.4, y, z), v(2.4, y, z), 2.54, 0x528ba3);
        }
    }
}

fn facade(a: Vec, b: Vec, c: Vec, d: Vec, tint: u32) void {
    r.DrawTriangle3D(a, b, c, color(tint));
    r.DrawTriangle3D(a, c, d, color(tint));
}
fn shard() void {
    place(1635, 622, 14);
    defer r.rlPopMatrix();
    const heights = [_]f32{ 287, 298, 309.6, 282, 276, 303, 291, 296 };
    const glass = [_]u32{ 0x6f9baa, 0x4f778e, 0x90b8c9, 0x66889c, 0x40657f, 0x85aac5, 0x527b90, 0x749bb0 };
    drum(0, 0, 0, 31, 4, 266, 8, slate);
    for (heights, 0..) |height, i| {
        const a = phase(i, 8);
        const b = phase(i + 1, 8);
        const left = v(38 * @cos(a), 0, 46 * @sin(a));
        const right = v(38 * @cos(b), 0, 46 * @sin(b));
        const tip = v(7 * @cos(a), height, 7 * @sin(a));
        const edge = v(7 * @cos(b), height - 12, 7 * @sin(b));
        facade(left, tip, edge, right, glass[i]);
        rod(left, tip, 0.65, silver);
        rod(edge, tip, 0.4, silver);
        for (1..24) |j| {
            const t = @as(f32, @floatFromInt(j)) / 26;
            r.DrawLine3D(v((38 - 31 * t) * @cos(a), height * t, (46 - 39 * t) * @sin(a)), v((38 - 31 * t) * @cos(b), (height - 12) * t, (46 - 39 * t) * @sin(b)), color(0x5b829c));
        }
    }
}

fn shell(level: usize, index: usize) Vec {
    const heights = [_]f32{ 0, 17, 35, 53, 71, 89, 107, 125, 143, 160, 171, 178, 180 };
    const radii = [_]f32{ 24, 26, 27, 28, 28.5, 28, 26.5, 24, 20.5, 15, 10, 5, 0 };
    const angle = phase(index + level, 36);
    return v(radii[level] * @cos(angle), heights[level], radii[level] * @sin(angle));
}
fn gherkin() void {
    place(2059, -498, 0);
    defer r.rlPopMatrix();
    for (0..12) |level| for (0..36) |j| {
        const a = shell(level, j);
        const b = shell(level + 1, j);
        const c = shell(level + 1, j + 1);
        const d = shell(level, j + 1);
        const shade: u32 = if (j % 6 < 2) 0x28455d else if ((j + level) % 36 < 16) 0x98bacc else 0x557e98;
        facade(a, b, c, d, shade);
        r.DrawLine3D(a, b, color(silver));
        r.DrawLine3D(d, shell(level + 1, (j + 35) % 36), color(silver));
    };
}

fn cathedral() void {
    place(800, -420, 17);
    defer r.rlPopMatrix();
    block(0, 0, 0, 152, 29, 42, stone);
    block(0, 0, 0, 37, 30, 83, stone);
    block(0, 29, 0, 152, 3, 42, ivory);
    block(0, 30, 0, 37, 3, 83, ivory);
    block(0, 32, 0, 141, 3, 22, slate);
    // Two tiers of paired columns on the west portico.
    block(-76, 1, 0, 2, 28, 26, shadow);
    for ([_]f32{ 0, 15 }) |y| {
        block(-77, y, 0, 7, 2, 28, ivory);
        for (0..6) |i| for (sides) |side| {
            const z = 4.6 * @as(f32, @floatFromInt(i)) - 11.5 + side * 0.7;
            drum(-79, y + 2, z, 0.59, 0.48, 13, 8, ivory);
        };
    }
    block(-77, 30, 0, 7, 2, 28, ivory);
    r.DrawTriangle3D(v(-80, 32, -14), v(-80, 32, 14), v(-80, 39, 0), color(stone));
    for (sides) |s| rod(v(-80, 32, s * 14), v(-80, 39, 0), 0.7, ivory);
    for (sides) |s| {
        for (0..18) |i| {
            const x = @as(f32, @floatFromInt(i)) * 8 - 68;
            block(x, 8, s * 21, 3, 12, 1, shadow);
            block(x + 3, 0, s * 21, 1.5, 29, 2, ivory);
        }
        const z = s * 19;
        block(-67, 0, z, 13, 37, 13, ivory);
        drum(-67, 37, z, 6, 5, 9, 8, stone);
        drum(-67, 46, z, 6, 2, 7, 8, slate);
        drum(-67, 53, z, 1, 0, 4, 8, gold);
    }
    drum(0, 30, 0, 25, 25, 5, 32, ivory);
    drum(0, 35, 0, 20, 20, 20, 32, shadow);
    for (0..32) |i| {
        const angle = phase(i, 32);
        drum(22 * @cos(angle), 35, 22 * @sin(angle), 1, 1, 20, 8, ivory);
    }
    drum(0, 55, 0, 24, 24, 3, 32, ivory);
    drum(0, 58, 0, 21, 21, 7, 32, stone);
    for (0..10) |i| {
        const a = phase(i, 40);
        const b = phase(i + 1, 40);
        drum(0, 65 + 25 * @sin(a), 0, 21 * @cos(a), 21 * @cos(b), 25 * (@sin(b) - @sin(a)), 32, if (i % 2 == 0) 0x576579 else 0x627083);
    }
    drum(0, 89, 0, 5, 4, 10, 12, ivory);
    drum(0, 99, 0, 4, 1, 6, 12, slate);
    rod(v(0, 105, 0), v(0, 111, 0), 0.45, gold);
    rod(v(-2, 109, 0), v(2, 109, 0), 0.4, gold);
}

fn bridge() void {
    place(2404, 499, -23);
    defer r.rlPopMatrix();
    block(0, 8, 0, 18, 2, 266, slate);
    for (sides) |s| {
        const z = 41 * s;
        block(0, 0, z, 51, 9, 18, stone);
        for (sides) |side| {
            const x = side * 10;
            block(x, 8, z, 9, 40, 15, stone);
            block(x, 22, z, 10, 2, 16, ivory);
            block(x, 33, z, 10, 2, 16, ivory);
            block(x, 48, z, 11, 4, 16, ivory);
            for (sides) |dx| for (sides) |dz| {
                drum(x + dx * 4, 10, z + dz * 7, 1.6, 1.6, 47, 8, ivory);
                drum(x + dx * 4, 57, z + dz * 7, 2, 0, 7, 8, slate);
            };
            for (0..16) |j| {
                const t = @as(f32, @floatFromInt(j)) / 16;
                const u = t + 1.0 / 16.0;
                const h = 13 + 29 * (1 - t) * (1 - t);
                const end = 13 + 29 * (1 - u) * (1 - u);
                const from = 41 + 90 * t;
                const to = 41 + 90 * u;
                rod(v(x, h, s * from), v(x, end, s * to), 1.1, steel);
                rod(v(x, 9, s * from), v(x, h, s * from), 0.34, silver);
            }
        }
        block(0, 23, z, 20, 5, 14, ivory);
        block(0, 42, z, 24, 11, 14, stone);
        block(0, 51, z, 27, 3, 16, ivory);
        drum(0, 54, z, 12, 2, 15, 4, slate);
        rod(v(0, 69, z), v(0, 73, z), 0.44, gold);
        for (sides) |side| {
            for (0..5) |k| {
                const x = @as(f32, @floatFromInt(k)) * 4 - 8;
                block(x, 45, z + 7 * side, 2.3, 5, 0.5, slate);
            }
            for (0..3) |k| {
                const y = @as(f32, @floatFromInt(k)) * 9 + 16;
                block(14.6 * side, y, z, 0.4, 4, 2.2, slate);
            }
        }
        const x = s * 8;
        block(x, 42, 0, 4, 4, 82, steel);
        block(x, 44, 0, 4.2, 1.2, 82, slate);
        block(x, 10, 0, 0.7, 1, 266, steel);
    }
}

fn elizabeth() void {
    place(-1011, 1034, 13);
    defer r.rlPopMatrix();
    block(0, 0, 0, 12, 65, 12, stone);
    for (0..4) |face| {
        place(0, 0, @as(f32, @floatFromInt(face)) * 90);
        defer r.rlPopMatrix();
        for (0..5) |j| {
            const x = @as(f32, @floatFromInt(j)) * 2 - 4;
            block(x, 12, 6, 0.9, 37, 0.3, shadow);
            block(x, 66, 5, 1, 5, 0.3, shadow);
        }
        r.DrawCylinderEx(v(0, 55, 6), v(0, 55, 6.4), 0.04, 0.04, 32, color(gold));
        r.DrawCylinderEx(v(0, 55, 6.4), v(0, 55, 6.5), 0.035, 0.035, 32, color(ivory));
        for (0..12) |j| {
            const a = phase(j, 12);
            rod(v(2.7 * @cos(a), 55 + 2.7 * @sin(a), 6.6), v(3.25 * @cos(a), 55 + 3.25 * @sin(a), 6.6), 0.13, slate);
        }
        rod(v(0, 55, 6.7), v(2.3, 56.4, 6.7), 0.15, slate);
        rod(v(0, 55, 6.7), v(-1.6, 56, 6.7), 0.18, slate);
    }
    for ([_]f32{ 10, 30, 49, 60, 64 }) |h| block(0, h, 0, 13, 1, 13, ivory);
    block(0, 65, 0, 10, 6, 10, stone);
    for (sides) |x| for (sides) |z| {
        rod(v(x * 5.6, 0, z * 5.6), v(x * 5.6, 68, z * 5.6), 0.87, ivory);
        drum(x * 5.6, 68, z * 5.6, 1, 0, 5, 4, gold);
    };
    place(0, 0, 45);
    defer r.rlPopMatrix();
    drum(0, 71, 0, 9, 3, 10, 4, slate);
    drum(0, 81, 0, 3, 3, 4, 4, ivory);
    drum(0, 85, 0, 4, 0.4, 9, 4, slate);
    drum(0, 94, 0, 0.45, 0, 2, 6, gold);
}

pub fn draw() void {
    eye();
    shard();
    gherkin();
    cathedral();
    bridge();
    elizabeth();
}
