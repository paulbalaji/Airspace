const std = @import("std");
const sim = @import("sim.zig");
const replay = @import("replay.zig");

pub fn main(init: std.process.Init) !void {
    var args = init.minimal.args.iterate();
    _ = args.skip();
    const usage = "usage: zig build record -- <thesis|stress|metro> <minutes> <file.airspace> [policy] [orders/min] [calm|breeze|storm]\n";
    const kind = std.meta.stringToEnum(sim.Kind, args.next() orelse "") orelse {
        std.debug.print("{s}", .{usage});
        return error.InvalidScenario;
    };
    const minutes = try std.fmt.parseInt(u16, args.next() orelse return error.MissingDuration, 10);
    const path = args.next() orelse return error.MissingPath;
    const policy = std.meta.stringToEnum(sim.Policy, args.next() orelse "fcfs") orelse return error.InvalidPolicy;
    const rate = if (args.next()) |arg| try std.fmt.parseFloat(f32, arg) else null;
    if (rate) |v| if (!(v >= 0 and v <= 7500)) return error.InvalidRate;
    const weather = std.meta.stringToEnum(sim.Weather, args.next() orelse "calm") orelse return error.InvalidWeather;
    if (kind == .thesis and weather != .calm) return error.InvalidWeather;
    if (args.next() != null) return error.UnexpectedArgument;
    switch (kind) {
        inline else => |k| {
            const Model = switch (k) {
                .thesis => sim.Thesis,
                .stress => sim.Fleet(3000),
                .metro => sim.Metro,
            };
            const s = try init.gpa.create(Model);
            defer init.gpa.destroy(s);
            s.* = Model.london();
            s.policy = policy;
            s.weather = weather;
            if (rate) |v| s.rate = v;
            try replay.record(init.io, init.gpa, .cwd(), path, minutes, s);
            std.debug.print("{s}  {s}  {d} min  {d} delivered  {d} dropped  {s}\n", .{ @tagName(k), @tagName(policy), minutes, s.delivered, s.dropped, path });
        },
    }
}
