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

// Tile bounds describe actual geometry, including streets and waterways
// that extend beyond the cell containing their centre.
const Tile = struct {
    model: ?r.Model = null,
    center: @Vector(3, f32) = @splat(0),
    extent: @Vector(3, f32) = @splat(0),

    fn visible(self: *const Tile, cam: r.Camera3D, right: @Vector(3, f32)) bool {
        const up = @Vector(3, f32){ cam.up.x, cam.up.y, cam.up.z };
        const offset = self.center - @Vector(3, f32){ cam.target.x, cam.target.y, cam.target.z };
        const scale = cam.fovy / @as(f32, @floatFromInt(r.GetScreenHeight()));
        const width: f32 = @floatFromInt(r.GetScreenWidth());
        inline for (.{ right, up }, .{ width * scale, cam.fovy }) |axis, span| {
            const distance = @abs(@reduce(.Add, offset * axis));
            const radius = @reduce(.Add, self.extent * @abs(axis));
            if (distance > span * 0.5 + radius) return false;
        }
        return true;
    }
};
const directory = @embedFile("data/tiles.bin");
const stride = 18;
var tiles: [directory.len / stride]Tile = @splat(.{});
var shader: ?r.Shader = null;
const palette = [_]u32{ 0x14536a, 0x204941, 0x374458, 0x69899c, 0x819bb3, 0x445970, 0x52647a, 0x3d526b, 0x2c4057, 0x26394d, 0x877f78, 0x516073, 0x667385, 0x173c36, 0x6090ad };

fn load() void {
    const data = @embedFile("data/london.bin");
    var input = std.Io.Reader.fixed(data);
    var window: [std.compress.flate.max_window_len]u8 = undefined;
    var stream = std.compress.flate.Decompress.init(&input, .zlib, &window);
    var colours: [palette.len]r.Color = undefined;
    for (&colours, palette) |*entry, hex| entry.* = color(hex);
    shader = r.LoadShaderFromMemory(@embedFile("london.vert"), @embedFile("london.frag"));
    for (&tiles, 0..) |*tile, i| {
        const row = directory[i * stride ..];
        const count = std.mem.readInt(u32, row[0..4], .little);
        if (count == 0) continue;
        const index_count = std.mem.readInt(u32, row[4..8], .little);
        var bounds: [5]f32 = undefined;
        for (&bounds, 0..) |*f, j| f.* = @as(f32, @floatFromInt(std.mem.readInt(i16, row[8 + j * 2 ..][0..2], .little))) / 100;
        const lo = @Vector(3, f32){ bounds[0], 0, bounds[1] };
        const hi = @Vector(3, f32){ bounds[2], bounds[4], bounds[3] };
        tile.center = (lo + hi) * @as(@Vector(3, f32), @splat(0.5));
        tile.extent = hi - tile.center;
        var mesh = std.mem.zeroes(r.Mesh);
        mesh.vertexCount = @intCast(count);
        mesh.triangleCount = @intCast(index_count / 3);
        mesh.vertices = @ptrCast(@alignCast(r.MemAlloc(count * 12) orelse @panic("London vertices")));
        mesh.colors = @ptrCast(r.MemAlloc(count * 4) orelse @panic("London colours"));
        const vertices: [*]r.Vector3 = @ptrCast(mesh.vertices);
        const colors: [*]r.Color = @ptrCast(mesh.colors);
        var previous: @Vector(7, u8) = @splat(0);
        for (0..count) |j| {
            const delta = stream.reader.takeArray(7) catch @panic("Invalid London data");
            previous +%= delta.*;
            const bytes: [7]u8 = previous;
            vertices[j] = v(@floatFromInt(std.mem.readInt(i16, bytes[0..2], .little)), @floatFromInt(std.mem.readInt(i16, bytes[4..6], .little)), @floatFromInt(std.mem.readInt(i16, bytes[2..4], .little)));
            colors[j] = colours[bytes[6]];
        }
        mesh.indices = @ptrCast(@alignCast(r.MemAlloc(index_count * 2) orelse @panic("London indices")));
        var index: u16 = 0;
        for (mesh.indices[0..index_count]) |*slot| {
            index +%= stream.reader.takeInt(u16, .little) catch @panic("Invalid London index");
            std.debug.assert(index < count);
            slot.* = index;
        }
        r.UploadMesh(&mesh, false);
        // raylib uses the indices pointer to select indexed drawing.
        r.MemFree(mesh.vertices);
        r.MemFree(mesh.colors);
        mesh.vertices = null;
        mesh.colors = null;
        const model = r.LoadModelFromMesh(mesh);
        model.materials[0].shader = shader.?;
        tile.model = model;
    }
    if (stream.reader.discardRemaining() catch @panic("Truncated London data") != 0) @panic("Unexpected London data");
}
pub fn deinit() void {
    for (&tiles) |*tile| {
        if (tile.model) |m| r.UnloadModel(m);
        tile.model = null;
    }
    if (shader) |sh| r.UnloadShader(sh);
    shader = null;
}
pub fn draw(depots: []const @import("sim.zig").Point, cam: r.Camera3D, right: @Vector(3, f32)) void {
    if (shader == null) load();
    for (&tiles) |*tile| {
        if (tile.model) |m| if (tile.visible(cam, right)) r.DrawModel(m, v(0, 0, 0), 1, color(0xffffff));
    }
    // 20 m rooftop landing pads. The HUD pin remains visible at city scale.
    for (depots) |a| {
        box(a.x, 0, a.z, 20, 23, 20, 0x237d80);
        box(a.x, 23, a.z, 20, 1, 20, 0x60ffe0);
        box(a.x, 24, a.z, 18, 0.2, 18, 0x115453);
        for ([_]f32{ -3, 3 }) |dx| box(a.x + dx, 24.2, a.z, 1.5, 0.2, 10, 0x80ffdc);
        box(a.x, 24.2, a.z, 6, 0.2, 1.5, 0x80ffdc);
    }
}
