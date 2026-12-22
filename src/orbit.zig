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
    pending_zoom: f32 = 0,
    focus: [2]f32 = .{ 0, 0 },

    pub fn baseScale(width: f32, height: f32) f32 {
        return @max(58 / width, 37 / height);
    }

    pub fn metroHome(width: f32, height: f32, legend: f32) Orbit {
        const centre = Orbit{ .pivot = .{ 20, 0, 0 }, .yaw = 0.04 };
        // Project the 18 × 11 km ground rectangle onto the tilted camera.
        const b = comptime centre.basis();
        const w = 180 * @abs(b.right[0]) + 110 * @abs(b.right[2]);
        const h = 180 * @abs(b.up[0]) + 110 * @abs(b.up[2]);
        const scale = @max(w / (width - 16), h / (height - legend - 16));
        var home = centre;
        home.zoom = baseScale(width, height) / scale;
        home.pivot = home.ground(0, -legend / 2, scale);
        return home;
    }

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
    // Ease discrete wheel notches in log space. Keep the last pointer anchor
    // until the requested scale settles, then stop invalidating the city.
    pub fn zoomAt(self: *Orbit, wheel: f32, dx: f32, dy: f32, base: f32, dt: f32) void {
        if (wheel != 0) {
            self.focus = .{ dx, dy };
            self.pending_zoom += wheel;
        }
        if (self.pending_zoom == 0) return;
        const remainder = self.pending_zoom * @exp(-24 * dt);
        const next = if (@abs(remainder) < 0.005) 0 else remainder;
        self.scroll(self.pending_zoom - next, self.focus[0], self.focus[1], base);
        self.pending_zoom = if ((self.zoom == 0.23 and next < 0) or (self.zoom == 18 and next > 0)) 0 else next;
    }
    pub fn scroll(self: *Orbit, wheel: f32, dx: f32, dy: f32, base: f32) void {
        const anchor = self.ground(dx, dy, base / self.zoom);
        self.zoom = std.math.clamp(self.zoom * @exp(wheel * 0.09), 0.23, 18);
        self.pivot += anchor - self.ground(dx, dy, base / self.zoom);
    }
};

test "Metro home fits all four ground corners below both legends" {
    for ([_][2]f32{ .{ 750, 340 }, .{ 770, 457 }, .{ 1050, 457 }, .{ 1640, 807 }, .{ 750, 1100 } }) |size| {
        const w, const h = size;
        for ([_]f32{ 75, 117 }) |legend| {
            const o = Orbit.metroHome(w, h, legend);
            const scale = Orbit.baseScale(w, h) / o.zoom;
            const b = o.basis();
            try std.testing.expect(o.zoom >= 0.23 and o.zoom <= 18);
            for ([_]f32{ -70, 110 }) |east| {
                for ([_]f32{ -55, 55 }) |south| {
                    const delta = Vec{ east, 0, south } - o.pivot;
                    const x = w / 2 + @reduce(.Add, delta * b.right) / scale;
                    const y = h / 2 - @reduce(.Add, delta * b.up) / scale;
                    try std.testing.expect(x >= 0 and x <= w and y >= legend and y <= h);
                }
            }
        }
    }
}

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

// Blend over a range of projected scales. Values are world metres per
// logical pixel, independent of the backing texture's supersampling.
pub fn detail(metres_per_pixel: f32, near: f32, far: f32) f32 {
    const t = std.math.clamp((far - metres_per_pixel) / (far - near), 0, 1);
    return t * t * (3 - 2 * t);
}

test "detail fades continuously between street and overview scales" {
    try std.testing.expectEqual(1, detail(0.5, 1, 3));
    try std.testing.expectEqual(0.5, detail(2, 1, 3));
    try std.testing.expectEqual(0, detail(20, 1, 3));
    var last: f32 = 1;
    for (0..401) |i| {
        const amount = detail(@as(f32, @floatFromInt(i)) / 100, 1, 3);
        try std.testing.expect(amount <= last and last - amount < 0.008);
        last = amount;
    }
}

test "a wheel notch settles at the same cursor anchor across frame rates" {
    var direct = Orbit{};
    direct.scroll(4, 225, -68, 0.06);
    for ([_]f32{ 30, 60, 120 }) |fps| {
        var o = Orbit{};
        o.zoomAt(4, 225, -68, 0.06, 1 / fps);
        try std.testing.expect(o.zoom > 1 and o.zoom < direct.zoom);
        for (0..60) |_| o.zoomAt(0, 0, 0, 0.06, 1 / fps);
        try std.testing.expectEqual(0, o.pending_zoom);
        try std.testing.expectApproxEqAbs(direct.zoom, o.zoom, 0.00001);
        inline for (0..3) |i| try std.testing.expectApproxEqAbs(direct.pivot[i], o.pivot[i], 0.0001);
    }
}

test "a wake frame with zero elapsed time keeps scroll away from either limit" {
    for ([_]f32{ 0.23, 18 }, [_]f32{ 1, -1 }) |limit, wheel| {
        var o = Orbit{ .zoom = limit };
        o.zoomAt(-wheel, 0, 0, 0.06, 0);
        try std.testing.expectEqual(0, o.pending_zoom);
        o.zoomAt(wheel, 0, 0, 0.06, 0);
        try std.testing.expectEqual(wheel, o.pending_zoom);
        o.zoomAt(0, 0, 0, 0.06, 1.0 / 60.0);
        try std.testing.expect((o.zoom - limit) * wheel > 0);
    }
}
