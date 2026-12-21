const std = @import("std");
const Point = @import("sim.zig").Point;

pub fn p(x: f32, z: f32) Point {
    return .{ .x = x, .z = z };
}

// Fictional hubs, metres east and south of 51.51 N, 0.11 W.
pub const depots = [_]Point{ p(-1650, -420), p(290, -1280), p(1780, -740), p(-332, 1250), p(1430, 782) };
pub const names = [_][:0]const u8{ "Soho", "Clerkenwell", "City", "Lambeth", "Borough" };

pub fn addresses() [128]Point {
    const bytes = @embedFile("data/homes.bin");
    var homes: [128]Point = undefined;
    for (&homes, 0..) |*home, i| {
        home.* = p(@floatFromInt(std.mem.readInt(i16, bytes[i * 4 ..][0..2], .little)), @floatFromInt(std.mem.readInt(i16, bytes[i * 4 + 2 ..][0..2], .little)));
    }
    return homes;
}

// Unity LondonSnapshot_SMALL, reflected north/south and translated to the map.
pub const campuses = [_]Point{ p(518.135, -1813.64), p(570, 1384) };
pub const campus_names = [_][:0]const u8{ "C2  City University", "C3  South Bank" };
