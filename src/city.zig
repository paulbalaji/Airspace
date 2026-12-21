const std = @import("std");
const r = @import("ray.zig").r;
pub fn v(x: f32, y: f32, z: f32) r.Vector3 {
    return .{ .x = x / 100, .y = y / 100, .z = z / 100 };
}
pub fn color(hex: u32) r.Color {
    return r.GetColor((hex << 8) | 255);
}
fn box(x: f32, y: f32, z: f32, w: f32, h: f32, d: f32, c: u32) void {
    r.DrawCube(v(x, y + h / 2, z), w / 100, h / 100, d / 100, color(c));
}

// The static London mesh is unpacked and uploaded once per graphics context.
var model: ?r.Model = null;
const palette = [_]u32{ 0x14536a, 0x1f4b43, 0x304358, 0x54738b, 0x698699, 0x344a61, 0x3b5065, 0x2c4159, 0x26394d, 0x1a2a3d };

fn load() r.Model {
    const data = @embedFile("data/london.bin");
    const count = std.mem.readInt(u32, data[0..4], .little);
    var input = std.Io.Reader.fixed(data[4..]);
    var window: [std.compress.flate.max_window_len]u8 = undefined;
    var stream = std.compress.flate.Decompress.init(&input, .zlib, &window);
    var mesh = std.mem.zeroes(r.Mesh);
    mesh.vertexCount = @intCast(count);
    mesh.triangleCount = @intCast(count / 3);
    mesh.vertices = @ptrCast(@alignCast(r.MemAlloc(count * 12) orelse @panic("London vertices")));
    mesh.colors = @ptrCast(r.MemAlloc(count * 4) orelse @panic("London colours"));
    const vertices: [*]r.Vector3 = @ptrCast(mesh.vertices);
    const colors: [*]r.Color = @ptrCast(mesh.colors);
    for (0..count) |i| {
        const bytes = stream.reader.take(7) catch @panic("Invalid London data");
        vertices[i] = v(@floatFromInt(std.mem.readInt(i16, bytes[0..2], .little)), @floatFromInt(std.mem.readInt(i16, bytes[4..6], .little)), @floatFromInt(std.mem.readInt(i16, bytes[2..4], .little)));
        colors[i] = color(palette[bytes[6]]);
    }
    r.UploadMesh(&mesh, false);
    const city = r.LoadModelFromMesh(mesh);
    city.materials[0].shader = r.LoadShaderFromMemory(@embedFile("london.vert"), @embedFile("london.frag"));
    return city;
}
pub fn deinit() void {
    if (model) |m| {
        r.UnloadShader(m.materials[0].shader);
        r.UnloadModel(m);
    }
    model = null;
}
pub fn draw(depots: []const @import("sim.zig").Point) void {
    if (model == null) model = load();
    box(0, -15, 0, 18000, 14, 18000, 0x101b2a);
    r.DrawModel(model.?, v(0, 0, 0), 1, color(0xffffff));
    for (depots) |a| {
        box(a.x, 0, a.z, 148, 28, 148, 0x237d80);
        box(a.x, 28, a.z, 148, 6, 148, 0x60ffe0);
        box(a.x, 34, a.z, 132, 5, 132, 0x115453);
        for ([_]f32{ -24, 24 }) |dx| box(a.x + dx, 39, a.z, 10, 3, 72, 0x80ffdc);
        box(a.x, 39, a.z, 48, 3, 10, 0x80ffdc);
    }
}
