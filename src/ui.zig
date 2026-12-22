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
    return iconButton(x, y, w, .none, s, on);
}

const Icon = enum { none, play, pause, route, chart, next };

pub fn iconButton(x: i32, y: i32, w: i32, icon: Icon, s: [:0]const u8, on: bool) bool {
    const hover = inside(x, y, w, 34);
    tile(x, y, w, 34, if (on) mint else if (hover) 0x454365 else raised);
    const ink: u32 = if (on) base else white;
    const gap: i32 = if (icon == .none) 0 else 18;
    const width = textWidth(15, s);
    const start = x + @divTrunc(w - width - gap, 2);
    const cy = y + 17;
    const cx = start + 6;
    label(if (icon == .next) start else start + gap, y + 9, 15, ink, s);
    switch (icon) {
        .none => {},
        .next => chevron(start + width + 12, cy, false),
        .play => r.DrawPoly(.{ .x = @floatFromInt(cx), .y = @floatFromInt(cy) }, 3, 7, 0, c(ink)),
        .pause => {
            rect(cx - 4, cy - 6, 3, 12, ink);
            rect(cx + 1, cy - 6, 3, 12, ink);
        },
        .chart => {
            rect(cx - 5, cy, 3, 6, ink);
            rect(cx - 1, cy - 6, 3, 12, ink);
            rect(cx + 3, cy - 3, 3, 9, ink);
        },
        .route => {
            r.DrawLine(cx - 4, cy + 4, cx + 4, cy - 4, c(ink));
            r.DrawCircle(cx - 4, cy + 4, 2.5, c(ink));
            r.DrawCircle(cx + 4, cy - 4, 2.5, c(ink));
        },
    }
    return hover and r.IsMouseButtonPressed(0);
}

pub fn init() void {
    title = font("/System/Library/Fonts/Supplemental/Arial Black.ttf", 26);
    bold = font("/System/Library/Fonts/Supplemental/Arial Bold.ttf", 22);
    regular = font("/System/Library/Fonts/Supplemental/Arial.ttf", 22);
}

pub fn chevron(x: i32, y: i32, left: bool) void {
    const dx: i32 = if (left) -3 else 3;
    const tip = r.Vector2{ .x = @floatFromInt(x + dx), .y = @floatFromInt(y) };
    for ([_]i32{ -5, 5 }) |dy| {
        r.DrawLineEx(.{ .x = @floatFromInt(x - dx), .y = @floatFromInt(y + dy) }, tip, 2, c(white));
    }
}

pub fn rightNumber(right: i32, y: i32, size: i32, tint: u32, comptime fmt: []const u8, args: anytype) void {
    var buf: [100]u8 = undefined;
    const s = std.fmt.bufPrintSentinel(&buf, fmt, args, 0) catch unreachable;
    label(right - textWidth(size, s), y, size, tint, s);
}

// A pitched roof and a loading bay. The dark keyline separates the badge
// from traffic, including the cyan rings on aircraft avoiding each other.
pub fn depotIcon(x: i32, y: i32, radius: i32, highlighted: bool) void {
    const fill: u32 = if (highlighted) gold else base;
    const ink: u32 = if (highlighted) base else mint;
    const edge = radius + 2;
    tile(x - edge, y - edge, 2 * edge, 2 * edge, base);
    if (radius > 8) {
        tile(x - radius, y - radius, 2 * radius, 2 * radius, if (highlighted) gold else mint);
        const inner = radius - 1;
        tile(x - inner, y - inner, 2 * inner, 2 * inner, fill);
    }
    const w = @divTrunc(2 * radius, 3);
    const h = @divTrunc(radius, 2);
    const door = @divTrunc(w, 2);
    const top = y - @divTrunc(radius, 6);
    r.DrawTriangle(.{ .x = @floatFromInt(x), .y = @floatFromInt(y - w) }, .{ .x = @floatFromInt(x - w), .y = @floatFromInt(top) }, .{ .x = @floatFromInt(x + w), .y = @floatFromInt(top) }, c(ink));
    rect(x - w, top, 2 * w, y + h - top, ink);
    rect(x - door, y, 2 * door, h, fill);
    if (radius >= 12) rect(x - door, y + 2, 2 * door, 1, ink);
}
