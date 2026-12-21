const std = @import("std");
const r = @import("ray.zig").r;
const math = @cImport(@cInclude("raymath.h"));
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
    vao: u32 = 0,
    vertices: u32 = 0,
    indices: u32 = 0,
    index_count: i32 = 0,
    center: @Vector(3, f32) = @splat(0),
    extent: @Vector(3, f32) = @splat(0),

    fn visible(self: *const Tile, cam: r.Camera3D, right: @Vector(3, f32), horizontal_span: f32) bool {
        const up = @Vector(3, f32){ cam.up.x, cam.up.y, cam.up.z };
        const offset = self.center - @Vector(3, f32){ cam.target.x, cam.target.y, cam.target.z };
        inline for (.{ right, up }, .{ horizontal_span, cam.fovy }) |axis, span| {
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

fn load() void {
    const data = @embedFile("data/london.bin");
    var input = std.Io.Reader.fixed(data);
    var window: [std.compress.flate.max_window_len]u8 = undefined;
    var stream = std.compress.flate.Decompress.init(&input, .zlib, &window);
    shader = r.LoadShaderFromMemory(@embedFile("city.vert"), @embedFile("london.frag"));
    if (shader.?.id == r.rlGetShaderIdDefault()) @panic("Invalid London shader");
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
        // Keep the source coordinates in metres. The fourth short selects the
        // palette in city.vert, avoiding a per-vertex CPU colour expansion.
        const vertices = std.heap.page_allocator.alloc([4]i16, count) catch @panic("London vertices");
        defer std.heap.page_allocator.free(vertices);
        var previous: @Vector(7, u8) = @splat(0);
        for (vertices) |*vertex| {
            const delta = stream.reader.takeArray(7) catch @panic("Invalid London data");
            previous +%= delta.*;
            const bytes: [7]u8 = previous;
            vertex.* = .{ std.mem.readInt(i16, bytes[0..2], .little), std.mem.readInt(i16, bytes[4..6], .little), std.mem.readInt(i16, bytes[2..4], .little), bytes[6] };
        }
        const indices = std.heap.page_allocator.alloc(u16, index_count) catch @panic("London indices");
        defer std.heap.page_allocator.free(indices);
        stream.reader.readSliceAll(std.mem.sliceAsBytes(indices)) catch @panic("Invalid London indices");
        var index: u16 = 0;
        for (indices) |*slot| {
            index +%= std.mem.littleToNative(u16, slot.*);
            std.debug.assert(index < count);
            slot.* = index;
        }
        tile.index_count = @intCast(index_count);
        tile.vao = r.rlLoadVertexArray();
        if (tile.vao == 0 or !r.rlEnableVertexArray(tile.vao)) @panic("London requires vertex arrays");
        tile.vertices = r.rlLoadVertexBuffer(vertices.ptr, @intCast(count * 8), false);
        const gl_short = 0x1402;
        r.rlSetVertexAttribute(0, 4, gl_short, false, 8, 0);
        r.rlEnableVertexAttribute(0);
        tile.indices = r.rlLoadVertexBufferElement(indices.ptr, @intCast(index_count * 2), false);
        if (tile.vertices == 0 or tile.indices == 0) @panic("London buffer allocation failed");
        r.rlDisableVertexArray();
        r.rlDisableVertexBuffer();
    }
    if (stream.reader.discardRemaining() catch @panic("Truncated London data") != 0) @panic("Unexpected London data");
}
pub fn deinit() void {
    for (&tiles) |*tile| {
        if (tile.vao == 0) continue;
        r.rlUnloadVertexArray(tile.vao);
        r.rlUnloadVertexBuffer(tile.vertices);
        r.rlUnloadVertexBuffer(tile.indices);
        tile.* = .{};
    }
    if (shader) |sh| r.UnloadShader(sh);
    shader = null;
}
pub fn draw(depots: []const @import("sim.zig").Point, cam: r.Camera3D, right: @Vector(3, f32), horizontal_span: f32) void {
    if (shader == null) load();
    const program = shader.?;
    r.rlEnableShader(program.id);
    const mvp = math.MatrixMultiply(@bitCast(r.rlGetMatrixModelview()), @bitCast(r.rlGetMatrixProjection()));
    r.rlSetUniformMatrix(program.locs[r.SHADER_LOC_MATRIX_MVP], @bitCast(mvp));
    for (&tiles) |*tile| {
        if (tile.vao == 0 or !tile.visible(cam, right, horizontal_span)) continue;
        _ = r.rlEnableVertexArray(tile.vao);
        r.rlDrawVertexArrayElements(0, tile.index_count, null);
    }
    r.rlDisableVertexArray();
    r.rlDisableShader();
    // 20 m rooftop landing pads. The HUD pin remains visible at city scale.
    for (depots) |a| {
        box(a.x, 0, a.z, 20, 23, 20, 0x237d80);
        box(a.x, 23, a.z, 20, 1, 20, 0x60ffe0);
        box(a.x, 24, a.z, 18, 0.2, 18, 0x115453);
        for ([_]f32{ -3, 3 }) |dx| box(a.x + dx, 24.2, a.z, 1.5, 0.2, 10, 0x80ffdc);
        box(a.x, 24.2, a.z, 6, 0.2, 1.5, 0x80ffdc);
    }
}
