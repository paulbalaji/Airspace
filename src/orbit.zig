// Orthographic camera geometry in map units (100 m). Maintain a ground
// pivot at the centre of the map viewport, excluding the HUD.
const std = @import("std");
const Vec = @Vector(3, f32);
const radians = std.math.pi / 180.0;
pub const Orbit = struct {
    pivot: Vec = @splat(0),
    yaw: f32 = 0.28,
    elevation: f32 = 48,
    zoom: f32 = 1,

    pub fn rotate(self: *Orbit, dx: f32, dy: f32) void {
        self.yaw -= dx * 0.006;
        self.elevation = std.math.clamp(self.elevation + dy * 0.25, 6, 90);
    }
    pub fn basis(self: Orbit) struct { right: Vec, up: Vec, back: Vec } {
        const s = @sin(self.yaw);
        const c = @cos(self.yaw);
        const rise = @sin(self.elevation * radians);
        const run = @cos(self.elevation * radians);
        // Explicit up keeps the heading defined even when looking straight down.
        return .{ .right = .{ c, 0, -s }, .up = .{ -s * rise, run, -c * rise }, .back = .{ s * run, rise, c * run } };
    }
    pub fn ground(self: Orbit, dx: f32, dy: f32, scale: f32) Vec {
        const b = self.basis();
        const depth = dy * scale / b.back[1];
        return self.pivot + b.right * @as(Vec, @splat(dx * scale)) + Vec{ -b.right[2] * depth, 0, b.right[0] * depth };
    }
    pub fn scroll(self: *Orbit, wheel: f32, dx: f32, dy: f32, base: f32) void {
        const anchor = self.ground(dx, dy, base / self.zoom);
        self.zoom = std.math.clamp(self.zoom * @exp(wheel * 0.09), 0.23, 18);
        self.pivot += anchor - self.ground(dx, dy, base / self.zoom);
    }
};

test "camera stays orthogonal and cursor zoom preserves the ground point at both limits" {
    var o = Orbit{};
    for ([_]f32{ -1000, 1000 }, [_]f32{ 6, 90 }) |dy, angle| {
        o.rotate(355, dy);
        try std.testing.expectEqual(angle, o.elevation);
        const b = o.basis();
        try std.testing.expectApproxEqAbs(@as(f32, 0), @reduce(.Add, b.up * b.back), 0.00001);
        try std.testing.expectApproxEqAbs(@as(f32, 1), @reduce(.Add, b.up * b.up), 0.00001);
        const before = o.ground(210, -115, 0.06 / o.zoom);
        o.scroll(5, 210, -115, 0.06);
        const after = o.ground(210, -115, 0.06 / o.zoom);
        inline for (0..3) |i| try std.testing.expectApproxEqAbs(before[i], after[i], 0.0001);
        const delta = o.ground(25, 40, 0.06) - o.pivot;
        try std.testing.expectApproxEqAbs(@as(f32, 1.5), @reduce(.Add, delta * b.right), 0.0001);
        try std.testing.expectApproxEqAbs(@as(f32, -2.4), @reduce(.Add, delta * b.up), 0.0001);
    }
}

test "dragging right moves the near side of the map right without tilting" {
    var o = Orbit{ .yaw = 0 };
    o.rotate(40, 0);
    try std.testing.expect(o.basis().right[2] > 0);
    try std.testing.expectEqual(48, o.elevation);
    o.rotate(-40, 0);
    try std.testing.expectEqual(0, o.yaw);
}
