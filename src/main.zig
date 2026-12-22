const std = @import("std");
const r = @import("ray.zig").r;
const city = @import("city.zig");
const scenario = @import("scenario.zig");
const sim = @import("sim.zig");
const c = city.color;
const v = city.v;
const mint = ui.mint;
const gold = ui.gold;
const avoidance = 0x65faff;
const white = ui.white;
const muted = ui.muted;
const ui = @import("ui.zig");
const label = ui.label;
const number = ui.number;
const rect = ui.rect;
const inside = ui.inside;
const button = ui.button;
const replay = @import("replay.zig");
const History = @import("history_map.zig");
const timeline = @import("timeline.zig");
const charts = @import("charts.zig");
const traffic = @import("traffic.zig");
const V3 = @Vector(3, f32);
const Projection = struct {
    target: V3,
    right: V3,
    up: V3,
    cx: f32,
    cy: f32,
    fn screen(self: Projection, a: sim.Point, h: f32) r.Vector2 {
        const offset = V3{ a.x, h, a.z } - self.target;
        return .{ .x = self.cx + @reduce(.Add, offset * self.right), .y = self.cy - @reduce(.Add, offset * self.up) };
    }
};
fn remaining(d: sim.Drone) f32 {
    var distance: f32 = 0;
    var start = d.pos;
    for (d.route.waypoints[d.route.index..d.route.len]) |turn| {
        distance += start.distance(turn);
        start = turn;
    }
    return distance + start.distance(d.target);
}
// Split a concave cap into horizontal trapezoids. Each band has the
// same edge ordering throughout, including at inward corners.
fn shade(points: []const sim.Point, color: r.Color) void {
    const Edge = struct {
        lo: f32,
        hi: f32,
        fn less(_: void, a: @This(), b: @This()) bool {
            return a.lo + a.hi < b.lo + b.hi;
        }
    };
    var levels: [64]f32 = undefined;
    var edges: [64]Edge = undefined;
    for (points, 0..) |a, i| levels[i] = a.z;
    std.mem.sort(f32, levels[0..points.len], {}, std.sort.asc(f32));
    for (levels[0 .. points.len - 1], levels[1..points.len]) |lo, hi| {
        if (lo == hi) continue;
        var n: usize = 0;
        for (points, 0..) |a, i| {
            const b = points[(i + 1) % points.len];
            if (@min(a.z, b.z) > lo or @max(a.z, b.z) < hi) continue;
            const slope = (b.x - a.x) / (b.z - a.z);
            edges[n] = .{ .lo = a.x + (lo - a.z) * slope, .hi = a.x + (hi - a.z) * slope };
            n += 1;
        }
        std.mem.sort(Edge, edges[0..n], {}, Edge.less);
        for (0..n / 2) |i| {
            const left = edges[2 * i];
            const right = edges[2 * i + 1];
            const a = v(left.lo, 100, lo);
            const b = v(right.hi, 100, hi);
            r.DrawTriangle3D(a, v(right.lo, 100, lo), b, color);
            r.DrawTriangle3D(a, b, v(left.hi, 100, hi), color);
        }
    }
}
const permanent = 0xff527e;
const temporary = 0xff913b;
fn drawZone(points: []const sim.Point, exercise: bool) void {
    const tint = c(if (exercise) temporary else permanent);
    shade(points, r.Fade(tint, if (exercise) 0.38 else 0.23));
    const wall = r.Fade(tint, 0.22);
    for (points, 0..) |a, i| {
        const b = points[(i + 1) % points.len];
        const base = v(a.x, 0, a.z);
        const next_base = v(b.x, 0, b.z);
        const top = v(a.x, 100, a.z);
        const next_top = v(b.x, 100, b.z);
        r.DrawTriangle3D(base, next_base, next_top, wall);
        r.DrawTriangle3D(base, next_top, top, wall);
        r.DrawLine3D(base, next_base, r.Fade(tint, 0.5));
        r.DrawLine3D(top, next_top, tint);
        r.DrawLine3D(base, top, tint);
    }
}

const metro = @import("metro.zig");
fn drawZones(comptime Model: type, closed: bool) void {
    if (!Model.kind.isLondon()) return;
    // Test against the opaque city without letting translucent walls
    // write depth and hide each other. Flush before changing GPU state.
    r.rlDrawRenderBatchActive();
    r.rlDisableDepthMask();
    r.rlDisableBackfaceCulling();
    if (Model.metro) {
        for (@import("restricted.zig").zones) |poly| drawZone(poly, false);
        if (closed) for (metro.events) |poly| drawZone(poly, true);
    } else if (Model.thesis) {
        for (@import("airspace.zig").zones) |polygon| drawZone(polygon, false);
    } else {
        const a = traffic.zone.min;
        const b = traffic.zone.max;
        drawZone(&.{ a, scenario.p(b.x, a.z), b, scenario.p(a.x, b.z) }, false);
    }
    r.rlDrawRenderBatchActive();
    r.rlEnableBackfaceCulling();
    r.rlEnableDepthMask();
}

fn overlapsMap(view: r.Rectangle, p: r.Vector2, radius: f32) bool {
    return p.x >= view.x - radius and p.x <= view.x + view.width + radius and p.y >= view.y - radius and p.y <= view.y + view.height + radius;
}

fn routeSegment(view: r.Rectangle, a: r.Vector2, b: r.Vector2, tint: r.Color) void {
    // Only reject segments outside the same edge. Two offscreen endpoints
    // can still straddle the viewport. Leave a pixel for the 1.6 px stroke.
    if (@max(a.x, b.x) < view.x - 1 or @min(a.x, b.x) > view.x + view.width + 1 or
        @max(a.y, b.y) < view.y - 1 or @min(a.y, b.y) > view.y + view.height + 1) return;
    r.DrawLineEx(a, b, 1.6, r.Fade(tint, 0.76));
}

