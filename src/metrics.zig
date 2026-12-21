const sim = @import("sim.zig");
pub const titles = [_][:0]const u8{ "Queued", "In flight", "Profit / GBP", "GBP per delivery", "Delivered", "Evicted / GBP", "GBP per eviction", "Mean wait / s", "Mean delivery / s", "Time out / s" };
pub fn metrics(s: anytype, hub: ?usize) [10]f32 {
    var sum: sim.Stats = .{};
    var queued: usize = 0;
    for (&s.stats, 0..) |*stats, i| {
        if (hub != null and hub.? != i) continue;
        inline for (@typeInfo(sim.Stats).@"struct".fields) |field| {
            @field(sum, field.name) += @field(stats, field.name);
        }
        queued += s.queues[i].len;
    }
    var flying: usize = 0;
    for (&s.drones) |*d| {
        if (hub != null and hub.? != d.depot) continue;
        if (d.state == .outbound or d.state == .returning) flying += 1;
    }
    const profit = sum.revenue - sum.energy * sim.battery_cost;
    const n: f32 = @floatFromInt(sum.delivered);
    const k: f32 = @floatFromInt(sum.dropped);
    return .{ @floatFromInt(queued), @floatFromInt(flying), profit, if (n == 0) 0 else profit / n, n, sum.evicted_value, if (k == 0) 0 else sum.evicted_value / k, sum.wait_seconds / @max(1, n), sum.delivery_seconds / @max(1, n), (sum.delivery_seconds - sum.wait_seconds) / @max(1, n) };
}
