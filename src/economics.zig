// Original PayloadGenerator, SimulationSettings and TimeValueFunctions.
// Fees are GBP. Package bands use grams, flight payload uses kilograms.
const std = @import("std");

pub const Tier = enum(u2) { standard, priority, urgent, super_priority };
pub const Package = enum {
    small_letter,
    large_letter,
    small_envelope,
    standard_envelope,
    large_envelope,
    parcel,

    pub fn fee(self: Package, grams: f32, tier: Tier) f32 {
        const base: f32 = switch (self) {
            .small_letter => 0.60,
            .large_letter => 0.80,
            .small_envelope => 1.09,
            .standard_envelope => if (grams < 101) 1.21 else if (grams < 251) 1.34 else 1.54,
            .large_envelope => 1.77,
            .parcel => if (grams < 251) 1.73 else if (grams < 501) 1.79 else if (grams < 1001) 1.84 else if (grams < 1501) 2.26 else if (grams < 2001) 2.48 else 3.32,
        };
        const markups = [_]f32{ 1, 1.5, 2.25, 3.375 };
        return base * markups[@intFromEnum(tier)];
    }
};

pub const Tvf = enum {
    stepwise,
    halvening,

    pub fn value(self: Tvf, fee: f32, seconds: f32) f32 {
        if (seconds >= 3600) return 0;
        const steps: f32 = if (self == .stepwise) 10 else 2;
        const elapsed = @floor(@max(0, seconds) / (3600 / steps));
        return fee - (fee / steps) * elapsed;
    }
};

pub const Shipment = struct {
    package: Package = .parcel,
    tier: Tier = .standard,
    tvf: Tvf = .stepwise,
    payload: f32,
    fee: f32,

    pub fn generate(rng: std.Random) Shipment {
        const package = rng.enumValue(Package);
        // Bounds match Unity's packaging tare and 2300 g aircraft limit.
        const min = [_]f32{ 8, 25, 20, 40, 40, 100 };
        const max = [_]f32{ 100, 250, 100, 500, 1000, 2300 };
        const i = @intFromEnum(package);
        const grams = min[i] + rng.float(f32) * (max[i] - min[i]);
        const tvf = rng.enumValue(Tvf);
        const tier = rng.enumValue(Tier);
        return .{ .package = package, .tier = tier, .tvf = tvf, .payload = grams / 1000, .fee = package.fee(grams, tier) };
    }
};

test "thesis fee table and weight thresholds" {
    try std.testing.expectEqual(1.21, Package.standard_envelope.fee(100, .standard));
    try std.testing.expectEqual(1.34, Package.standard_envelope.fee(101, .standard));
    try std.testing.expectEqual(1.54, Package.standard_envelope.fee(251, .standard));
    try std.testing.expectEqual(1.84, Package.parcel.fee(800, .standard));
    try std.testing.expectEqual(2.48, Package.parcel.fee(2000, .standard));
    try std.testing.expectApproxEqAbs(11.205, Package.parcel.fee(2001, .super_priority), 0.00001);
}

test "TVF changes at each six or thirty minute boundary and expires after an hour" {
    for (1..11) |step| {
        const i: f32 = @floatFromInt(step);
        try std.testing.expectEqual(11 - i, Tvf.stepwise.value(10, i * 360 - 0.25));
        try std.testing.expectEqual(10 - i, Tvf.stepwise.value(10, i * 360));
    }
    try std.testing.expectEqual(10, Tvf.halvening.value(10, 1799.75));
    try std.testing.expectEqual(5, Tvf.halvening.value(10, 1800));
    try std.testing.expectEqual(0, Tvf.halvening.value(10, 3600));
    try std.testing.expectEqual(0, Tvf.stepwise.value(10, 3601));
}

test "generator sets a valid payload and fee for each package and priority" {
    var random = std.Random.DefaultPrng.init(724);
    var seen = [_]bool{false} ** 6;
    for (0..512) |_| {
        const shipment = Shipment.generate(random.random());
        seen[@intFromEnum(shipment.package)] = true;
        try std.testing.expect(shipment.payload > 0 and shipment.payload <= 2.3);
        try std.testing.expectEqual(shipment.package.fee(shipment.payload * 1000, shipment.tier), shipment.fee);
    }
    for (seen) |present| try std.testing.expect(present);
}
