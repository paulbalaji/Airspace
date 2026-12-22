const std = @import("std");
const sim = @import("sim.zig");
const replay = @import("replay.zig");

pub fn main(init: std.process.Init) !void {
    var args = init.minimal.args.iterate();
    _ = args.skip();
    const usage = "usage: zig build record -- <thesis|stress|metro|lisbon|newyork|singapore|sydney|capetown|toronto|buenosaires|tokyo|barcelona> <minutes> <file.airspace> [policy] [orders/min] [calm|breeze|storm] [--heatmap-index]\n";
    const kind = std.meta.stringToEnum(sim.Kind, args.next() orelse "") orelse {
        std.debug.print("{s}", .{usage});
        return error.InvalidScenario;
    };
    const minutes = try std.fmt.parseInt(u16, args.next() orelse return error.MissingDuration, 10);
    const path = args.next() orelse return error.MissingPath;
    var optional: [3]?[]const u8 = @splat(null);
    var count: usize = 0;
    var indexed = false;
    while (args.next()) |arg| {
        if (std.mem.eql(u8, arg, "--heatmap-index")) {
            if (args.next() != null) return error.UnexpectedArgument;
            indexed = true;
            break;
        }
        if (count == optional.len) return error.UnexpectedArgument;
        optional[count] = arg;
        count += 1;
    }
    const policy = std.meta.stringToEnum(sim.Policy, optional[0] orelse "fcfs") orelse return error.InvalidPolicy;
    const rate = if (optional[1]) |arg| try std.fmt.parseFloat(f32, arg) else null;
    if (rate) |v| if (!(v >= 0 and v <= 7500)) return error.InvalidRate;
    const weather = std.meta.stringToEnum(sim.Weather, optional[2] orelse "calm") orelse return error.InvalidWeather;
    if (kind == .thesis and weather != .calm) return error.InvalidWeather;
    switch (kind) {
        inline else => |k| {
            const Model = k.model();
            const s = try init.gpa.create(Model);
            defer init.gpa.destroy(s);
            s.* = Model.start();
            s.policy = policy;
            s.weather = weather;
            if (rate) |v| s.rate = v;
            if (indexed)
                try replay.recordIndexed(init.io, init.gpa, .cwd(), path, minutes, s)
            else
                try replay.record(init.io, init.gpa, .cwd(), path, minutes, s);
            std.debug.print("{s}  {s}  {d} min  {d} delivered  {d} dropped  {s}\n", .{ @tagName(k), @tagName(policy), minutes, s.delivered, s.dropped, path });
            if (s.range_drops != 0 or s.grounded != 0)
                std.debug.print("{d} orders declined for range  {d} aircraft grounded\n", .{ s.range_drops, s.grounded });
        },
    }
}
