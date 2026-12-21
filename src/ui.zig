const std = @import("std");
const r = @import("ray.zig").r;
const city = @import("city.zig");
const c = city.color;
const mint = 0x5ef2cf;
const gold = 0xffba59;
const white = 0xeef4fa;
const muted = 0x96adc1;
const panel = 0x101b29;
var bold: r.Font = undefined;
var regular: r.Font = undefined;

pub fn font(path: [:0]const u8) r.Font {
    if (!r.FileExists(path.ptr)) return r.GetFontDefault();
    const f = r.LoadFontEx(path.ptr, 48, null, 0);
    r.SetTextureFilter(f.texture, r.TEXTURE_FILTER_BILINEAR);
    return f;
}
pub fn label(x: i32, y: i32, size: i32, tint: u32, s: [:0]const u8) void {
    r.DrawTextEx(if (size >= 17 or size <= 13) bold else regular, s.ptr, .{ .x = @floatFromInt(x), .y = @floatFromInt(y) }, @floatFromInt(size), 0.5, c(tint));
}
pub fn number(x: i32, y: i32, size: i32, tint: u32, comptime fmt: []const u8, args: anytype) void {
    var buf: [100]u8 = undefined;
    label(x, y, size, tint, std.fmt.bufPrintZ(&buf, fmt, args) catch unreachable);
}
pub fn rect(x: i32, y: i32, w: i32, h: i32, tint: u32) void {
    r.DrawRectangle(x, y, w, h, c(tint));
}
pub fn inside(x: i32, y: i32, w: i32, h: i32) bool {
    return r.GetMouseX() >= x and r.GetMouseX() < x + w and r.GetMouseY() >= y and r.GetMouseY() < y + h;
}
pub fn button(x: i32, y: i32, w: i32, s: [:0]const u8, on: bool) bool {
    const hover = inside(x, y, w, 34);
    rect(x, y, w, 34, if (on) mint else if (hover) 0x365065 else 0x203246);
    label(x + 12, y + 9, 15, if (on) panel else white, s);
    return hover and r.IsMouseButtonPressed(0);
}

pub fn init() void {
    bold = font("/System/Library/Fonts/Supplemental/Arial Bold.ttf");
    regular = font("/System/Library/Fonts/Supplemental/Arial.ttf");
}
