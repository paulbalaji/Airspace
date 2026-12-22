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

const Vec = @Vector(3, f32);
pub const View = struct {
    target: Vec,
    right: Vec,
    up: Vec,
    span: [2]f32,

    pub fn visible(self: View, center: Vec, radius: [2]f32) bool {
        const offset = center - self.target;
        inline for (.{ self.right, self.up }, self.span, radius) |axis, span, padding| {
            if (@abs(@reduce(.Add, offset * axis)) > span * 0.5 + padding) return false;
        }
        return true;
    }
};

// Tile bounds describe actual geometry, including streets and waterways
// that extend beyond the cell containing their centre.
const Tile = struct {
    vao: u32 = 0,
    vertices: u32 = 0,
    indices: u32 = 0,
    index_count: i32 = 0,
    center: Vec = @splat(0),
    extent: Vec = @splat(0),

    fn visible(self: *const Tile, view: View) bool {
        return view.visible(self.center, .{
            @reduce(.Add, self.extent * @abs(view.right)),
            @reduce(.Add, self.extent * @abs(view.up)),
        });
    }
};
const directory = @embedFile("data/tiles.bin");
const stride = 18;
var tiles: [directory.len / stride]Tile = @splat(.{});
var shader: ?r.Shader = null;
var scale_location: i32 = undefined;

const zlib = @cImport(@cInclude("zlib.h"));
fn readBatch(stream: *zlib.z_stream, bytes: []u8) void {
    stream.next_out = bytes.ptr;
    stream.avail_out = @intCast(bytes.len);
    const rc = zlib.inflate(stream, zlib.Z_NO_FLUSH);
    if ((rc != zlib.Z_OK and rc != zlib.Z_STREAM_END) or stream.avail_out != 0) @panic("Invalid London data");
}

fn load() void {
    const data = @embedFile("data/london.bin");
    var stream = std.mem.zeroes(zlib.z_stream);
    stream.next_in = @constCast(data.ptr);
    stream.avail_in = data.len;
    if (zlib.inflateInit_(&stream, zlib.ZLIB_VERSION, @sizeOf(zlib.z_stream)) != zlib.Z_OK) @panic("London decompression failed");
    defer _ = zlib.inflateEnd(&stream);
    // Each batch has at most 65,536 vertices addressed by u16 indices.
    const deltas = std.heap.page_allocator.alloc([7]u8, 65536) catch @panic("London deltas");
    defer std.heap.page_allocator.free(deltas);
    shader = r.LoadShaderFromMemory(@embedFile("city.vert"), @embedFile("london.frag"));
    if (shader.?.id == r.rlGetShaderIdDefault()) @panic("Invalid London shader");
    scale_location = r.rlGetLocationUniform(shader.?.id, "metresPerPixel");
    for (&tiles, 0..) |*tile, i| {
        const row = directory[i * stride ..];
        const count = std.mem.readInt(u32, row[0..4], .little);
        if (count == 0) continue;
        if (count > deltas.len) @panic("London vertex limit exceeded");
        const index_count = std.mem.readInt(u32, row[4..8], .little);
        var bounds: [5]f32 = undefined;
        for (&bounds, 0..) |*f, j| f.* = @as(f32, @floatFromInt(std.mem.readInt(i16, row[8 + j * 2 ..][0..2], .little))) / 100;
        const lo = @Vector(3, f32){ bounds[0], 0, bounds[1] };
        const hi = @Vector(3, f32){ bounds[2], bounds[4], bounds[3] };
        tile.center = (lo + hi) * @as(@Vector(3, f32), @splat(0.5));
        tile.extent = hi - tile.center;
        // Keep the source coordinates in metres. The fourth short selects the
        // palette in london.frag, avoiding a per-vertex CPU colour expansion.
        const vertices = std.heap.page_allocator.alloc([4]i16, count) catch @panic("London vertices");
        defer std.heap.page_allocator.free(vertices);
        readBatch(&stream, std.mem.sliceAsBytes(deltas[0..count]));
        var previous: @Vector(7, u8) = @splat(0);
        for (vertices, deltas[0..count]) |*vertex, delta| {
            previous +%= delta;
            const bytes: [7]u8 = previous;
            vertex.* = .{ std.mem.readInt(i16, bytes[0..2], .little), std.mem.readInt(i16, bytes[4..6], .little), std.mem.readInt(i16, bytes[2..4], .little), bytes[6] };
        }
        const indices = std.heap.page_allocator.alloc(u16, index_count) catch @panic("London indices");
        defer std.heap.page_allocator.free(indices);
        readBatch(&stream, std.mem.sliceAsBytes(indices));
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
    stream.next_out = &deltas[0][0];
    stream.avail_out = 1;
    if (zlib.inflate(&stream, zlib.Z_FINISH) != zlib.Z_STREAM_END or stream.avail_out == 0 or stream.avail_in != 0) @panic("Invalid London data length");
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
pub fn draw(depots: []const @import("sim.zig").Point, view: View, metres_per_pixel: f32) void {
    if (shader == null) load();
    const program = shader.?;
    r.rlEnableShader(program.id);
    r.rlSetUniform(scale_location, &metres_per_pixel, r.RL_SHADER_UNIFORM_FLOAT, 1);
    const mvp = math.MatrixMultiply(@bitCast(r.rlGetMatrixModelview()), @bitCast(r.rlGetMatrixProjection()));
    r.rlSetUniformMatrix(program.locs[r.SHADER_LOC_MATRIX_MVP], @bitCast(mvp));
    for (&tiles) |*tile| {
        if (tile.vao == 0 or !tile.visible(view)) continue;
        _ = r.rlEnableVertexArray(tile.vao);
        r.rlDrawVertexArrayElements(0, tile.index_count, null);
    }
    r.rlDisableVertexArray();
    r.rlDisableShader();
    // 20 m rooftop landing pads. The HUD pin remains visible at city scale.
    for (depots) |a| {
        box(a.x, 0, a.z, 20, 23, 20, 0x72486f);
        box(a.x, 23, a.z, 20, 1, 20, 0xffdf9f);
        box(a.x, 24, a.z, 18, 0.2, 18, 0x322542);
        for ([_]f32{ -3, 3 }) |dx| box(a.x + dx, 24.2, a.z, 1.5, 0.2, 10, 0xffefa8);
        box(a.x, 24.2, a.z, 6, 0.2, 1.5, 0xffefa8);
    }
}
