const sim = @import("sim.zig");
pub const titles = [_][:0]const u8{ "Queued", "In flight", "Profit / GBP", "GBP per delivery", "Delivered", "Evicted / GBP", "GBP per eviction", "Mean wait / s", "Mean delivery / s", "Time out / s" };
pub const Sample = [titles.len]f32;

pub fn metrics(s: anytype, hub: ?usize) Sample {
    if (hub) |i| return samples(s)[i + 1];
    return network(s, s.active());
}

// Row zero is the network, followed by depots in chart order.
pub fn samples(s: anytype) [@TypeOf(s.*).hubs + 1]Sample {
    const hubs = @TypeOf(s.*).hubs;
    var flying: [hubs]usize = @splat(0);
    for (&s.drones) |*d| {
        flying[d.depot] += @intFromBool(d.state == .outbound or d.state == .returning);
    }
    var row: [hubs + 1]Sample = undefined;
    var total: usize = 0;
    for (flying, 0..) |count, i| {
        total += count;
        row[i + 1] = values(s.stats[i], s.queues[i].len, count);
    }
    row[0] = network(s, total);
    return row;
}

fn network(s: anytype, flying: usize) Sample {
    var sum: sim.Stats = .{};
    for (&s.stats) |*stats| {
        inline for (@typeInfo(sim.Stats).@"struct".fields) |field| {
            @field(sum, field.name) += @field(stats, field.name);
        }
    }
    return values(sum, s.queued, flying);
}

fn values(sum: sim.Stats, queued: usize, flying: usize) Sample {
    const profit = sum.revenue - sum.energy * sim.battery_cost;
    const n: f32 = @floatFromInt(sum.delivered);
    const k: f32 = @floatFromInt(sum.dropped);
    return .{ @floatFromInt(queued), @floatFromInt(flying), profit, if (n == 0) 0 else profit / n, n, sum.evicted_value, if (k == 0) 0 else sum.evicted_value / k, sum.wait_seconds / @max(1, n), sum.delivery_seconds / @max(1, n), (sum.delivery_seconds - sum.wait_seconds) / @max(1, n) };
}
