const std = @import("std");
const r = @import("ray.zig").r;
const math = @import("bindings");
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
    base_vertex: i32 = 0,
    index_offset: usize = 0,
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
pub const Map = std.meta.DeclEnum(@import("data/sweep_ids.zig"));

const Mesh = struct { directory: []const u8, data: []const u8, half_extent: [2]f32 };
const meshes = blk: {
    var table = std.EnumArray(Map, Mesh).initUndefined();
    for (std.enums.values(Map)) |map| {
        const dir = "data/" ++ @tagName(map) ++ "/";
        table.set(map, if (map == .london)
            .{ .half_extent = .{ 120, 75 }, .directory = @embedFile("data/tiles.bin"), .data = @embedFile("data/london.bin") }
        else
            .{ .half_extent = .{ 90, 55 }, .directory = @embedFile(dir ++ "tiles.bin"), .data = @embedFile(dir ++ "map.bin") });
    }
    break :blk table;
};
const stride = 18;
const max_tiles = blk: {
    var count: usize = 0;
    for (meshes.values) |mesh| {
        if (mesh.directory.len % stride != 0) @compileError("Incomplete tile directory");
        count = @max(count, mesh.directory.len / stride);
    }
    break :blk count;
};
var current: ?Map = null;
var tile_buffer: [max_tiles]Tile = undefined;
var shader: ?r.Shader = null;
var scale_location: i32 = undefined;

const zlib = @import("bindings");
fn readBatch(stream: *zlib.z_stream, bytes: []u8) void {
    stream.next_out = bytes.ptr;
    stream.avail_out = @intCast(bytes.len);
    const rc = zlib.inflate(stream, zlib.Z_NO_FLUSH);
    if ((rc != zlib.Z_OK and rc != zlib.Z_STREAM_END) or stream.avail_out != 0) @panic("Invalid city data");
}

const gl = @import("bindings");
var vao: u32 = 0;
var vbo: u32 = 0;
var ibo: u32 = 0;

