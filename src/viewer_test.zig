const std = @import("std");
const r = @import("ray.zig").r;
const sim = @import("sim.zig");
const replay = @import("replay.zig");
const metrics = @import("metrics.zig");
const Orbit = @import("orbit.zig").Orbit;
const Panels = @import("panels.zig");
const expect = std.testing.expect;
const gl = @import("bindings");

fn lookup(name: [*:0]const u8) callconv(.c) ?*anyopaque {
    return gl.dlsym(gl.RTLD_DEFAULT, name);
}

pub fn run(viewer: anytype, cities: []const sim.Kind) !void {
    choices = cities;
    const attrs = [_]gl.CGLPixelFormatAttribute{ gl.kCGLPFAOpenGLProfile, gl.kCGLOGLPVersion_3_2_Core, gl.kCGLPFAAccelerated, gl.kCGLPFAAllowOfflineRenderers, 0 };
    var fmt: gl.CGLPixelFormatObj = null;
    var count: c_int = 0;
    if (gl.CGLChoosePixelFormat(&attrs, &fmt, &count) != 0) return error.BadPixelFormat;
    defer if (fmt != null) gl.CGLReleasePixelFormat(fmt);
    if (fmt == null or count == 0) {
        std.debug.print("SKIP: no accelerated CGL renderer available\n", .{});
        return error.SkipZigTest;
    }
    var ctx: gl.CGLContextObj = null;
    if (gl.CGLCreateContext(fmt, null, &ctx) != 0) return error.ContextCreationFailed;
    defer gl.CGLReleaseContext(ctx);
    if (gl.CGLSetCurrentContext(ctx) != 0) return error.ContextActivationFailed;
    defer _ = gl.CGLSetCurrentContext(null);
    r.SetTraceLogLevel(r.LOG_WARNING);
    r.rlLoadExtensions(@ptrCast(@constCast(&lookup)));
    r.rlglInit(1050, 730);
    defer r.rlglClose();
    // rlgl clears the default framebuffer once. CGL has none without a window.
    const first = gl.glGetError();
    try expect(first == gl.GL_NO_ERROR or first == gl.GL_INVALID_FRAMEBUFFER_OPERATION);
    r.SetShapesTexture(.{ .id = r.rlGetTextureIdDefault(), .width = 1, .height = 1, .mipmaps = 1, .format = r.PIXELFORMAT_UNCOMPRESSED_R8G8B8A8 }, .{ .width = 1, .height = 1 });
    defer r.UnloadRenderTexture(target);
    defer @import("city.zig").deinit();
    @import("ui.zig").init();
    @import("charts.zig").init();

    var effects = true;
    inline for (std.enums.values(sim.Kind)) |mode| {
        try session(viewer, mode.model(), false, &effects);
    }
    try session(viewer, sim.Metro, true, &effects);
    try session(viewer, sim.Lisbon, true, &effects);
    try expect(gl.glGetError() == gl.GL_NO_ERROR);
}

// Keep the large world temporaries in separate stack frames in debug builds.
fn session(viewer: anytype, comptime Model: type, comptime replaying: bool, effects: *bool) !void {
    saved = replaying;
    kind = Model.kind;
    var panels = Panels{};
    const io = std.testing.io;
    try std.Io.Dir.cwd().createDirPath(io, "zig-out/viewer");
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();
    frame = 0;
    checks = 0;

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const source: ?replay.Source = if (replaying) blk: {
        const model = try alloc.create(Model);
        model.* = Model.start();
        try replay.record(io, alloc, tmp.dir, "test.airspace", 1, model);
        break :blk try replay.Source.open(io, tmp.dir, "test.airspace");
    } else null;
    defer if (source) |file| file.close();
    const choice = try viewer(Model, source, alloc, effects, &panels);
    const expected: ?sim.Kind = if (saved) null else nextCity();
    try std.testing.expectEqual(expected, choice);
    try expect(frame == frames + @intFromBool(!saved) and checks == frames - 1);
}

// Only the smoke test links these replacements for window and input functions.
// The same raylib renderer draws both the map cache and the final frame.
var choices: []const sim.Kind = undefined;

fn nextCity() sim.Kind {
    const kinds = std.enums.values(sim.Kind);
    return kinds[@max(2, (@as(usize, @backingInt(kind)) + 1) % kinds.len)];
}

const frames: usize = 23;
var target: r.RenderTexture2D = .{};
var saved = false;
var kind: sim.Kind = .thesis;
var frame: usize = 0;
var checks: usize = 0; // The full-screen chart bypasses map drawing for one frame.
var key: c_int = 0;
var pressed = false;
var x: c_int = -1;
var y: c_int = -1;