const Depot = struct {
    const per_page = 5;
    const radius = 12;

    page: usize = 0,
    hovered: ?usize = null,
    bar_left: i32,

    fn rowY(row: usize) i32 {
        return 170 + @as(i32, @intCast(row)) * 25;
    }

    // The thesis keeps the original C2 and C3 controller IDs.
    fn name(comptime Model: type, i: usize) [:0]const u8 {
        return if (Model.thesis) scenario.campus_sites[i] else Model.names[i];
    }

    fn init(comptime Model: type) Depot {
        var width: i32 = 0;
        for (0..Model.hubs) |i| width = @max(width, ui.textWidth(13, name(Model, i)));
        return .{ .bar_left = width + 30 };
    }

    fn atRow(layout: Panels.Layout, page: usize, hubs: usize, x: i32, y: i32) ?usize {
        if (x < layout.sidebar_x + 16 or x >= layout.sidebar_x + layout.sidebar_width - 16) return null;
        const start = page * per_page;
        for (start..@min(start + per_page, hubs)) |i| {
            if (@abs(y - rowY(i - start) - 7) <= 11) return i;
        }
        return null;
    }

    fn atMap(positions: []const r.Vector2, mouse: r.Vector2) ?usize {
        var closest: ?usize = null;
        var best = std.math.inf(f32);
        for (positions, 0..) |pos, i| {
            const dx = pos.x - mouse.x;
            const dy = pos.y - mouse.y;
            if (@abs(dx) > radius or @abs(dy) > radius) continue;
            const distance = dx * dx + dy * dy;
            if (distance <= best) {
                best = distance;
                closest = i;
            }
        }
        return closest;
    }

    fn icon(x: i32, y: i32, size: i32, selected: bool, held: bool) void {
        if (!held) return ui.depotIcon(x, y, size, selected);
        const edge = size + 2;
        ui.tile(x - edge, y - edge, edge * 2, edge * 2, if (selected) gold else ui.base);
        ui.tile(x - size, y - size, size * 2, size * 2, ui.pink);
        const h = @divTrunc(size, 2);
        rect(x - 4, y - h, 3, h * 2, ui.base);
        rect(x + 1, y - h, 3, h * 2, ui.base);
    }

    fn tooltip(viewport: r.Rectangle, pos: r.Vector2, width: i32) struct { x: i32, y: i32 } {
        const x: i32 = @intFromFloat(pos.x);
        const y: i32 = @intFromFloat(pos.y);
        const left: i32 = @intFromFloat(viewport.x);
        const right: i32 = @intFromFloat(viewport.x + viewport.width);
        const top: i32 = @intFromFloat(viewport.y + 88); // Clear the legend and repulsion controls.
        const bottom: i32 = @intFromFloat(viewport.y + viewport.height);
        return .{
            .x = std.math.clamp(x - @divTrunc(width, 2), left + 5, right - width - 5),
            .y = std.math.clamp(if (y - 46 >= top) y - 46 else y + 18, top, bottom - 33),
        };
    }
};

fn flights(markers: anytype, camera: r.Camera3D, s: anytype, routes: bool, view: Orbit, viewport: r.Rectangle, depot: *?usize, editable: bool) void {
    const width = viewport.width;
    const height = viewport.height;
    const metres_per_pixel = camera.fovy * 100 / height;
    const arrows = if (s.drones.len > 500) detail(metres_per_pixel, 1.6, 3.6) else 1;
    const rotors = detail(metres_per_pixel, 0.85, 1.9);
    const scale: V3 = @splat(1 / metres_per_pixel);
    const basis = view.basis();
    const proj = Projection{ .target = V3{ camera.target.x, camera.target.y, camera.target.z } * @as(V3, @splat(100)), .right = basis.right * scale, .up = basis.up * scale, .cx = viewport.x + width / 2, .cy = viewport.y + height / 2 };
    const mouse = r.GetMousePosition();
    const on_map = r.CheckCollisionPointRec(mouse, viewport);
    const Model = @TypeOf(s.*);
    const names = Model.names;
    var hovered: ?usize = null;
    var nearest = std.math.inf(f32);
    for (&s.drones, 0..) |*d, id| {
        if (d.state != .outbound and d.state != .returning) continue;
        const pos = proj.screen(d.pos, d.altitude);
        const visible = overlapsMap(viewport, pos, 30);
        if (!routes and !visible) continue;
        const tint = c(if (d.order.transferred and d.state == .outbound) mint else if (d.state == .outbound) gold else ui.blue);
        if (routes) {
            const dest = proj.screen(d.target, d.altitude);
            var previous = pos;
            for (d.route.waypoints[d.route.index..d.route.len]) |turn| {
                const p = proj.screen(turn, d.altitude);
                routeSegment(viewport, previous, p, tint);
                previous = p;
            }
            routeSegment(viewport, previous, dest, tint);
            if (d.state == .outbound and overlapsMap(viewport, dest, 6)) {
                markers.destinations.push(dest, tint);
            }
        }
        if (!visible) continue;
        const mouse_dx = mouse.x - pos.x;
        const mouse_dy = mouse.y - pos.y;
        if (on_map and @abs(mouse_dx) < 10 and @abs(mouse_dy) < 10) {
            const distance = mouse_dx * mouse_dx + mouse_dy * mouse_dy;
            if (distance <= nearest) {
                hovered = id;
                nearest = distance;
            }
        }
        const phase = (s.elapsed - d.pulse_start) / sim.Drone.pulse_duration;
        if (phase < 1) {
            const pulse = r.Fade(c(avoidance), 1 - phase);
            if (arrows == 0) {
                markers.pulses.push(pos, pulse);
            } else {
                const radius = 5 + 6 * phase + arrows * (11 + 7 * phase);
                r.DrawRing(pos, radius - 1 - 0.75 * arrows, radius, 0, 360, 32, pulse);
            }
        }
        if (arrows < 1) markers.drones.push(pos, r.Fade(tint, 1 - arrows));
        if (arrows == 0) continue;
        const next = proj.screen(d.route.next(d.target), d.altitude);
        const angle = std.math.atan2(next.y - pos.y, next.x - pos.x) * 180 / std.math.pi;
        if (rotors > 0) {
            for ([_]f32{ -1, 1 }) |dx| for ([_]f32{ -1, 1 }) |dy| {
                const rotor = r.Vector2{ .x = pos.x + dx * 9 * rotors, .y = pos.y + dy * 7 * rotors };
                r.DrawLineEx(pos, rotor, 3, r.Fade(c(ui.base), rotors));
                r.DrawCircleV(rotor, 5, r.Fade(c(ui.base), rotors));
                r.DrawRing(rotor, 3, 4.5, 0, 360, 12, r.Fade(tint, rotors));
            };
        }
        r.DrawPoly(pos, 3, 3 + 7 * arrows, angle, r.Fade(c(ui.base), arrows));
        r.DrawPoly(pos, 3, 2 + 5 * arrows, angle, r.Fade(tint, arrows));
    }
    markers.draw();
    var positions: [Model.hubs]r.Vector2 = undefined;
    for (s.depots[0..Model.hubs], &positions) |a, *pos| pos.* = proj.screen(a, 25);
    if (on_map) {
        depot.* = Depot.atMap(&positions, mouse);
        if (editable and r.IsKeyPressed(r.KEY_X)) {
            if (depot.*) |i| s.events.holds.toggle(i);
        }
    }
    for (positions, 0..) |pos, i| {
        if (depot.* == i or !overlapsMap(viewport, pos, Depot.radius)) continue;
        Depot.icon(@intFromFloat(pos.x), @intFromFloat(pos.y), Depot.radius, false, s.events.holds.isSet(i));
    }
    // Draw the selected hub above overlapping icons and suppress the drone tooltip.
    if (depot.*) |i| {
        const pos = positions[i];
        if (!overlapsMap(viewport, pos, Depot.radius)) return;
        Depot.icon(@intFromFloat(pos.x), @intFromFloat(pos.y), Depot.radius, true, s.events.holds.isSet(i));
        var buf: [80]u8 = undefined;
        const text = if (Model.thesis) names[i] else std.fmt.bufPrintSentinel(&buf, "{d:0>2}   {s}", .{ i + 1, names[i] }, 0) catch unreachable;
        var info: [128]u8 = undefined;
        const held = s.events.holds.isSet(i);
        const caption = if (!editable) text else std.fmt.bufPrintSentinel(&info, "{s}   /   {d} queued   /   X  {s}", .{ text, s.queues[i].len, if (held) "Resume" else "Hold" }, 0) catch unreachable;
        const w = ui.textWidth(15, caption) + 22;
        const tip = Depot.tooltip(viewport, pos, w);
        ui.tile(tip.x, tip.y, w, 28, ui.base);
        label(tip.x + 11, tip.y + 6, 15, if (held) ui.pink else gold, caption);
        return;
    }
    if (hovered) |id| {
        const d = s.drones[id];
        const right: i32 = @intFromFloat(viewport.x + width);
        const top: i32 = @intFromFloat(viewport.y);
        const bottom: i32 = @intFromFloat(viewport.y + height);
        const x = @min(r.GetMouseX() + 14, right - 245 - 5);
        const y = std.math.clamp(r.GetMouseY() - 85, top + 5, bottom - 96 - 5);
        ui.tile(x, y, 245, 96, ui.base);
        number(x + 10, y + 8, 17, mint, "D{d:0>2}   {s}", .{ id + 1, names[d.depot] });
        number(x + 10, y + 31, 14, white, "{s}   {d:.0} m left", .{ @tagName(d.state), remaining(d) });
        number(x + 10, y + 51, 14, white, "{d:.0}% power   {d:.0} m altitude", .{ d.battery * 100, d.altitude });
        number(x + 10, y + 71, 14, white, "{d:.2} kg   /   {s}", .{ d.payload, @tagName(d.order.tier) });
    }
}
const Panels = @import("panels.zig");
const Orbit = @import("orbit.zig").Orbit;
const detail = @import("orbit.zig").detail;
fn vec(a: @Vector(3, f32)) r.Vector3 {
    return .{ .x = a[0], .y = a[1], .z = a[2] };
}
fn mapCamera(map: city.Map, view: *Orbit, viewport: r.Rectangle, dragging: bool, dt: f32) r.Camera3D {
    const width = viewport.width;
    const height = viewport.height;
    const base = Orbit.baseScale(width, height);
    if (!dragging and r.CheckCollisionPointRec(r.GetMousePosition(), viewport)) {
        const mouse = r.GetMousePosition();
        const delta = r.GetMouseDelta();
        const wheel = r.GetMouseWheelMove();
        view.zoomAt(wheel, mouse.x - viewport.x - width / 2, mouse.y - viewport.y - height / 2, base, dt);
        const primary = r.IsMouseButtonDown(r.MOUSE_BUTTON_LEFT);
        if (r.IsMouseButtonDown(r.MOUSE_BUTTON_RIGHT) or (primary and r.IsKeyDown(r.KEY_LEFT_SHIFT))) {
            view.rotate(delta.x, delta.y);
        } else if (primary) {
            view.pivot = view.ground(-delta.x, -delta.y, base / view.zoom);
        }
    } else view.pending_zoom = 0;

    // Landmark views share the same local coordinates as the city mesh.
    const views = [_]Orbit{
        .{ .pivot = .{ -6.72, 0.73, 7.40 }, .yaw = 1.15, .elevation = 18, .zoom = 12 },
        .{ .pivot = .{ 16.35, 1.4, 6.22 }, .yaw = 0.62, .elevation = 15, .zoom = 9 },
        .{ .pivot = .{ 20.59, 0.95, -4.98 }, .yaw = 1.18, .elevation = 20, .zoom = 12 },
        .{ .pivot = .{ 8, 0.5, -4.2 }, .yaw = -0.39, .elevation = 25, .zoom = 13 },
        .{ .pivot = .{ 24.04, 0.34, 4.99 }, .yaw = 1.27, .elevation = 17, .zoom = 11 },
        .{ .pivot = .{ -10.11, 0.45, 10.34 }, .yaw = 1.0, .elevation = 17, .zoom = 16 },
        .{ .pivot = .{ 22.27, 0.14, 4.76 }, .yaw = 0.505, .elevation = 26, .zoom = 11.0 },
    };
    if (map == .london) for (views, 0..) |preset, i| if (r.IsKeyPressed(r.KEY_ONE + @as(i32, @intCast(i)))) {
        view.* = preset;
    };
    const scale = base / view.zoom;
    const b = view.basis();
    const V = @Vector(3, f32);
    return .{ .position = vec(view.pivot + b.back * @as(V, @splat(250))), .target = vec(view.pivot), .up = vec(b.up), .fovy = scale * height, .projection = r.CAMERA_ORTHOGRAPHIC };
}