fn load(mesh: Mesh, tiles: []Tile) void {
    const directory = mesh.directory;
    const data = mesh.data;
    var stream = std.mem.zeroes(zlib.z_stream);
    stream.next_in = @constCast(data.ptr);
    stream.avail_in = @intCast(data.len);
    if (zlib.inflateInit_(&stream, zlib.ZLIB_VERSION, @sizeOf(zlib.z_stream)) != zlib.Z_OK) @panic("City decompression failed");
    defer _ = zlib.inflateEnd(&stream);
    // Each batch has at most 65,536 vertices addressed by u16 indices.
    const deltas = std.heap.page_allocator.alloc([7]u8, 65536) catch @panic("City deltas");
    defer std.heap.page_allocator.free(deltas);
    shader = r.LoadShaderFromMemory(@embedFile("city.vert"), @embedFile("london.frag"));
    if (shader.?.id == r.rlGetShaderIdDefault()) @panic("Invalid city shader");
    r.SetShaderValue(shader.?, r.GetShaderLocation(shader.?, "mapHalfExtent"), &mesh.half_extent, r.SHADER_UNIFORM_VEC2);
    scale_location = r.rlGetLocationUniform(shader.?.id, "metresPerPixel");
    // Decode directly into a single mapped pair. Each tile retains its own
    // 16-bit index space, based at its first vertex in the shared buffer.
    var vertex_count: usize = 0;
    var element_count: usize = 0;
    for (0..tiles.len) |i| {
        const row = directory[i * stride ..];
        vertex_count += std.mem.readInt(u32, row[0..4], .little);
        element_count += std.mem.readInt(u32, row[4..8], .little);
    }
    vao = r.rlLoadVertexArray();
    if (vao == 0 or !r.rlEnableVertexArray(vao)) @panic("City requires vertex arrays");
    vbo = r.rlLoadVertexBuffer(null, @intCast(vertex_count * 8), false);
    r.rlSetVertexAttribute(0, 4, gl.GL_SHORT, false, 8, 0);
    r.rlEnableVertexAttribute(0);
    ibo = r.rlLoadVertexBufferElement(null, @intCast(element_count * 2), false);
    if (vbo == 0 or ibo == 0) @panic("City buffer allocation failed");
    const vertex_data = gl.glMapBuffer(gl.GL_ARRAY_BUFFER, gl.GL_WRITE_ONLY) orelse @panic("City vertex mapping");
    // Index deltas are read back for the in-place prefix sum.
    const index_data = gl.glMapBuffer(gl.GL_ELEMENT_ARRAY_BUFFER, gl.GL_READ_WRITE) orelse @panic("City index mapping");
    const vertex_buffer: [*][4]i16 = @ptrCast(@alignCast(vertex_data));
    const index_buffer: [*]u16 = @ptrCast(@alignCast(index_data));
    var first_vertex: usize = 0;
    var first_index: usize = 0;
    for (tiles, 0..) |*tile, i| {
        tile.* = .{};
        const row = directory[i * stride ..];
        const count = std.mem.readInt(u32, row[0..4], .little);
        if (count == 0) continue;
        if (count > deltas.len) @panic("City vertex limit exceeded");
        const index_count = std.mem.readInt(u32, row[4..8], .little);
        var bounds: [5]f32 = undefined;
        for (&bounds, 0..) |*f, j| f.* = @as(f32, @floatFromInt(std.mem.readInt(i16, row[8 + j * 2 ..][0..2], .little))) / 100;
        const lo = @Vector(3, f32){ bounds[0], 0, bounds[1] };
        const hi = @Vector(3, f32){ bounds[2], bounds[4], bounds[3] };
        tile.center = (lo + hi) * @as(@Vector(3, f32), @splat(0.5));
        tile.extent = hi - tile.center;
        // Keep the source coordinates in metres. The fourth short selects the
        // palette in london.frag, avoiding a per-vertex CPU colour expansion.
        const vertices = vertex_buffer[first_vertex..][0..count];
        readBatch(&stream, std.mem.sliceAsBytes(deltas[0..count]));
        var previous: @Vector(7, u8) = @splat(0);
        for (vertices, deltas[0..count]) |*vertex, delta| {
            previous +%= delta;
            const bytes: [7]u8 = previous;
            vertex.* = .{ std.mem.readInt(i16, bytes[0..2], .little), std.mem.readInt(i16, bytes[4..6], .little), std.mem.readInt(i16, bytes[2..4], .little), bytes[6] };
        }
        const indices = index_buffer[first_index..][0..index_count];
        readBatch(&stream, std.mem.sliceAsBytes(indices));
        var index: u16 = 0;
        for (indices) |*slot| {
            index +%= std.mem.littleToNative(u16, slot.*);
            std.debug.assert(index < count);
            slot.* = index;
        }
        tile.index_count = @intCast(index_count);
        tile.base_vertex = @intCast(first_vertex);
        tile.index_offset = first_index * @sizeOf(u16);
        first_vertex += count;
        first_index += index_count;
    }
    if (gl.glUnmapBuffer(gl.GL_ARRAY_BUFFER) == 0 or gl.glUnmapBuffer(gl.GL_ELEMENT_ARRAY_BUFFER) == 0) @panic("Invalid city buffers");
    r.rlDisableVertexArray();
    r.rlDisableVertexBuffer();
    stream.next_out = &deltas[0][0];
    stream.avail_out = 1;
    if (zlib.inflate(&stream, zlib.Z_FINISH) != zlib.Z_STREAM_END or stream.avail_out == 0 or stream.avail_in != 0) @panic("Invalid city data length");
}
pub fn deinit() void {
    if (vao != 0) {
        r.rlUnloadVertexArray(vao);
        r.rlUnloadVertexBuffer(vbo);
        r.rlUnloadVertexBuffer(ibo);
        vao = 0;
    }
    if (shader) |sh| r.UnloadShader(sh);
    shader = null;
    current = null;
}
pub fn draw(map: Map, depots: []const @import("sim.zig").Point, view: View, metres_per_pixel: f32) void {
    const mesh = meshes.get(map);
    const tiles = tile_buffer[0 .. mesh.directory.len / stride];
    // Keep one map resident. London scenarios share the same GPU buffers.
    if (map != current) {
        deinit();
        load(mesh, tiles);
        current = map;
    }
    const program = shader.?;
    r.rlEnableShader(program.id);
    r.rlSetUniform(scale_location, &metres_per_pixel, r.RL_SHADER_UNIFORM_FLOAT, 1);
    const mvp = math.MatrixMultiply(r.rlGetMatrixModelview(), r.rlGetMatrixProjection());
    r.rlSetUniformMatrix(program.locs[r.SHADER_LOC_MATRIX_MVP], mvp);
    // Preserve the original tile order for depth ties.
    var counts: [max_tiles]i32 = undefined;
    var offsets: [max_tiles]?*const anyopaque = undefined;
    var bases: [max_tiles]i32 = undefined;
    var n: usize = 0;
    for (tiles) |*tile| {
        if (tile.index_count == 0 or !tile.visible(view)) continue;
        counts[n] = tile.index_count;
        offsets[n] = @ptrFromInt(tile.index_offset);
        bases[n] = tile.base_vertex;
        n += 1;
    }
    _ = r.rlEnableVertexArray(vao);
    if (n != 0) gl.glMultiDrawElementsBaseVertex(gl.GL_TRIANGLES, &counts, gl.GL_UNSIGNED_SHORT, &offsets, @intCast(n), &bases);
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
