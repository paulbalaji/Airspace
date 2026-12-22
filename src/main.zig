const std = @import("std");
const r = @import("ray.zig").r;
const city = @import("city.zig");
const scenario = @import("scenario.zig");
const sim = @import("sim.zig");
const c = city.color;
const v = city.v;
const mint = 0x5ef2cf;
const gold = 0xffba59;
const avoidance = 0x65faff;
const white = 0xeef4fa;
const muted = 0x96adc1;
const panel = 0x101b29;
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
const temporary = 0xffbd45;
fn drawZone(points: []const sim.Point, exercise: bool) void {
    const tint = c(if (exercise) temporary else 0xff6969);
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
    // can still straddle the viewport. Leave a pixel for the 1.4 px stroke.
    if (@max(a.x, b.x) < view.x - 1 or @min(a.x, b.x) > view.x + view.width + 1 or
        @max(a.y, b.y) < view.y - 1 or @min(a.y, b.y) > view.y + view.height + 1) return;
    r.DrawLineEx(a, b, 1.4, r.Fade(tint, 0.55));
}

fn flights(markers: anytype, camera: r.Camera3D, s: anytype, routes: bool, view: Orbit, viewport: r.Rectangle) void {
    const width = viewport.width;
    const height = viewport.height;
    // Keep the existing screen-space thresholds for aircraft detail.
    const span = camera.fovy * @as(f32, @floatFromInt(r.GetScreenHeight())) / height;
    const overview = s.drones.len > 500 and span > 16;
    const scale: V3 = @splat(height / (camera.fovy * 100));
    const basis = view.basis();
    const proj = Projection{ .target = V3{ camera.target.x, camera.target.y, camera.target.z } * @as(V3, @splat(100)), .right = basis.right * scale, .up = basis.up * scale, .cx = width / 2, .cy = viewport.y + height / 2 };
    const mouse = r.GetMousePosition();
    const Model = @TypeOf(s.*);
    const names = Model.names;
    var hovered: ?usize = null;
    var nearest = std.math.inf(f32);
    for (&s.drones, 0..) |*d, id| {
        if (d.state != .outbound and d.state != .returning) continue;
        const pos = proj.screen(d.pos, d.altitude);
        const visible = overlapsMap(viewport, pos, 30);
        if (!routes and !visible) continue;
        const tint = c(if (d.order.transferred and d.state == .outbound) mint else if (d.state == .outbound) gold else 0x8ebaff);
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
                if (overview) markers.destinations.push(dest, tint) else r.DrawRing(dest, 4, 5, 0, 360, 14, tint);
            }
        }
        if (!visible) continue;
        const mouse_dx = mouse.x - pos.x;
        const mouse_dy = mouse.y - pos.y;
        if (@abs(mouse_dx) < 10 and @abs(mouse_dy) < 10) {
            const distance = mouse_dx * mouse_dx + mouse_dy * mouse_dy;
            if (distance <= nearest) {
                hovered = id;
                nearest = distance;
            }
        }
        const phase = (s.elapsed - d.pulse_start) / sim.Drone.pulse_duration;
        if (phase < 1) {
            const pulse = r.Fade(c(avoidance), 1 - phase);
            if (overview) {
                markers.pulses.push(pos, pulse);
            } else {
                const radius = 16 + 13 * phase;
                r.DrawRing(pos, radius - 1.75, radius, 0, 360, 32, pulse);
            }
        }
        if (overview) {
            markers.drones.push(pos, tint);
            continue;
        }
        const next = proj.screen(d.route.next(d.target), d.altitude);
        const angle = std.math.atan2(next.y - pos.y, next.x - pos.x) * 180 / std.math.pi;
        if (span < 21) {
            for ([_]f32{ -1, 1 }) |dx| for ([_]f32{ -1, 1 }) |dy| {
                const rotor = r.Vector2{ .x = pos.x + dx * 9, .y = pos.y + dy * 7 };
                r.DrawLineEx(pos, rotor, 3, c(0x08151f));
                r.DrawCircleV(rotor, 5, c(0x08151f));
                r.DrawRing(rotor, 3, 4.5, 0, 360, 12, tint);
            };
        }
        r.DrawCircleV(pos, 10, r.Fade(tint, 0.15));
        r.DrawPoly(pos, 3, 8, angle, c(0x071320));
        r.DrawPoly(pos, 3, 6, angle, tint);
    }
    markers.draw();
    for (s.depots[0..Model.hubs], 0..) |a, i| {
        const pos = proj.screen(a, 25);
        const x: i32 = @intFromFloat(pos.x);
        const y: i32 = @intFromFloat(pos.y);
        if (Model.metro and span > 90 and !inside(x - 15, y - 20, 30, 30)) {
            rect(x - 12, y - 11, 24, 21, 0x0a2029);
            number(x - 8, y - 8, 14, mint, "{d:0>2}", .{i + 1});
            continue;
        }
        r.DrawLine(x, y, x, y - 36, c(mint));
        r.DrawCircle(x, y, 4, c(mint));
        const label_width: i32 = 26 + @as(i32, @intCast(names[i].len)) * 8;
        rect(x - 10, y - 57, label_width, 23, 0x0a2029);
        rect(x - 10, y - 57, 3, 23, mint);
        label(x, y - 52, 14, mint, names[i]);
    }
    if (hovered) |id| {
        const d = s.drones[id];
        const x = @min(r.GetMouseX() + 14, r.GetScreenWidth() - 535);
        const y = @max(70, r.GetMouseY() - 85);
        rect(x, y, 245, 96, 0x091421);
        number(x + 10, y + 8, 17, mint, "D{d:0>2}   {s}", .{ id + 1, names[d.depot] });
        number(x + 10, y + 31, 14, white, "{s}   {d:.0} m left", .{ @tagName(d.state), remaining(d) });
        number(x + 10, y + 51, 14, white, "{d:.0}% power   {d:.0} m altitude", .{ d.battery * 100, d.altitude });
        number(x + 10, y + 71, 14, white, "{d:.2} kg   /   {s}", .{ d.payload, @tagName(d.order.tier) });
    }
}
const Orbit = @import("orbit.zig").Orbit;
fn vec(a: @Vector(3, f32)) r.Vector3 {
    return .{ .x = a[0], .y = a[1], .z = a[2] };
}
fn mapCamera(view: *Orbit, viewport: r.Rectangle, dragging: bool) r.Camera3D {
    const width = viewport.width;
    const height = viewport.height;
    const base = @max(58 / width, 37 / height);
    if (!dragging and r.CheckCollisionPointRec(r.GetMousePosition(), viewport)) {
        const mouse = r.GetMousePosition();
        const delta = r.GetMouseDelta();
        const wheel = r.GetMouseWheelMove();
        if (wheel != 0) view.scroll(wheel, mouse.x - width / 2, mouse.y - viewport.y - height / 2, base);
        const primary = r.IsMouseButtonDown(r.MOUSE_BUTTON_LEFT);
        if (r.IsMouseButtonDown(r.MOUSE_BUTTON_RIGHT) or (primary and r.IsKeyDown(r.KEY_LEFT_SHIFT))) {
            view.rotate(delta.x, delta.y);
        } else if (primary) {
            view.pivot = view.ground(-delta.x, -delta.y, base / view.zoom);
        }
    }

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
    for (views, 0..) |preset, i| if (r.IsKeyPressed(r.KEY_ONE + @as(i32, @intCast(i)))) {
        view.* = preset;
    };
    const scale = base / view.zoom;
    const b = view.basis();
    const V = @Vector(3, f32);
    return .{ .position = vec(view.pivot + b.back * @as(V, @splat(250))), .target = vec(view.pivot), .up = vec(b.up), .fovy = scale * height, .projection = r.CAMERA_ORTHOGRAPHIC };
}

