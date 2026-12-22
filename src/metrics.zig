const sim = @import("sim.zig");
pub const titles = [_][:0]const u8{ "Queued", "In flight", "Profit / GBP", "GBP per delivery", "Delivered", "Evicted / GBP", "GBP per eviction", "Mean wait / s", "Mean delivery / s", "Time out / s" };
pub const Sample = [titles.len]f32;
pub const Summary = [titles.len]f64;

fn chart(row: Summary) Sample {
    var sample: Sample = undefined;
    for (&sample, row) |*out, value| out.* = @floatCast(value);
    return sample;
}

pub fn metrics(s: anytype, hub: ?usize) Sample {
    return chart(summary(s, hub));
}

pub fn summary(s: anytype, hub: ?usize) Summary {
    if (hub) |i| return values(s.stats[i], s.queues[i].len, activeByHub(s)[i]);
    return network(s, s.active());
}

fn activeByHub(s: anytype) [@TypeOf(s.*).hubs]usize {
    const hubs = @TypeOf(s.*).hubs;
    var flying: [hubs]usize = @splat(0);
    for (&s.drones) |*d| {
        flying[d.depot] += @intFromBool(d.state == .outbound or d.state == .returning);
    }
    return flying;
}

// Row zero is the network, followed by depots in chart order.
pub fn samples(s: anytype) [@TypeOf(s.*).hubs + 1]Sample {
    var row: [@TypeOf(s.*).hubs + 1]Sample = undefined;
    for (&row, summaries(s)) |*out, data| out.* = chart(data);
    return row;
}

pub fn summaries(s: anytype) [@TypeOf(s.*).hubs + 1]Summary {
    const flying = activeByHub(s);
    var row: [flying.len + 1]Summary = undefined;
    var total: usize = 0;
    for (flying, 0..) |count, i| {
        total += count;
        row[i + 1] = values(s.stats[i], s.queues[i].len, count);
    }
    row[0] = network(s, total);
    return row;
}

fn network(s: anytype, flying: usize) Summary {
    var sum: sim.Stats = .{};
    for (&s.stats) |*stats| {
        inline for (@typeInfo(sim.Stats).@"struct".fields) |field| {
            @field(sum, field.name) += @field(stats, field.name);
        }
    }
    return values(sum, s.queued, flying);
}

fn values(sum: sim.Stats, queued: usize, flying: usize) Summary {
    const profit = sum.revenue - sum.energy * sim.battery_cost;
    const n: f64 = @floatFromInt(sum.delivered);
    const k: f64 = @floatFromInt(sum.dropped);
    return .{
        @floatFromInt(queued),
        @floatFromInt(flying),
        profit,
        if (n == 0) 0 else profit / n,
        n,
        sum.evicted_value,
        if (k == 0) 0 else sum.evicted_value / k,
        sum.wait_seconds / @max(1, n),
        sum.delivery_seconds / @max(1, n),
        (sum.delivery_seconds - sum.wait_seconds) / @max(1, n),
    };
}

test "headless profit retains amounts below chart resolution" {
    const std = @import("std");
    var s = sim.Thesis.london();
    s.stats[0].revenue = 1_000_000;
    s.stats[1].revenue = 0.01;
    try std.testing.expectEqual(@as(f64, 1_000_000.01), summary(&s, null)[2]);
    try std.testing.expectEqual(@as(f32, 1_000_000), metrics(&s, null)[2]);
}
