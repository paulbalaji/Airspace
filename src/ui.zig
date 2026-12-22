const std = @import("std");
const r = @import("ray.zig").r;
const city = @import("city.zig");
const c = city.color;
pub const base = 0x101020;
pub const panel = 0x19192f;
pub const raised = 0x272742;
pub const line = 0x393956;
pub const white = 0xfff9ef;
pub const muted = 0xb9b7d2;
pub const mint = 0x54eed3;
pub const gold = 0xffbb64;
pub const pink = 0xff73ad;
pub const blue = 0x88bfff;
var title: r.Font = undefined;
var bold: r.Font = undefined;
var regular: r.Font = undefined;

fn font(path: [:0]const u8, size: i32) r.Font {
    if (!r.FileExists(path.ptr)) return r.GetFontDefault();
    // Raylib defaults to ASCII. Include Latin-1 letters used in depot names.
    var glyphs: [95 + 64]c_int = undefined;
    for (glyphs[0..95], 32..) |*g, cp| g.* = @intCast(cp);
    for (glyphs[95..], 192..) |*g, cp| g.* = @intCast(cp);
    const f = r.LoadFontEx(path.ptr, size, &glyphs, glyphs.len);
    r.SetTextureFilter(f.texture, r.TEXTURE_FILTER_BILINEAR);
    return f;
}
fn face(size: i32) r.Font {
    return if (size >= 24) title else if (size >= 17 or size <= 13) bold else regular;
}
pub fn textWidth(size: i32, s: [:0]const u8) i32 {
    return @intFromFloat(@ceil(r.MeasureTextEx(face(size), s.ptr, @floatFromInt(size), 0.5).x));
}
pub fn label(x: i32, y: i32, size: i32, tint: u32, s: [:0]const u8) void {
    caption(x, y, size, c(tint), s);
}
pub fn caption(x: i32, y: i32, size: i32, tint: r.Color, s: [:0]const u8) void {
    r.DrawTextEx(face(size), s.ptr, .{ .x = @floatFromInt(x), .y = @floatFromInt(y) }, @floatFromInt(size), 0.5, tint);
}
pub fn number(x: i32, y: i32, size: i32, tint: u32, comptime fmt: []const u8, args: anytype) void {
    var buf: [100]u8 = undefined;
    label(x, y, size, tint, std.fmt.bufPrintSentinel(&buf, fmt, args, 0) catch unreachable);
}
pub fn rect(x: i32, y: i32, w: i32, h: i32, tint: u32) void {
    r.DrawRectangle(x, y, w, h, c(tint));
}
pub fn tile(x: i32, y: i32, w: i32, h: i32, tint: u32) void {
    r.DrawRectangleRounded(.{ .x = @floatFromInt(x), .y = @floatFromInt(y), .width = @floatFromInt(w), .height = @floatFromInt(h) }, 0.34, 4, c(tint));
}
pub fn inside(x: i32, y: i32, w: i32, h: i32) bool {
    return r.GetMouseX() >= x and r.GetMouseX() < x + w and r.GetMouseY() >= y and r.GetMouseY() < y + h;
}
pub fn button(x: i32, y: i32, w: i32, s: [:0]const u8, on: bool) bool {
    const hover = inside(x, y, w, 34);
    tile(x, y, w, 34, if (on) mint else if (hover) 0x454365 else raised);
    label(x + @divTrunc(w - textWidth(15, s), 2), y + 9, 15, if (on) base else white, s);
    return hover and r.IsMouseButtonPressed(0);
}

pub fn init() void {
    title = font("/System/Library/Fonts/Supplemental/Arial Black.ttf", 26);
    bold = font("/System/Library/Fonts/Supplemental/Arial Bold.ttf", 22);
    regular = font("/System/Library/Fonts/Supplemental/Arial.ttf", 22);
}