export fn GetScreenWidth() c_int {
    return target.texture.width;
}
export fn GetScreenHeight() c_int {
    return target.texture.height;
}
export fn GetMouseX() c_int {
    return x;
}
export fn GetMouseY() c_int {
    return y;
}
export fn GetMousePosition() r.Vector2 {
    return .{ .x = @floatFromInt(x), .y = @floatFromInt(y) };
}
export fn IsMouseButtonPressed(button: c_int) bool {
    return button == 0 and pressed;
}
export fn IsKeyPressed(k: c_int) bool {
    return key == k;
}
export fn GetTime() f64 {
    return 0;
}
export fn BeginDrawing() void {
    r.BeginTextureMode(target);
}
export fn EndTextureMode() void {
    r.BeginTextureMode(target);
}
export fn EndDrawing() void {
    r.rlDrawRenderBatchActive();
    frame += 1;
}

export fn WindowShouldClose() bool {
    if (frame >= frames + @intFromBool(!saved)) return true;
    if (frame == 0 or frame == 10) {
        if (target.id != 0) {
            r.rlDisableFramebuffer();
            r.UnloadRenderTexture(target);
        }
        target = if (frame == 0) r.LoadRenderTexture(1050, 730) else r.LoadRenderTexture(1920, 1080);
    }
    x = -1;
    y = -1;
    key = 0;
    pressed = false;

    // Seek a saved flight before loading its airborne map. The one-minute
    // recording fits in seven 32-tick batches from this position.
    switch (frame) {
        0 => {
            key = if (saved) r.KEY_RIGHT else r.KEY_SPACE;
            if (!saved and kind == .newyork) click(850, 95);
        },
        1 => if (saved) {
            key = r.KEY_B;
        } else if (kind == .stress) {
            click(224, 122);
        },
        2 => if (saved or kind == .stress or kind == .thesis) {
            key = r.KEY_F;
        } else if (kind == .newyork) {
            click(850, 95); // Close the picker without changing cities.
        },
        3 => if (saved) {
            key = r.KEY_S;
        } else if (kind == .metro) {
            click(630, 122); // Trigger a timed squall.
        } else if (!kind.isLondon()) {
            click(857, 145); // Check the second page of local depot names.
            key = r.KEY_FIVE; // London camera presets must be inactive.
        },
        4 => if (!saved and kind == .metro) {
            key = r.KEY_FIVE; // Zoom to Tower Bridge with the depot list still active.
            move(850, 252);
        },
        5, 6 => key = r.KEY_TAB, // Resize the map while Tower Bridge is selected.
        7 => key = r.KEY_H,
        8 => if (!saved) {
            switch (kind) {
                .thesis => move(508, 144), // City University
                .metro => {
                    move(423, 379); // Preview a different page and hold Bermondsey.
                    key = r.KEY_X;
                },
                else => move(850, 252),
            }
        },
        10 => click(80, 177), // Hold the first visible depot unless this is a saved run.
        9 => click(1015, 30), // dock on the left
        11 => click(380, GetScreenHeight() - 170), // open the chart strip
        13 => key = r.KEY_G,
        14 => click(500, 30), // real time, unavailable during replay
        15 => click(610, 30), // simulated
        16 => key = r.KEY_D,
        17 => key = r.KEY_P, // Restart without lateral repulsion, unless replaying.
        18 => if (!saved) {
            key = r.KEY_R;
        },
        19, 20 => key = r.KEY_T, // The real-time clock keeps its own mode.
        21 => if (!saved) {
            click(if (kind == .metro) 350 else if (!kind.isLondon()) 300 else 60, 134); // Enable lateral repulsion again.
        },
        22 => click(1800, 94), // Open the scenario picker, unavailable during replay.
        frames => click(1800, 260 + @as(i32, @intCast(std.mem.indexOfScalar(sim.Kind, choices, nextCity()).?)) * 40),
        else => {},
    }
    return false;
}

fn click(mx: i32, my: i32) void {
    move(mx, my);
    pressed = true;
}

fn move(mx: i32, my: i32) void {
    x = mx;
    y = my;
}

