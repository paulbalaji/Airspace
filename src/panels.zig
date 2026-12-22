const std = @import("std");
const Panels = @This();

pub const Edge = enum { none, sidebar, charts };
width: i32 = 280,
height: i32 = 97,
hidden: bool = false,
drag: Edge = .none,
offset: i32 = 0,

const controls = 112; // Space below the charts for playback and the timeline.
const min_map_height = 340;
const header = 64;

pub const Layout = struct {
    left: i32,
    divider: i32,
    chart_height: i32,

    pub fn mapHeight(self: Layout) i32 {
        return self.divider - header;
    }

    pub fn edge(self: Layout, w: i32, x: i32, y: i32) Edge {
        if (self.left < w and @abs(x - self.left) < 5) return .sidebar;
        if (x < self.left and @abs(y - self.divider) < 5) return .charts;
        return .none;
    }
};

// Window changes constrain the visible panes without losing the preferred sizes.
pub fn layout(self: Panels, w: i32, h: i32) Layout {
    const height = @min(self.height, @max(75, h - controls - header - min_map_height));
    return .{
        .left = if (self.hidden) w else w - @min(self.width, @max(280, w - 750)),
        .divider = h - height - controls,
        .chart_height = height,
    };
}

pub fn resize(self: *Panels, w: i32, h: i32, x: i32, y: i32, pressed: bool, down: bool) void {
    const current = self.layout(w, h);
    if (pressed) {
        self.drag = current.edge(w, x, y);
        self.offset = if (self.drag == .sidebar) x - current.left else y - current.divider;
    }
    if (!down) self.drag = .none;
    switch (self.drag) {
        .sidebar => self.width = std.math.clamp(w - x + self.offset, 280, @max(280, @min(460, w - 750))),
        .charts => self.height = std.math.clamp(h - y + self.offset - controls, 75, @max(75, @min(300, h - controls - header - min_map_height))),
        .none => {},
    }
}

test "dividers keep the point grabbed and release outside the pane" {
    var panels = Panels{};
    panels.resize(1380, 860, 1097, 120, true, true);
    try std.testing.expectEqual(280, panels.width);
    panels.resize(1380, 860, 997, 400, false, true);
    try std.testing.expectEqual(380, panels.width);
    panels.resize(1380, 860, 10, 10, false, false);
    try std.testing.expectEqual(Edge.none, panels.drag);
    panels.resize(1380, 860, 500, 653, true, true);
    panels.resize(1380, 860, 500, 553, false, true);
    try std.testing.expectEqual(197, panels.height);
    try std.testing.expectEqual(380, panels.width);
}

test "minimum window protects map and controls then restores panel sizes" {
    var panels = Panels{ .width = 460, .height = 300 };
    const small = panels.layout(1050, 730);
    try std.testing.expectEqual(750, small.left);
    try std.testing.expectEqual(340, small.mapHeight());
    panels.hidden = true;
    try std.testing.expectEqual(1050, panels.layout(1050, 730).left);
    panels.hidden = false;
    const wide = panels.layout(1920, 1080);
    try std.testing.expectEqual(1460, wide.left);
    try std.testing.expectEqual(300, wide.chart_height);
}

test "drags stay bounded and leave chart clicks to the plot" {
    var panels = Panels{};
    panels.resize(1380, 860, 1100, 240, true, true);
    panels.resize(1380, 860, -100, 240, false, true);
    try std.testing.expectEqual(460, panels.width);
    panels.resize(1380, 860, 1600, 240, false, true);
    try std.testing.expectEqual(280, panels.width);
    panels.resize(1380, 860, 500, 651, true, true);
    panels.resize(1380, 860, 500, -100, false, true);
    try std.testing.expectEqual(300, panels.height);
    panels.resize(1380, 860, 500, 1000, false, true);
    try std.testing.expectEqual(75, panels.height);
    const box = panels.layout(1380, 860);
    try std.testing.expectEqual(Edge.none, box.edge(1380, 500, box.divider + 5));
}
