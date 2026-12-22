// A visual timetable in simulation seconds. No state to checkpoint on rewind.
const std = @import("std");
const pi = std.math.pi;
const heading: f32 = 23 * pi / 180.0;
const half_trip = 180;
const crossing = 19;
const speed: f32 = 3.5;
const radius = 5;
const straight = (half_trip * speed - pi * radius) / 2;

const Passage = struct { x: f32, z: f32, angle: f32, lift: f32 };

// Run east and west on opposite sides of the centreline, inside the
// passenger lanes. Join each pair of straight runs with a half circle.
fn passage(seconds: f32) Passage {
    const phase = @mod(seconds - crossing + straight / speed, 2 * half_trip);
    const sign: f32 = if (phase < half_trip) -1 else 1;
    const distance = @mod(phase, half_trip) * speed - straight;
    const turn = @max(0, distance - straight) / radius;
    // Hold the leaves open until the stern is clear, then ease them shut.
    const u = std.math.clamp((crossing - @abs(distance) / speed) / 10, 0, 1);
    return .{
        .x = sign * (@min(straight, distance) + radius * @sin(turn)),
        .z = sign * radius * @cos(turn),
        .angle = (if (sign > 0) @as(f32, 0) else pi) - turn,
        .lift = u * u * (3 - 2 * u),
    };
}

pub fn draw(view: @import("city.zig").View, elapsed: f32) void {
    // The two larger scenarios open at 02:30 as the first lift begins.
    const seconds = elapsed - 150;
    const b = passage(seconds);
    @import("landmarks.zig").draw(view, b.lift);
    @import("clippers.zig").draw(seconds);
    @import("sailing.zig").draw(2404 + b.x * @cos(heading) - b.z * @sin(heading), 499 + b.x * @sin(heading) + b.z * @cos(heading), heading + b.angle);
}

test "both bridge passages clear the deck and replay from the same clock" {
    for (0..1440) |i| {
        const t = @as(f32, @floatFromInt(i)) / 4;
        const b = passage(t);
        try std.testing.expect(b.lift >= 0 and b.lift <= 1);
        if (@abs(b.x) <= 25) try std.testing.expectEqual(1, b.lift);
        if (@abs(b.x) > 67) try std.testing.expectEqual(0, b.lift);
        try std.testing.expect(@abs(b.z) <= radius);
        const next = passage(t + 0.25);
        // The chord of a turn is shorter than the distance travelled.
        const step = std.math.hypot(next.x - b.x, next.z - b.z);
        const chord = 2 * radius * @sin(speed / (8 * radius));
        try std.testing.expect(step >= chord - 0.0001 and step <= speed / 4 + 0.0001);
    }
    try std.testing.expectApproxEqAbs(@as(f32, 0), passage(crossing).x, 0.001);
    try std.testing.expectApproxEqAbs(@as(f32, 0), passage(crossing + half_trip).x, 0.001);
}