// North is -Z. Project it onto the same screen axes as the aircraft so the
// pointer follows both yaw and tilt, including the straight-down view.
fn compass(view: Orbit, x: i32, y: i32) void {
    const b = view.basis();
    const north = r.Vector2{ .x = -b.right[2], .y = b.up[2] };
    const length = @sqrt(north.x * north.x + north.y * north.y);
    const dx = north.x / length;
    const dy = north.y / length;
    const centre = r.Vector2{ .x = @floatFromInt(x), .y = @floatFromInt(y) };
    r.DrawCircleV(centre, 24, c(ui.base));
    r.DrawRing(centre, 21, 22, 0, 360, 48, c(ui.line));
    const tip = r.Vector2{ .x = centre.x + 21 * dx, .y = centre.y + 21 * dy };
    const foot = r.Vector2{ .x = centre.x + 10 * dx, .y = centre.y + 10 * dy };
    r.DrawTriangle(tip, .{ .x = foot.x + 6 * dy, .y = foot.y - 6 * dx }, .{ .x = foot.x - 6 * dy, .y = foot.y + 6 * dx }, c(ui.pink));
    label(x - 5, y - 7, 13, white, "N");
}

// Display cities alphabetically without changing saved scenario IDs.
const metro_choices = blk: {
    @setEvalBranchQuota(5000);
    var choices: [std.enums.values(city.Map).len]sim.Kind = undefined;
    for (std.enums.values(city.Map), 0..) |map, i| {
        choices[i] = if (map == .london) .metro else @field(sim.Kind, @tagName(map));
    }
    std.mem.sort(sim.Kind, &choices, {}, struct {
        fn less(_: void, a: sim.Kind, b: sim.Kind) bool {
            return std.mem.lessThan(u8, a.label(), b.label());
        }
    }.less);
    break :blk choices;
};

fn scenarioPicker(x: i32, width: i32, selected: sim.Kind) ?sim.Kind {
    label(x, 136, 13, ui.muted, "LONDON   /   ORIGINAL FLEETS");
    const half = @divTrunc(width - 6, 2);
    if (button(x, 160, half, "Thesis   30", selected == .thesis)) return .thesis;
    if (button(x + half + 6, 160, half, "Stress   3,000", selected == .stress)) return .stress;
    label(x, 220, 13, ui.muted, "METRO   /   6,000 DRONES");
    var y: i32 = 244;
    for (metro_choices) |kind| {
        if (button(x, y, width, kind.label(), kind == selected)) return kind;
        y += 40;
    }
    label(x, y + 12, 13, ui.gold, "Switching starts a new run");
    return null;
}

