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
pub const campus_codes = [_][:0]const u8{ "C2", "C3" };
pub const campus_sites = [_][:0]const u8{ "City University", "South Bank" };
pub const campus_names = [_][:0]const u8{
    campus_codes[0] ++ "  " ++ campus_sites[0],
    campus_codes[1] ++ "  " ++ campus_sites[1],
};

// Simulated depots near clusters of mapped delivery locations. Ordered
// west to east for the fleet overview, in metres from the map origin.
pub const metro_depots = [_]Point{
    p(-5140, -2360), p(-5100, -3600), p(-3960, -4000), p(-2220, -3650),
    p(-900, -1400),  p(680, -2440),   p(700, 1400),    p(690, 4040),
    p(2580, -1370),  p(2990, 1510),   p(3120, -3550),  p(3220, 3900),
    p(4610, -1600),  p(5200, -3740),  p(5610, -430),   p(5640, 3780),
    p(7060, -2300),  p(7450, 2950),   p(8650, -3830),  p(8840, 3640),
};
pub const metro_names = [_][:0]const u8{
    "Paddington",   "Maida Vale",  "St John's Wood", "Camden",
    "Bloomsbury",   "Clerkenwell", "South Bank",     "Kennington",
    "Spitalfields", "Bermondsey",  "Dalston",        "Peckham",
    "Whitechapel",  "Hackney",     "Limehouse",      "Deptford",
    "Bow",          "Greenwich",   "Stratford",      "East Greenwich",
};
pub fn metroAddresses() [1024]Point {
    return decodeAddresses(@embedFile("data/metro.bin"));
}

pub fn decodeAddresses(bytes: *const [4096]u8) [1024]Point {
    var points: [1024]Point = undefined;
    for (&points, 0..) |*a, i| a.* = p(@floatFromInt(std.mem.readInt(i16, bytes[i * 4 ..][0..2], .little)), @floatFromInt(std.mem.readInt(i16, bytes[i * 4 + 2 ..][0..2], .little)));
    return points;
}