fn sidebar(s: anytype, effects: *bool, left: i32, height: i32, page: *usize, saved: bool) ?sim.Kind {
    const Model = @TypeOf(s.*);
    const names = Model.names;
    const x = left + 22;
    rect(left, 0, 280, height, panel);
    rect(left, 0, 1, height, 0x304053);
    label(x, 22, 13, mint, "NETWORK   /   LONDON");
    label(x, 44, 25, white, if (Model.thesis) "Small London" else if (Model.metro) "Metro London" else "Fleet stress test");
    if (saved) {
        label(x, 92, 15, mint, "RECORDED RUN   /   READ ONLY");
    } else for ([_][:0]const u8{ "Thesis", "3,000", "6,000" }, 0..) |name, i| {
        const kind: sim.Kind = @enumFromInt(i);
        if (button(x + @as(i32, @intCast(i)) * 81, 85, 74, name, Model.kind == kind) and Model.kind != kind) return kind;
    }
    if (Model.metro) {
        if (button(x, 132, 125, "Next 5 hubs >", false)) page.* = (page.* + 1) % 4;
    } else label(x, 144, 13, muted, "AIRBORNE BY HUB");
    const rows = @import("metrics.zig").samples(s);
    const network = rows[0];
    number(x + 148, 140, 17, mint, "{d:.0}/{d}", .{ network[1], s.drones.len });
    var charging: usize = 0;
    for (&s.docks) |*dock| charging += dock.busy;
    const start = page.* * 5;
    for (names[start..][0..@min(5, Model.hubs)], start..) |name, i| {
        const y = 174 + @as(i32, @intCast(i - start)) * 26;
        if (Model.metro) number(x, y, 13, white, "{d:0>2}  {s}", .{ i + 1, name }) else label(x, y, 15, white, name);
        const airborne: i32 = @intFromFloat(rows[i + 1][1]);
        rect(x + 125, y + 5, 70, 6, 0x2c3e51);
        rect(x + 125, y + 5, @divTrunc(airborne * 70, @as(i32, s.drones.len / Model.hubs)), 6, mint);
        number(x + 204, y, 15, white, "{d}", .{airborne});
    }
    if (Model.thesis and !saved) {
        if (button(x, 232, 236, if (s.sharing) "Share overflow   /   On" else "Share overflow   /   Off", s.sharing)) s.sharing = !s.sharing;
        number(x, 277, 15, muted, "{d} transferred   /   {d} delivered", .{ s.transfers, s.transferred_deliveries });
    }
    number(x, 312, 15, muted, "{d} dropped   /   {d:.1} s mean wait", .{ s.dropped, network[7] });
    rect(x, 343, 236, 1, 0x304053);
    if (!Model.thesis and button(x + 137, if (saved) 524 else 593, 99, "Weather FX", effects.*)) effects.* = !effects.*;
    if (saved) {
        label(x, 368, 13, muted, "NETWORK TOTALS");
        number(x, 397, 19, white, "{d} delivered", .{s.delivered});
        number(x, 426, 16, white, "{d} queued   /   {d} orders", .{ s.queued, s.requested });
        label(x, 479, 13, muted, "RECORDED SETTINGS");
        number(x, 506, 17, white, "{s}   /   {d:.2} orders per min", .{ sim.labels[@intFromEnum(s.policy)], s.rate });
        if (Model.thesis) {
            label(x, 535, 15, white, if (s.sharing) "Share overflow on" else "Share overflow off");
        } else {
            number(x, 535, 15, white, "Wind   /   {s}", .{@tagName(s.weather)});
            number(x, 564, 15, white, "{d} charging    /    {d} waiting", .{ charging, s.waiting() });
        }
        label(x, height - 40, 14, muted, "R   Rewind     /     H   Recenter");
        return null;
    }
    label(x, 364, 13, muted, "DISPATCH POLICY");
    for (sim.labels, 0..) |name, i| {
        if (button(x + @as(i32, @intCast(i % 3)) * 81, 389 + @as(i32, @intCast(i / 3)) * 39, 74, name, @intFromEnum(s.policy) == i)) s.policy = @enumFromInt(i);
    }
    label(x, 475, 15, white, switch (s.policy) {
        .fcfs => "First come, first served",
        .sjf => "Shortest job first",
        .llv => "Least lost value",
        .split => "Split fleet / LLV + SJF",
        .rate => "Value per flight second",
        .hrrn => "Highest response ratio next",
    });
    label(x, 516, 13, muted, "ORDERS PER MINUTE");
    const step: f32 = if (Model.thesis) 60.0 / 11.0 else 500;
    if (button(x, 540, 36, "-", false)) s.rate = @max(0, s.rate - step);
    if (button(x + 199, 540, 36, "+", false)) s.rate = @min(step * 15, s.rate + step);
    number(x + 85, 544, 22, white, "{d:.2}", .{s.rate});
    if (Model.thesis) {
        label(x, 609, 13, muted, "BASELINE   /   15 PER HUB");
        label(x, 631, 15, white, "10 m/s    /    40 orders per queue");
    } else {
        if (button(x, 593, 130, switch (s.weather) {
            .calm => "Wind   /   Calm",
            .breeze => "Breeze  3 m/s",
            .storm => "Storm  7 m/s",
        }, false)) s.weather = switch (s.weather) {
            .calm => .breeze,
            .breeze => .storm,
            .storm => .calm,
        };
        number(x, 638, 15, muted, "{d} charging    /    {d} waiting", .{ charging, s.waiting() });
    }
    label(x, height - 40, 14, muted, "R   Restart     /     H   Recenter");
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
    r.InitWindow(1380, 860, "Airspace | London delivery simulator");
    defer r.CloseWindow();
    defer city.deinit();
    r.SetWindowMinSize(1050, 730);
    r.SetTargetFPS(60);
    ui.init();
    charts.init();
    var selected: sim.Kind = if (source) |file| file.kind else .thesis;
    var effects = true;
    while (true) selected = (switch (selected) {
        .thesis => try viewer(sim.Thesis, source, init.arena.allocator(), &effects),
        .stress => try viewer(sim.Fleet(3000), source, init.arena.allocator(), &effects),
        .metro => try viewer(sim.Metro, source, init.arena.allocator(), &effects),
    }) orelse break;
}
fn viewer(comptime Model: type, source: ?replay.Source, arena: std.mem.Allocator, effects: *bool) !?sim.Kind {
    const playback = if (source) |file| try replay.Playback(Model).init(file, arena) else null;
    const saved = playback != null;
    const shader = r.LoadShaderFromMemory(@embedFile("london.vert"), @embedFile("zones.frag"));
    defer r.UnloadShader(shader);
    var layer: r.RenderTexture2D = std.mem.zeroes(r.RenderTexture2D);
    defer if (layer.id != 0) r.UnloadRenderTexture(layer);
    const Key = struct { window: ?usize, heat: History.Layer, cam: r.Camera3D, hidden: bool, closed: bool, river: f32 };
    var last: ?Key = null;
    var page: usize = 0;
    const T = timeline.Timeline(Model);
    const end = if (source) |file| file.end else T.end;
    const seconds = end / timeline.ticks_per_second;
    const Store = struct {
        var simulated: T = undefined;
        var realtime: Model = undefined;
    };
    const t = &Store.simulated;
    const live = &Store.realtime;
    var markers = @import("markers.zig").Batch(live.drones.len).init();
    defer markers.deinit();
    live.* = Model.london();
    if (playback) |run| {
        t.state = live.*;
        try run.restore(t, 0);
    } else {
        t.reset(timeline.Settings.read(live));
        t.seek(if (Model.thesis) 4800 else 600);
    }
    charts.beginSession();
    var simulated = true;
    var dragging = false;
    var target = t.position();
    const home: Orbit = if (Model.metro) .{ .pivot = .{ 20, 0, 0 }, .zoom = 0.35, .yaw = 0.04 } else .{};
    var view = home;
    var paused = saved;
    var other_paused = false;
    var routes = Model.thesis;
    var speed: usize = 1;
    var acc: f32 = 0;
    var graphs = false;
    var hide_overlays = false;
    var weather_seconds: f64 = 0;
    var history: History = .{};
    var heat: History.Layer = .off;
    const speeds = [_]f32{ 1, 5, 20, 60 };
    while (!r.WindowShouldClose()) {
        const w = r.GetScreenWidth();
        const h = r.GetScreenHeight();
        const left = w - 280;
        const track_start = 98;
        const track_end = left - 100;
        const track_y = h - 85;
        const mouse = r.GetMouseX();
        const click = r.IsMouseButtonPressed(0);
        if (!saved and !graphs and (r.IsKeyPressed(r.KEY_T) or (click and inside(208, 16, 211, 34)))) {
            const selected = if (r.IsKeyPressed(r.KEY_T)) !simulated else mouse >= 310;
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
        if (r.IsKeyPressed(r.KEY_G)) graphs = !graphs;
        if (r.IsKeyPressed(r.KEY_R)) {
            const settings = timeline.Settings.read(s);
            if (simulated) {
                charts.reset();
                if (!saved) t.reset(settings);
                target = 0;
            } else {
                live.* = Model.london();
                settings.apply(live);
                charts.reset();
            }
            acc = 0;
        }
        if (simulated and !graphs) {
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
        if (!paused and (!simulated or target == t.position())) acc += r.GetFrameTime() * (if (simulated) speeds[speed] else 1);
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
                s.step(0.25);
                charts.record(s);
            }
        }
        r.BeginDrawing();
        defer r.EndDrawing();
        r.ClearBackground(c(0x101b2a));
        if (graphs) {
            graphs = charts.draw(s, w, h, saved);
            continue;
        }
        if (r.IsKeyPressed(r.KEY_H)) view = home;
        const closed = Model.metro and metro.active(s.elapsed, 0);
        // Keep one pixel under each horizontal HUD edge to preserve framing.
        const map_height = h - 273;
        const viewport = r.Rectangle{ .y = 65, .width = @floatFromInt(left), .height = @floatFromInt(map_height) };
        const cam = mapCamera(&view, viewport, dragging);
        // A saved replay never uses the real-time clock. Advance that spare
        // model without touching the playhead, chart history or file decoder.
        const ready = heat != .off and !dragging and target == t.position() and
            try history.update(s, live, target, end);
        // Cache only the depth-tested scene. Aircraft and UI stay live.
        const factor: i32 = if (w <= 1600 and h <= 1000) 2 else 1;
        if (layer.texture.width != left * factor or layer.texture.height != map_height * factor) {
            if (layer.id != 0) r.UnloadRenderTexture(layer);
            layer = r.LoadRenderTexture(left * factor, map_height * factor);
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
        const river = cam.fovy < 13 and scene.visible(.{ 24.04, 0.03, 4.99 }, .{ 11, 11 });
        const key = Key{ .heat = heat, .window = if (ready) target else null, .cam = cam, .hidden = hide_overlays, .closed = closed, .river = if (river) s.elapsed else 0 };
        if (last == null or !std.meta.eql(last.?, key)) {
            r.BeginTextureMode(layer);
            r.ClearBackground(c(0x101b2a));
            r.BeginMode3D(cam);
            city.draw(s.depots[0..Model.hubs], scene);
            if (river) @import("thames.zig").draw(scene, s.elapsed) else @import("landmarks.zig").draw(scene, 0);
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
        if (!Model.thesis and effects.* and heat == .off) {
            // Keep rain smooth at 4 Hz and readable even at 60x.
            if (!paused) weather_seconds += r.GetFrameTime();
            @import("weather.zig").draw(view, viewport, s.weather, weather_seconds);
        }
        if (!hide_overlays and heat == .off) flights(&markers, cam, s, routes, view, viewport);
        rect(0, 0, left, 66, 0x0b1522);
        r.DrawPoly(.{ .x = 36, .y = 33 }, 6, 17, 30, c(mint));
        r.DrawPoly(.{ .x = 36, .y = 33 }, 3, 11, -90, c(panel));
        label(66, 20, 24, white, "AIRSPACE");
        if (saved) {
            label(210, 24, 16, mint, "SAVED REPLAY");
        } else {
            _ = button(208, 16, 99, "Real time", !simulated);
            _ = button(310, 16, 109, "Simulated", simulated);
        }
        if (simulated and paused and left >= 840) number(440, 24, 16, muted, "Tick {d}   /   {d} ms", .{ t.position(), (t.position() % 4) * 250 });
        const sec: u32 = @intFromFloat(s.elapsed);
        label(left - 223, 25, 15, if (paused) gold else mint, if (simulated and t.position() != target) "SEEKING" else if (paused) "PAUSED" else if (simulated) "PLAY" else "LIVE");
        number(left - 142, 19, 24, white, "{d:0>2}:{d:0>2}:{d:0>2}", .{ sec / 3600, sec / 60 % 60, sec % 60 });
        rect(0, h - 209, left, 209, 0x0b1522);
        if (charts.strip(left, h - 204)) graphs = true;
        if (simulated) {
            const width = track_end - track_start;
            const progress = @as(i32, @intCast(t.position() * @as(usize, @intCast(width)) / end));
            const knob = track_start + @as(i32, @intCast(target * @as(usize, @intCast(width)) / end));
            rect(track_start, track_y - 2, width, 4, 0x31455b);
            if (Model.metro) for (metro.windows) |window| {
                const duration: f32 = @floatFromInt(seconds);
                if (window.start >= duration) continue;
                const scale = @as(f32, @floatFromInt(width)) / duration;
                const window_width: i32 = @intFromFloat((@min(window.end, duration) - window.start) * scale);
                rect(track_start + @as(i32, @intFromFloat(window.start * scale)), track_y - 10, @max(1, window_width), 3, temporary);
            };
            rect(track_start, track_y - 2, progress, 4, mint);
            for (0..13) |i| rect(track_start + @divTrunc(width * @as(i32, @intCast(i)), 12), track_y - 5, 1, 10, muted);
            r.DrawCircle(knob, track_y, 7, c(if (dragging) gold else mint));
            const seek = target / 4;
            number(16, track_y - 8, 15, if (dragging) gold else mint, "{d:0>2}:{d:0>2}:{d:0>2}", .{ seek / 3600, seek / 60 % 60, seek % 60 });
            number(left - 83, track_y - 8, 15, muted, "{d:0>2}:{d:0>2}:00", .{ seconds / 3600, seconds / 60 % 60 });
        } else label(18, track_y - 8, 15, muted, "Real time   /   1x   /   Switch to Simulated to scrub through a separate run.");
        if (button(17, h - 50, 78, if (paused) "Play" else "Pause", false)) paused = !paused;
        if (simulated) for ([_][:0]const u8{ "1x", "5x", "20x", "60x" }, 0..) |name, i| {
            if (button(106 + @as(i32, @intCast(i)) * 55, h - 50, 51, name, speed == i)) speed = i;
        };
        if (heat == .off) {
            if (button(if (simulated) 337 else 106, h - 50, 80, "Routes", routes)) routes = !routes;
        } else if (button(337, h - 50, 80, "Exit map", false)) heat = .off;
        if (button(if (simulated) 433 else 201, h - 50, 107, "Charts   G", false)) graphs = true;
        label(left - 203, h - 42, 14, muted, "(c) OpenStreetMap contributors");
        if (hide_overlays) {
            label(22, 87, 15, white, "M   Show flights     /     1 to 7   Landmarks");
        } else if (heat != .off) {
            history.legend(heat, ready, target, end);
            if (ready) history.inspect(heat, view, viewport, cam.fovy, s.depots[0..Model.hubs], &Model.names);
        } else {
            rect(18, 83, if (s.transfers > 0) 489 else 400, 33, 0x0b1522);
            label(30, 92, 15, gold, "Outbound");
            label(128, 92, 15, 0x8ebaff, "Returning");
            label(224, 92, 15, 0xff8585, "No fly zone");
            if (Model.metro) {
                rect(18, 118, 301, 28, 0x0b1522);
                label(30, 124, 14, if (closed) gold else muted, if (closed) "Exercise   /   2 temporary NFZs active" else if (s.elapsed < 120) "Next closure   /   02:00 to 05:00" else if (s.elapsed < 540) "Next closure   /   09:00 to 12:00" else "Exercise complete");
            }
            label(325, 92, 15, avoidance, "Avoiding");
            if (s.transfers > 0) label(423, 92, 15, mint, "Shared");
        }
        if (sidebar(s, effects, left, h, &page, saved)) |choice| return choice;
        if (saved) {
            if (History.controls(left + 22, &heat)) {
                paused = true;
                hide_overlays = false;
            }
        } else if (simulated) t.edited();
    }
    return null;
}