fn sidebar(s: anytype, effects: *bool, layout: Panels.Layout, height: i32, list: *Depot, saved: bool, picking: *bool) ?sim.Kind {
    const left = layout.sidebar_x;
    const width = layout.sidebar_width;
    const Model = @TypeOf(s.*);
    const x = left + 22;
    const inner = width - 44;
    const col = @divTrunc(inner + 7, 3);
    const half = @divTrunc(inner, 2);
    rect(left, 0, width, height, ui.panel);
    rect(left, 0, width, 66, ui.base);
    const dock_x = layout.dockButtonX();
    const hover = inside(dock_x, 16, 34, 34);
    ui.tile(dock_x, 16, 34, 34, if (hover) ui.line else ui.raised);
    r.DrawRectangleLines(dock_x + 7, 25, 20, 16, c(white));
    rect(dock_x + (if (left == 0) @as(i32, 20) else 9), 27, 5, 12, mint);
    for (0..3) |i| {
        const n: i32 = @intCast(i);
        rect(x + n * 5, 21 - n * 3, 3, 5 + n * 3, ui.gold);
    }
    const dispatch = if (Model.metro) "METRO   /   6,000" else "LONDON DISPATCH";
    label(x + 22, 14, 13, ui.gold, if (!hover) dispatch else if (left == 0) "DOCK RIGHT   /   D" else "DOCK LEFT   /   D");
    label(x, 33, 26, ui.white, switch (Model.kind) {
        .thesis => "Small London",
        .stress => "Fleet stress test",
        else => Model.kind.label(),
    });
    if (saved) {
        label(x, 90, 13, ui.blue, "RECORDED RUN   /   READ ONLY");
    } else {
        if (ui.iconButton(x, 80, inner, .next, if (picking.*) "Back to dispatch" else "Change scenario", false)) picking.* = !picking.*;
        if (picking.*) {
            if (scenarioPicker(x, inner, Model.kind)) |kind| {
                picking.* = false;
                if (kind != Model.kind) return kind;
            }
            return null;
        }
    }

    const rows = @import("metrics.zig").samples(s);
    const network = rows[0];
    if (Model.metro) {
        const pages = (Model.hubs + Depot.per_page - 1) / Depot.per_page;
        if (ui.iconButton(x, 127, inner - 111, .next, "Next 5 hubs", false)) list.page = (list.page + 1) % pages;
    } else label(x, 138, 13, ui.muted, "AIRBORNE BY HUB");
    ui.rightNumber(x + inner, 134, 19, ui.mint, "{d:.0}/{d}", .{ network[1], s.drones.len });
    // Preview a map selection without changing the page chosen in the sidebar.
    const depot = list.hovered;
    const start = (if (depot) |i| i / Depot.per_page else list.page) * Depot.per_page;
    const bar_left = list.bar_left;
    for (start..@min(start + Depot.per_page, Model.hubs)) |i| {
        const y = Depot.rowY(i - start);
        const held = s.events.holds.isSet(i);
        if (depot == i) {
            ui.tile(x - 6, y - 4, inner + 12, 23, ui.raised);
            if (Model.thesis) label(x, y, 13, gold, scenario.campus_codes[i]) else ui.rightNumber(x + 16, y, 13, gold, "{d:0>2}", .{i + 1});
        } else Depot.icon(x + 8, y + 7, 8, false, held);
        label(x + 22, y, 13, if (held) ui.pink else if (depot == i) gold else ui.white, Depot.name(Model, i));
        if (held) {
            ui.rightNumber(x + inner, y, 13, ui.pink, "Q {d}   /   Resume", .{s.queues[i].len});
            continue;
        }
        const airborne: i32 = @intFromFloat(rows[i + 1][1]);
        const capacity: i32 = @intCast(Model.fleetAt(i));
        const bar = inner - bar_left - 40;
        rect(x + bar_left, y + 4, bar, 7, ui.line);
        rect(x + bar_left, y + 4, @divTrunc(airborne * bar, capacity), 7, ui.mint);
        for (1..10) |j| rect(x + bar_left - 1 + @divTrunc(@as(i32, @intCast(j)) * bar, 10), y + 4, 1, 7, ui.panel);
        ui.rightNumber(x + inner, y - 1, 15, ui.white, "{d}", .{airborne});
    }
    if (Model.thesis) {
        if (!saved and button(x, 224, inner, if (s.sharing) "Share overflow   /   On" else "Share overflow   /   Off", s.sharing)) s.sharing = !s.sharing;
        number(x, 270, 14, ui.muted, "{d} transferred   /   {d} delivered", .{ s.transfers, s.transferred_deliveries });
    }

    rect(left, 299, width, 55, ui.base);
    rect(x + half - 2, 309, 1, 35, ui.line);
    label(x, 307, 12, ui.muted, "DROPPED");
    label(x + half + 16, 307, 12, ui.muted, "MEAN WAIT");
    number(x, 324, 20, if (s.dropped == 0) ui.white else ui.pink, "{d}", .{s.dropped});
    number(x + half + 16, 324, 20, ui.gold, "{d:.1} s", .{network[7]});

    rect(left, height - 57, width, 57, ui.base);
    for ([_][:0]const u8{ "R", "H" }, 0..) |key, i| {
        const a = x + @as(i32, @intCast(i)) * (half + 4);
        rect(a, height - 40, 23, 23, ui.raised);
        label(a + 7, height - 35, 13, ui.white, key);
        label(a + 31, height - 36, 14, ui.muted, if (i == 1) "Recenter" else if (saved) "Rewind" else "Restart");
    }
    if (!Model.thesis) {
        var charging: usize = 0;
        for (&s.docks) |*dock| charging += dock.busy;
        if (button(x + inner - 99, if (saved) 525 else 593, 99, "Weather FX", effects.*)) effects.* = !effects.*;
        number(x, if (saved) 567 else 638, 14, ui.muted, "{d} charging    /    {d} waiting", .{ charging, s.waiting() });
        if (s.range_drops > 0 or s.grounded > 0)
            number(x, if (saved) 583 else 655, 12, ui.pink, "{d} range drops   /   {d} grounded", .{ s.range_drops, s.grounded });
    }
    if (saved) {
        label(x, 373, 13, ui.muted, "NETWORK TOTALS");
        number(x, 395, 24, ui.mint, "{d} delivered", .{s.delivered});
        number(x, 427, 15, ui.white, "{d} queued   /   {d} orders", .{ s.queued, s.requested });
        rect(x, 459, inner, 1, ui.line);
        label(x, 474, 13, ui.muted, "RECORDED SETTINGS");
        number(x, 496, 16, ui.white, "{s}   /   {d:.2} orders per min", .{ sim.labels[@backingInt(s.policy)], s.rate });
        if (Model.thesis) {
            label(x, 534, 15, ui.white, if (s.sharing) "Share overflow on" else "Share overflow off");
        } else number(x, 534, 15, ui.white, "Wind   /   {s}", .{@tagName(s.weather)});
        return null;
    }

    label(x, 369, 13, ui.muted, "DISPATCH POLICY");
    for (sim.labels, 0..) |name, i| {
        if (button(x + @as(i32, @intCast(i % 3)) * col, 391 + @as(i32, @intCast(i / 3)) * 40, col - 7, name, @backingInt(s.policy) == i)) s.policy = @fromBackingInt(@intCast(i));
    }
    label(x, 475, 15, ui.blue, switch (s.policy) {
        .fcfs => "First come, first served",
        .sjf => "Shortest job first",
        .llv => "Least lost value",
        .split => "Split fleet / LLV + SJF",
        .rate => "Value per flight second",
        .hrrn => "Highest response ratio next",
    });
    rect(x, 503, inner, 1, ui.line);
    label(x, 516, 13, ui.muted, "ORDERS PER MINUTE");
    const step: f32 = if (Model.thesis) 60.0 / 11.0 else 500;
    if (button(x, 539, 40, "-", false)) s.rate = @max(0, s.rate - step);
    if (button(x + inner - 40, 539, 40, "+", false)) s.rate = @min(step * 15, s.rate + step);
    var buf: [24]u8 = undefined;
    const rate = std.fmt.bufPrintSentinel(&buf, "{d:.2}", .{s.rate}, 0) catch unreachable;
    label(x + @divTrunc(inner - ui.textWidth(24, rate), 2), 544, 24, ui.white, rate);
    if (Model.thesis) {
        label(x, 604, 13, ui.muted, "BASELINE   /   15 PER HUB");
        label(x, 628, 15, ui.white, "10 m/s    /    40 orders per queue");
    } else {
        if (button(x, 593, inner - 106, if (s.events.front != null) "Front east" else switch (s.weather) {
            .calm => "Wind   /   Calm",
            .breeze => "Breeze  3 m/s",
            .storm => "Storm  7 m/s",
        }, false)) {
            s.events.front = null;
            s.events.squall = null;
            s.weather = switch (s.weather) {
                .calm => .breeze,
                .breeze => .storm,
                .storm => .calm,
            };
        }
    }
    return null;
}