var baseline: metrics.Summary = undefined;
var camera: Orbit = undefined;
pub fn check(layout: Panels.Layout, view: Orbit, t: anytype, simulated: bool, repulsion: bool, graphs: bool, depot: ?usize, texture: r.Texture, heat: bool) !void {
    r.rlDrawRenderBatchActive();
    try expect(gl.glGetError() == gl.GL_NO_ERROR);
    checks += 1;
    const left = frame >= 9 and frame < 16;
    const scale: i32 = if (frame < 10) 2 else 1;
    try expect(target.id != 0 and texture.id != 0);
    try std.testing.expectEqual(if (left) @as(i32, 280) else 0, layout.map_x);
    try expect(layout.map_width == GetScreenWidth() - @as(i32, if (frame == 5) 0 else 280));
    try expect(texture.width == layout.map_width * scale);
    try expect(texture.height == layout.mapHeight() * scale);
    try expect(simulated == (saved or (frame != 14 and frame != 19)));
    try expect(repulsion == (saved or !simulated or frame < 17 or frame >= 21));
    try expect(graphs == (frame == 11));
    const held: usize = if (saved or frame >= 17) 0 else @as(usize, @intFromBool(kind == .metro and frame >= 8)) + @as(usize, @intFromBool(frame >= 10));
    try expect(t.state.events.holds.count() == held);
    try expect((t.state.events.front != null) == (kind == .stress and frame == 1));
    try expect((t.state.events.squall != null) == (!saved and kind == .metro and frame >= 3 and frame < 17));
    if (!saved and frame >= 17) {
        try expect(t.position() == 0 and t.frontier == 0 and t.state.requested == 0);
        return;
    }
    const tick: usize = if (saved) 40 else if (kind == .thesis) 4800 else 600;
    try std.testing.expectEqual(tick, t.position());
    const totals = metrics.summary(&t.state, null);
    if (frame == 0) {
        try expect(totals[1] > 0);
        baseline = totals;
        camera = view;
    }
    try std.testing.expectEqualDeep(baseline, totals);
    if (!saved and kind == .metro and frame >= 4 and frame <= 6) {
        if (frame == 4) {
            try expect(view.zoom > camera.zoom and depot == 3);
            camera = view;
        } else try std.testing.expectEqualDeep(camera, view);
    } else if (kind == .metro or !kind.isLondon()) {
        const home = Orbit.metroHome(@floatFromInt(layout.map_width), @floatFromInt(layout.mapHeight()), if (saved and frame >= 1) 117 else 75);
        try std.testing.expectEqualDeep(home, view);
    } else try std.testing.expectEqualDeep(camera, view);
    if (saved and frame >= 8) try expect(heat);
    const picker = !saved and kind == .newyork and frame == 1;
    if (frame != 8 and frame != 10 and !picker) return;

    if (!saved and !picker) {
        const expected: usize = if (frame == 10) (if (!kind.isLondon()) 5 else 0) else switch (kind) {
            .thesis => 0,
            .metro => 9,
            .stress => 3,
            else => 8,
        };
        try std.testing.expectEqual(@as(?usize, expected), depot);
        try expect(t.state.events.holds.isSet(expected) == (kind == .metro or frame == 10));
    }
    var img = r.LoadImageFromTexture(target.texture);
    defer r.UnloadImage(img);
    try expect(img.data != null);
    r.ImageFlipVertical(&img);
    // Reject an empty or transparent map even when the HUD still renders.
    var lit: usize = 0;
    var water: usize = 0;
    for (1..17) |row| for (1..17) |col| {
        const px = layout.map_x + @divTrunc(layout.map_width * @as(i32, @intCast(col)), 17);
        const py = 65 + @divTrunc(layout.mapHeight() * @as(i32, @intCast(row)), 17);
        const pixel = r.GetImageColor(img, px, py);
        if (pixel.a != 0 and pixel.b > 50) lit += 1;
        if (pixel.r < 75 and pixel.g > 100 and pixel.b > 120) water += 1;
    };
    try expect(lit > 32);
    // At the Metro zoom, Lisbon's estuary is much wider than the Thames.
    // This also catches a stale map after switching back into a London replay.
    if (kind == .metro or kind == .lisbon) try expect((water > 35) == (kind == .lisbon));
    var buf: [80]u8 = undefined;
    if (picker) return expect(r.ExportImage(img, "zig-out/viewer/cities.png"));
    const prefix = kind != .thesis and !(kind == .metro and saved);
    const path = try std.fmt.bufPrintSentinel(&buf, "zig-out/viewer/{s}{s}{s}-{s}.png", .{
        if (prefix) @tagName(kind) else "", if (prefix) "-" else "", if (saved) "replay" else "live", if (frame == 8) "right" else "left",
    }, 0);
    try expect(r.ExportImage(img, path.ptr));
}
