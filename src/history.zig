const std = @import("std");
const data = @embedFile("data/history.bin");
pub const minutes: usize = 360;

/// FCFS, SJF, LLV in that order. See docs/history.md for units and weights.
pub fn sample(policy: usize, minute: usize) [10]f32 {
    std.debug.assert(policy < 3 and minute < minutes);
    const offset = (policy * minutes + minute) * 40;
    var result: [10]f32 = undefined;
    for (&result, 0..) |*value, i| {
        value.* = @bitCast(std.mem.readInt(u32, data[offset + i * 4 ..][0..4], .little));
    }
    return result;
}

test "aligned June runs retain cumulative deliveries and finite chart values" {
    try std.testing.expectEqual(3 * minutes * 40, data.len);
    for ([_]f32{ 1453, 1573, 1437 }, 0..) |completed, policy| {
        var last: f32 = 0;
        for (0..minutes) |minute| {
            const row = sample(policy, minute);
            for (row) |value| try std.testing.expect(std.math.isFinite(value));
            try std.testing.expect(row[4] >= last);
            last = row[4];
        }
        try std.testing.expectEqual(completed, last);
    }
}