pub fn main(init: std.process.Init) !void {
    var args = init.minimal.args.iterate();
    _ = args.skip();
    const source: ?replay.Source = if (args.next()) |flag| blk: {
        if (!std.mem.eql(u8, flag, "--replay")) return error.UnexpectedArgument;
        const path = args.next() orelse return error.MissingReplayPath;
        if (args.next() != null) return error.UnexpectedArgument;
        break :blk try replay.Source.open(init.io, .cwd(), path);
    } else null;
    defer if (source) |file| file.close();
    r.SetConfigFlags(r.FLAG_MSAA_4X_HINT | r.FLAG_WINDOW_RESIZABLE);
    r.InitWindow(1380, 860, "Airspace | Drone delivery simulator");
    if (!r.IsWindowReady()) return error.WindowUnavailable;
    defer r.CloseWindow();
    defer city.deinit();
    r.SetWindowMinSize(1050, 730);
    r.SetTargetFPS(60);
    ui.init();
    charts.init();
    var selected: sim.Kind = if (source) |file| file.kind else .thesis;
    var panels = Panels{};
    var effects = true;
    while (true) {
        var session = std.heap.ArenaAllocator.init(std.heap.page_allocator);
        defer session.deinit();
        selected = (switch (selected) {
            inline else => |kind| try viewer(kind.model(), source, session.allocator(), &effects, &panels),
        }) orelse break;
    }
}
fn viewer(comptime Model: type, source: ?replay.Source, arena: std.mem.Allocator, effects: *bool, panels: *Panels) !?sim.Kind {
    const map: city.Map = comptime if (Model.kind.isLondon()) .london else @field(city.Map, @tagName(Model.kind));
    const playback = if (source) |file| try replay.Playback(Model).init(file, arena, .keep) else null;
    const saved = playback != null;
    const shader = r.LoadShaderFromMemory(@embedFile("london.vert"), @embedFile("zones.frag"));
    defer r.UnloadShader(shader);
    var layer: r.RenderTexture2D = std.mem.zeroes(r.RenderTexture2D);
    defer if (layer.id != 0) r.UnloadRenderTexture(layer);
    const Key = struct { window: ?usize, heat: History.Layer, cam: r.Camera3D, metres_per_pixel: f32, hidden: bool, closed: bool, river: f32 };
    var last: ?Key = null;
    var depots = Depot.init(Model);
    var picking = false;
    const T = timeline.Timeline(Model);
    const end = if (source) |file| file.end else T.end;
    const seconds = end / timeline.ticks_per_second;
    // Release the timeline and both clocks when switching cities.
    const t = try arena.create(T);
    const live = try arena.create(Model);
    var markers = @import("markers.zig").Batch(live.drones.len).init();
    defer markers.deinit();
    live.* = Model.start();
    if (playback) |run| {
        t.state = live.*;
        try run.restore(t, 0);
    } else {
        t.reset(timeline.Settings.read(live));
        t.seek(if (Model.thesis) 4800 else 600);
    }
    charts.beginSession();
    var simulated = true;
    var realtime_repulsion = true;
    var dragging = false;
    var target = t.position();
    var manual: ?Orbit = null;
    var paused = saved;
    var other_paused = false;
    var routes = Model.thesis;
    var speed: usize = 1;
    var acc: f32 = 0;
    var cursor: Panels.Edge = .none;
    defer if (cursor != .none) r.SetMouseCursor(r.MOUSE_CURSOR_DEFAULT);
    var graphs = false;
    var hide_overlays = false;
    var weather_seconds: f64 = 0;
    var history: History = .{};
    defer history.deinit();
    var heat: History.Layer = .off;
    const speeds = [_]f32{ 1, 5, 20, 60 };
    var previous_frame = r.GetTime();
    while (!r.WindowShouldClose()) {
        const now = r.GetTime();
        const dt: f32 = @floatCast(now - previous_frame);
        previous_frame = now;
        const w = r.GetScreenWidth();
        const h = r.GetScreenHeight();
        if (r.IsKeyPressed(r.KEY_G)) {
            graphs = !graphs;
            panels.drag = .none;
        }
        const mouse = r.GetMouseX();
        const mouse_y = r.GetMouseY();
        var click = r.IsMouseButtonPressed(0);
        if (!graphs and !dragging) {
            const previous = panels.layout(w, h);
            if (r.IsKeyPressed(r.KEY_BACKSPACE)) {
                panels.* = .{};
            } else if (r.IsKeyPressed(r.KEY_D) or (!panels.hidden and click and inside(previous.dockButtonX(), 16, 34, 34))) {
                panels.on_left = !panels.on_left;
                panels.drag = .none;
                // The clock buttons can move under the pointer on the same frame.
                click = false;
            } else if (r.IsKeyPressed(r.KEY_TAB) or (click and inside(previous.mapRight() - 42, 16, 32, 34))) {
                panels.hidden = !panels.hidden;
                panels.drag = .none;
            } else panels.resize(w, h, mouse, mouse_y, click, r.IsMouseButtonDown(0));
        }
        const layout = panels.layout(w, h);
        const x = layout.map_x;
        const right = layout.mapRight();
        const edge = if (graphs or dragging) Panels.Edge.none else if (panels.drag != .none) panels.drag else layout.edge(mouse, mouse_y);
        if (edge != cursor) {
            cursor = edge;
            r.SetMouseCursor(switch (edge) {
                .none => r.MOUSE_CURSOR_DEFAULT,
                .sidebar => r.MOUSE_CURSOR_RESIZE_EW,
                .charts => r.MOUSE_CURSOR_RESIZE_NS,
            });
        }
        const track_start = x + 98;
        const track_end = right - 100;
        const track_y = h - 85;
        if (!saved and !graphs and (r.IsKeyPressed(r.KEY_T) or (click and (inside(x + 208, 16, 99, 34) or inside(x + 310, 16, 109, 34))))) {
            const selected = if (r.IsKeyPressed(r.KEY_T)) !simulated else mouse >= x + 310;
            if (selected != simulated) {
                simulated = selected;
                charts.switchClock(simulated);
                std.mem.swap(bool, &paused, &other_paused);
                dragging = false;
                acc = 0;
            }
        }
        const s = if (simulated) &t.state else live;
        if (r.IsKeyPressed(r.KEY_SPACE)) paused = !paused;
        if (!Model.thesis and r.IsKeyPressed(r.KEY_W)) effects.* = !effects.*;
        if (r.IsKeyPressed(r.KEY_M)) hide_overlays = !hide_overlays;
        if (saved and !graphs and r.IsKeyPressed(r.KEY_B)) {
            heat = heat.next();
            paused = true;
            hide_overlays = false;
        }
        if (!paused) heat = .off;
        if (r.IsKeyPressed(r.KEY_L)) routes = !routes;
        const repulsion_x = x + @as(i32, if (Model.kind == .metro) 326 else if (map != .london) 261 else 18);
        const repulsion_width: i32 = if (Model.thesis) 268 else 177;
        const front_x = repulsion_x + repulsion_width + 7;
        const storm_x = front_x + 91;
        const hover_front = !Model.thesis and !saved and !graphs and !hide_overlays and inside(front_x, 112, 84, 28);
        const hover_storm = !Model.thesis and !saved and !graphs and !hide_overlays and inside(storm_x, 112, 84, 28);
        const hover_repulsion = !saved and !graphs and !hide_overlays and inside(repulsion_x, 112, repulsion_width, 28);
        const toggle = !saved and !graphs and (r.IsKeyPressed(r.KEY_P) or (hover_repulsion and click));
        const repulsion = (if (simulated) t.repulsion else realtime_repulsion) != toggle;
        const restart = toggle or r.IsKeyPressed(r.KEY_R);
        if (restart) {
            const settings = timeline.Settings.restart(s);
            charts.reset();
            if (simulated) {
                if (!saved) t.resetWithRepulsion(settings, repulsion);
                target = 0;
            } else {
                live.* = Model.start();
                settings.apply(live);
                realtime_repulsion = repulsion;
            }
            acc = 0;
        }
        if (simulated and !graphs and !restart) {
            if (click and inside(track_start - 8, track_y - 16, track_end - track_start + 16, 32)) dragging = true;
            if (dragging) {
                const fraction = @as(f32, @floatFromInt(std.math.clamp(mouse, track_start, track_end) - track_start)) / @as(f32, @floatFromInt(track_end - track_start));
                target = @intFromFloat(@round(fraction * @as(f32, @floatFromInt(end))));
                paused = true;
                acc = 0;
                if (!r.IsMouseButtonDown(0)) dragging = false;
            }
            if (r.IsKeyPressed(r.KEY_LEFT) or r.IsKeyPressed(r.KEY_RIGHT)) {
                const delta: usize = if (r.IsKeyDown(r.KEY_LEFT_SHIFT)) 1 else 40;
                target = if (r.IsKeyPressed(r.KEY_LEFT)) target -| delta else @min(end, target + delta);
                paused = true;
                acc = 0;
            }
        } else dragging = false;
        if (!restart and !paused and (!simulated or target == t.position())) acc += dt * (if (simulated) speeds[speed] else 1);
        if (simulated) {
            if (!paused and t.position() == end and target == end) {
                target = 0;
                acc = 0;
            }
            const steps: usize = @intFromFloat(acc * 4);
            acc -= @as(f32, @floatFromInt(steps)) * 0.25;
            target = @min(end, target + steps);
            // Bound work per frame for a cold seek through a large fleet.
            if (playback) |run| {
                try run.seek(t, target);
            } else {
                t.seekBounded(target, if (Model.thesis) 4800 else 160);
            }
            charts.follow(t.position(), if (playback) |run| run.samples else &t.samples);
            if (t.position() == end) paused = true;
        } else {
            charts.record(s);
            while (acc >= 0.25) : (acc -= 0.25) {
                s.stepWithRepulsion(0.25, realtime_repulsion);
                charts.record(s);
            }
        }
        r.BeginDrawing();
        var wait = false;
        defer {
            if (wait) r.EnableEventWaiting();
            r.EndDrawing();
            if (wait) {
                r.DisableEventWaiting();
                // Time spent waiting for input belongs to the paused frame.
                previous_frame = r.GetTime();
            }
        }
        r.ClearBackground(c(0x15152b));
        if (graphs) {
            graphs = charts.draw(s, w, h, saved);
            continue;
        }
        if (r.IsKeyPressed(r.KEY_H)) manual = null;
        const closed = Model.kind == .metro and metro.active(s.elapsed, 0);
        // Keep one pixel under each horizontal HUD edge to preserve framing.
        const map_height = layout.mapHeight();
        const viewport = r.Rectangle{ .x = @floatFromInt(x), .y = 65, .width = @floatFromInt(layout.map_width), .height = @floatFromInt(map_height) };
        // Follow layout changes until the user moves the camera.
        const initial: Orbit = manual orelse if (Model.metro)
            Orbit.metroHome(viewport.width, viewport.height, if (heat == .off) 75 else 117)
        else
            .{};
        var view = initial;
        const cam = mapCamera(map, &view, viewport, dragging or panels.drag != .none or hover_repulsion or hover_storm or hover_front, dt);
        if (!std.meta.eql(view, initial)) manual = view;
        // Use the spare real-time model for replay heatmaps. Checkpoint
        // restores share playback's decoder after the frame's seek completes.
        const ready = heat != .off and !dragging and target == t.position() and
            try history.update(s, live, target, playback.?, arena);
        // Cache only the depth-tested scene. Aircraft and UI stay live.
        const factor: i32 = if (w <= 1600 and h <= 1000) 2 else 1;
        if (layer.texture.width != layout.map_width * factor or layer.texture.height != map_height * factor) {
            if (layer.id != 0) r.UnloadRenderTexture(layer);
            layer = r.LoadRenderTexture(layout.map_width * factor, map_height * factor);
            r.SetTextureFilter(layer.texture, r.TEXTURE_FILTER_BILINEAR);
            last = null;
        }
        // Only invalidate the city cache for movement at river detail scale.
        // The boats run within 11 map units of Tower Bridge.
        const basis = view.basis();
        const scene = city.View{
            .target = view.pivot,
            .right = basis.right,
            .up = basis.up,
            .span = .{ cam.fovy * viewport.width / viewport.height, cam.fovy },
        };
        const river = map == .london and cam.fovy < 13 and scene.visible(.{ 24.04, 0.03, 4.99 }, .{ 11, 11 });
        const key = Key{ .metres_per_pixel = cam.fovy * 100 / viewport.height, .heat = heat, .window = if (ready) target else null, .cam = cam, .hidden = hide_overlays, .closed = closed, .river = if (river) s.elapsed else 0 };
        if (last == null or !std.meta.eql(last.?, key)) {
            r.BeginTextureMode(layer);
            r.ClearBackground(c(0x15152b));
            r.BeginMode3D(cam);
            city.draw(map, s.depots[0..Model.hubs], scene, key.metres_per_pixel);
            if (map == .london) {
                if (river) @import("thames.zig").draw(scene, s.elapsed) else @import("landmarks.zig").draw(scene, 0);
            }
            if (!hide_overlays) {
                r.BeginShaderMode(shader);
                if (heat == .off) drawZones(Model, closed) else if (ready) history.draw(heat);
                r.EndShaderMode();
            }
            r.EndMode3D();
            r.EndTextureMode();
            last = key;
        }
        r.DrawTexturePro(layer.texture, .{ .width = @floatFromInt(layer.texture.width), .height = @floatFromInt(-layer.texture.height) }, viewport, .{}, 0, c(0xffffff));
        const editable = !saved and !picking and !dragging and panels.drag == .none and (!simulated or t.position() == target);
        if (!Model.thesis and editable and (r.IsKeyPressed(r.KEY_F) or (hover_front and click)))
            s.events.toggleFront(&s.weather, s.elapsed, Model.metro)
        else if (!Model.thesis and editable and (r.IsKeyPressed(r.KEY_S) or (hover_storm and click)))
            s.events.toggleStorm(&s.weather, s.elapsed);
        if (!Model.thesis and effects.* and heat == .off) {
            // Keep rain smooth at 4 Hz and readable even at 60x.
            if (!paused) weather_seconds += dt;
            const weather = @import("weather.zig");
            if (s.events.front) |front|
                weather.drawFront(view, viewport, front, s.elapsed, weather_seconds)
            else
                weather.draw(view, viewport, s.weather, weather_seconds);
        }
        depots.hovered = if (picking) null else Depot.atRow(layout, depots.page, Model.hubs, mouse, mouse_y);
        if (editable and (click or r.IsKeyPressed(r.KEY_X))) {
            if (depots.hovered) |i| s.events.holds.toggle(i);
        }
        if (!hide_overlays and heat == .off) flights(&markers, cam, s, routes, view, viewport, &depots.hovered, editable);
        rect(x, 0, layout.map_width, 66, ui.base);
        r.DrawRectangleGradientH(x, 63, layout.map_width, 3, c(ui.pink), c(gold));
        r.DrawCircle(x + 36, 32, 18, c(ui.pink));
        for (0..4) |i| rect(x + 17, 32 + @as(i32, @intCast(i)) * 5, 38, 2, ui.base);
        r.DrawPoly(.{ .x = @floatFromInt(x + 36), .y = 31 }, 3, 11, -90, c(white));
        label(x + 64, 19, 24, white, "AIRSPACE");
        if (saved) {
            label(x + 210, 24, 16, mint, "SAVED REPLAY");
        } else {
            _ = button(x + 208, 16, 99, "Real time", !simulated);
            _ = button(x + 310, 16, 109, "Simulated", simulated);
        }
        if (simulated and paused and layout.map_width >= 860) number(x + 440, 24, 16, muted, "Tick {d}   /   {d} ms", .{ t.position(), (t.position() % 4) * 250 });
        const sec: u32 = @intFromFloat(s.elapsed);
        r.DrawCircle(right - 235, 33, 4, c(if (paused) gold else mint));
        label(right - 223, 25, 15, if (paused) gold else mint, if (simulated and t.position() != target) "SEEKING" else if (paused) "PAUSED" else if (simulated) "PLAY" else "LIVE");
        ui.rightNumber(right - 60, 21, 24, white, "{d:0>2}:{d:0>2}:{d:0>2}", .{ sec / 3600, sec / 60 % 60, sec % 60 });
        ui.tile(right - 42, 16, 32, 34, if (inside(right - 42, 16, 32, 34)) ui.line else ui.raised);
        ui.chevron(right - 26, 33, panels.hidden != panels.on_left);
        rect(x, layout.divider, layout.map_width, h - layout.divider, ui.base);
        if (charts.strip(x, layout.map_width, layout.divider + 5, layout.chart_height)) graphs = true;
        if (simulated) {
            const width = track_end - track_start;
            const progress = @as(i32, @intCast(t.position() * @as(usize, @intCast(width)) / end));
            const knob = track_start + @as(i32, @intCast(target * @as(usize, @intCast(width)) / end));
            rect(track_start, track_y - 2, width, 4, ui.line);
            if (Model.kind == .metro) for (metro.windows) |window| {
                const duration: f32 = @floatFromInt(seconds);
                if (window.start >= duration) continue;
                const scale = @as(f32, @floatFromInt(width)) / duration;
                const window_width: i32 = @intFromFloat((@min(window.end, duration) - window.start) * scale);
                rect(track_start + @as(i32, @intFromFloat(window.start * scale)), track_y - 10, @max(1, window_width), 3, temporary);
            };
            r.DrawRectangleGradientH(track_start, track_y - 2, progress, 4, c(ui.pink), c(mint));
            for (0..13) |i| rect(track_start + @divTrunc(width * @as(i32, @intCast(i)), 12), track_y - 5, 1, 10, muted);
            r.DrawCircle(knob, track_y, 9, c(ui.base));
            r.DrawCircle(knob, track_y, 6, c(if (dragging) gold else mint));
            const seek = target / 4;
            number(x + 16, track_y - 8, 15, if (dragging) gold else mint, "{d:0>2}:{d:0>2}:{d:0>2}", .{ seek / 3600, seek / 60 % 60, seek % 60 });
            ui.rightNumber(right - 16, track_y - 8, 15, muted, "{d:0>2}:{d:0>2}:00", .{ seconds / 3600, seconds / 60 % 60 });
        } else label(x + 18, track_y - 8, 15, muted, "Real time   /   1x   /   Switch to Simulated to scrub through a separate run.");
        if (ui.iconButton(x + 17, h - 50, 78, if (paused) .play else .pause, if (paused) "Play" else "Pause", false)) paused = !paused;
        if (simulated) for ([_][:0]const u8{ "1x", "5x", "20x", "60x" }, 0..) |name, i| {
            if (button(x + 106 + @as(i32, @intCast(i)) * 55, h - 50, 51, name, speed == i)) speed = i;
        };
        if (heat == .off) {
            if (ui.iconButton(x + (if (simulated) @as(i32, 337) else 106), h - 50, 86, .route, "Routes", routes)) routes = !routes;
        } else if (button(x + 337, h - 50, 80, "Exit map", false)) heat = .off;
        if (ui.iconButton(x + (if (simulated) @as(i32, 433) else 201), h - 50, 107, .chart, "Charts   G", false)) graphs = true;
        label(right - 203, h - 42, 14, muted, "(c) OpenStreetMap contributors");
        if (hide_overlays) {
            label(x + 22, 87, 15, white, if (map == .london) "M   Show flights     /     1 to 7   Landmarks" else "M   Show flights");
        } else if (heat != .off) {
            history.legend(x, heat, ready, target, end);
            if (ready) history.inspect(heat, view, viewport, cam.fovy, s.depots[0..Model.hubs], &Model.names);
        } else {
            compass(view, right - 43, 108);
            const avoiding_offset: i32 = if (map == .london) 364 else 254;
            ui.tile(x + 18, 75, if (s.transfers > 0) 618 else avoiding_offset + 159, 33, ui.base);
            r.DrawPoly(.{ .x = @floatFromInt(x + 36), .y = 91 }, 3, 7, -30, c(gold));
            r.DrawPoly(.{ .x = @floatFromInt(x + 146), .y = 91 }, 3, 7, 150, c(ui.blue));
            r.DrawRing(.{ .x = @floatFromInt(x + avoiding_offset), .y = 91 }, 4, 6, 0, 360, 16, c(avoidance));
            label(x + 49, 84, 15, white, "Outbound");
            label(x + 159, 84, 15, white, "Returning");
            if (map == .london) {
                r.DrawPoly(.{ .x = @floatFromInt(x + 254), .y = 91 }, 4, 7, 45, c(permanent));
                label(x + 267, 84, 15, white, "No fly zone");
            } else {
                ui.tile(x + 18, 112, 236, 28, ui.base);
                label(x + 30, 118, 14, muted, "No flight restrictions modeled");
            }
            if (Model.kind == .metro) {
                ui.tile(x + 18, 112, 301, 28, ui.base);
                label(x + 30, 118, 14, if (closed) gold else muted, if (closed) "Exercise   /   2 temporary NFZs active" else if (s.elapsed < 120) "Next closure   /   02:00 to 05:00" else if (s.elapsed < 540) "Next closure   /   09:00 to 12:00" else "Exercise complete");
            }
            if (!saved) {
                ui.tile(repulsion_x, 112, repulsion_width, 28, if (hover_repulsion) ui.line else ui.raised);
                label(repulsion_x + 12, 118, 14, if (repulsion) mint else gold, if (repulsion) "P   Repulsion on" else "P   Repulsion off");
                label(repulsion_x + 125, 118, 14, muted, if (Model.thesis) "Restarts run" else "Reset");
                if (!Model.thesis) {
                    ui.tile(front_x, 112, 84, 28, if (hover_front) ui.line else ui.raised);
                    if (s.events.front) |front| {
                        const left: u32 = @intFromFloat(@ceil(front.end() - s.elapsed));
                        number(front_x + 11, 118, 14, gold, "F   {d}:{d:0>2}", .{ left / 60, left % 60 });
                    } else label(front_x + 11, 118, 14, mint, "F   Front");
                    ui.tile(storm_x, 112, 84, 28, if (hover_storm) ui.line else ui.raised);
                    if (s.events.squall) |event| {
                        const left: u32 = @intFromFloat(@ceil(event.end - s.elapsed));
                        number(storm_x + 11, 118, 14, gold, "S   {d}:{d:0>2}", .{ left / 60, left % 60 });
                    } else label(storm_x + 11, 118, 14, mint, "S   Squall");
                }
            }
            label(x + avoiding_offset + 12, 84, 15, white, if (repulsion) "Avoiding" else "Altitude");
            ui.depotIcon(x + avoiding_offset + 93, 91, 8, false);
            label(x + avoiding_offset + 107, 84, 15, white, "Depot");
            if (s.transfers > 0) label(x + 550, 84, 15, mint, "Shared");
        }
        if (!panels.hidden) {
            if (sidebar(s, effects, layout, h, &depots, saved, &picking)) |choice| return choice;
            if (saved and History.controls(layout.sidebar_x + 22, layout.sidebar_width - 44, &heat)) {
                paused = true;
                hide_overlays = false;
            }
            rect(layout.split, 0, 1, h, ui.line);
            rect(layout.split - 1, @divTrunc(h, 2) - 24, 3, 48, if (edge == .sidebar) mint else ui.muted);
        }
        rect(x + @divTrunc(layout.map_width, 2) - 24, layout.divider, 48, 3, if (edge == .charts) mint else ui.muted);
        if (!saved and simulated) t.edited();
        if (@import("builtin").is_test) try @import("viewer_test.zig").check(
            layout,
            view,
            t,
            simulated,
            repulsion,
            graphs,
            depots.hovered,
            layer.texture,
            ready and history.peak.airborne > 0,
        );
        // Buttons edit state after the map draws. Present the next frame before
        // sleeping, and let camera easing, replay seeks and heatmaps finish.
        wait = paused and !graphs and !dragging and !click and
            !r.IsMouseButtonDown(0) and !r.IsMouseButtonDown(1) and
            view.pending_zoom == 0 and (!simulated or t.position() == target) and
            (heat == .off or ready or target == end);
    }
    return null;
}

