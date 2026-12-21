const r = @import("ray.zig").r;
const Marker = extern struct { centre: r.Vector2, colour: r.Color };
const stride = @sizeOf(Marker);

pub fn Batch(comptime capacity: usize) type {
    return struct {
        const Self = @This();
        shader: u32,
        projection: i32,
        vao: u32,
        buffer: u32,
        data: [capacity]Marker = undefined,
        len: usize = 0,

        pub fn init() Self {
            const shader = r.rlLoadShaderProgram(@embedFile("markers.vert"), @embedFile("markers.frag"));
            if (shader == 0 or shader == r.rlGetShaderIdDefault()) @panic("Cannot load marker shader");
            const vao = r.rlLoadVertexArray();
            if (!r.rlEnableVertexArray(vao)) @panic("Cannot create marker array");
            const buffer = r.rlLoadVertexBuffer(null, stride * capacity, true);
            r.rlSetVertexAttribute(0, 2, r.RL_FLOAT, false, stride, 0);
            r.rlSetVertexAttribute(1, 4, r.RL_UNSIGNED_BYTE, true, stride, @offsetOf(Marker, "colour"));
            for (0..2) |i| {
                r.rlEnableVertexAttribute(@intCast(i));
                r.rlSetVertexAttributeDivisor(@intCast(i), 1);
            }
            r.rlDisableVertexArray();
            r.rlDisableVertexBuffer();
            return .{ .shader = shader, .projection = r.rlGetLocationUniform(shader, "projection"), .vao = vao, .buffer = buffer };
        }
        pub fn deinit(self: *Self) void {
            r.rlUnloadVertexArray(self.vao);
            r.rlUnloadVertexBuffer(self.buffer);
            r.rlUnloadShaderProgram(self.shader);
        }
        pub fn push(self: *Self, pos: r.Vector2, tint: r.Color) void {
            self.data[self.len] = .{ .centre = pos, .colour = tint };
            self.len += 1;
        }
        pub fn draw(self: *Self) void {
            if (self.len == 0) return;
            r.rlDrawRenderBatchActive();
            r.rlUpdateVertexBuffer(self.buffer, &self.data, @intCast(self.len * stride), 0);
            r.rlEnableShader(self.shader);
            r.rlSetUniformMatrix(self.projection, r.rlGetMatrixProjection());
            _ = r.rlEnableVertexArray(self.vao);
            r.rlDrawVertexArrayInstanced(0, 12, @intCast(self.len));
            r.rlDisableVertexArray();
            r.rlDisableShader();
            self.len = 0;
        }
    };
}
