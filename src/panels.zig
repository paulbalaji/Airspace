const std = @import("std");
const Panels = @This();

pub const Edge = enum { none, sidebar, charts };
width: i32 = 280,
height: i32 = 97,
hidden: bool = false,
on_left: bool = false,
drag: Edge = .none,
offset: i32 = 0,

const controls = 112; // Space below the charts for playback and the timeline.
const min_map_height = 340;
const header = 64;

pub const Layout = struct {
    map_x: i32,
    map_width: i32,
    sidebar_x: i32,
    sidebar_width: i32,
    split: i32,
    divider: i32,
    chart_height: i32,

    pub fn mapRight(self: Layout) i32 {
        return self.map_x + self.map_width;
    }

    pub fn dockButtonX(self: Layout) i32 {
        return self.sidebar_x + self.sidebar_width - 49;
    }

    pub fn mapHeight(self: Layout) i32 {
        return self.divider - header;
    }

    pub fn edge(self: Layout, x: i32, y: i32) Edge {
        if (self.sidebar_width > 0 and @abs(x - self.split) < 5) return .sidebar;
        if (x >= self.map_x and x < self.mapRight() and @abs(y - self.divider) < 5) return .charts;
        return .none;
    }
};

// Window changes constrain the visible panes without losing the preferred sizes.
pub fn layout(self: Panels, w: i32, h: i32) Layout {
    const height = @min(self.height, @max(75, h - controls - header - min_map_height));
    const width = if (self.hidden) 0 else @min(self.width, @max(280, w - 750));
    const split = if (self.on_left) width else w - width;
    return .{
        .map_x = if (self.on_left) split else 0,
        .map_width = w - width,
        .sidebar_x = if (self.on_left) 0 else split,
        .sidebar_width = width,
        .split = split,
        .divider = h - height - controls,
        .chart_height = height,
    };
}

pub fn resize(self: *Panels, w: i32, h: i32, x: i32, y: i32, pressed: bool, down: bool) void {
    if (pressed) {
        const current = self.layout(w, h);
        self.drag = current.edge(x, y);
        self.offset = if (self.drag == .sidebar) x - current.split else y - current.divider;
    }
    if (!down) self.drag = .none;
    switch (self.drag) {
        .sidebar => {
            const split = x - self.offset;
            self.width = std.math.clamp(if (self.on_left) split else w - split, 280, @max(280, @min(460, w - 750)));
        },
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
    try std.testing.expectEqual(750, small.map_width);
    try std.testing.expectEqual(340, small.mapHeight());
    panels.hidden = true;
    try std.testing.expectEqual(1050, panels.layout(1050, 730).map_width);
    panels.hidden = false;
    const wide = panels.layout(1920, 1080);
    try std.testing.expectEqual(1460, wide.map_width);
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
    try std.testing.expectEqual(Edge.none, box.edge(500, box.divider + 5));
}

test "left docking mirrors resize and keeps the chart divider inside the map" {
    var panels = Panels{ .on_left = true };
    panels.resize(1380, 860, 283, 120, true, true);
    panels.resize(1380, 860, 383, 120, false, true);
    panels.resize(1380, 860, 383, 120, false, false);
    const left = panels.layout(1380, 860);
    try std.testing.expectEqual(380, left.map_x);
    try std.testing.expectEqual(0, left.sidebar_x);
    try std.testing.expectEqual(Edge.none, left.edge(100, left.divider));
    try std.testing.expectEqual(Edge.sidebar, left.edge(380, left.divider));
    try std.testing.expectEqual(Edge.charts, left.edge(1379, left.divider));
    panels.hidden = true;
    const hidden = panels.layout(1380, 860);
    try std.testing.expectEqual(0, hidden.map_x);
    try std.testing.expectEqual(0, hidden.sidebar_width);
    try std.testing.expectEqual(Edge.charts, hidden.edge(2, hidden.divider));
    panels.hidden = false;
    panels.on_left = false;
    const right = panels.layout(1380, 860);
    try std.testing.expectEqual(left.map_width, right.map_width);
    try std.testing.expectEqual(1000, right.sidebar_x);
    try std.testing.expectEqual(Edge.none, right.edge(1200, right.divider));
}