test "offscreen viewer" {
    try @import("viewer_test.zig").run(viewer, &metro_choices);
}

test "offscreen viewer selects the closest depot and clips labels inside either dock" {
    const expect = std.testing.expectEqual;
    const icons = [_]r.Vector2{ .{ .x = 300, .y = 220 }, .{ .x = 320, .y = 220 } };
    try expect(@as(?usize, 1), Depot.atMap(&icons, .{ .x = 312, .y = 224 }));
    try expect(@as(?usize, 0), Depot.atMap(&icons, .{ .x = 289, .y = 209 }));
    try expect(null, Depot.atMap(&icons, .{ .x = 300, .y = 235 }));
    for ([_]bool{ false, true }) |on_left| {
        var panels = Panels{ .on_left = on_left };
        const layout = panels.layout(1050, 730);
        const x = layout.sidebar_x + 30;
        try expect(@as(?usize, 8), Depot.atRow(layout, 1, 20, x, 252));
        try expect(null, Depot.atRow(layout, 0, 2, x, 252));
        try expect(null, Depot.atRow(layout, 0, 20, layout.map_x + 20, 252));
        panels.hidden = true;
        try expect(null, Depot.atRow(panels.layout(1050, 730), 1, 20, x, 252));

        const viewport = r.Rectangle{ .x = @floatFromInt(layout.map_x), .y = 65, .width = @floatFromInt(layout.map_width), .height = @floatFromInt(layout.mapHeight()) };
        const left = Depot.tooltip(viewport, .{ .x = -500, .y = -500 }, 195);
        const right = Depot.tooltip(viewport, .{ .x = 1500, .y = 1500 }, 195);
        try std.testing.expect(left.x >= layout.map_x and left.y >= 148);
        try std.testing.expect(right.x + 195 < layout.mapRight() and right.y + 28 < layout.divider);
    }
}
