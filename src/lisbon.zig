// Fictional hubs named for nearby places, ordered west to east.
const std = @import("std");
const sim = @import("sim.zig");
const Point = sim.Point;
const Route = @import("traffic.zig").Route;
const sites = @embedFile("data/lisbon/depots.csv");
pub const names = [_][:0]const u8{
    "Venda Nova",
    "Alfragide",
    "Ajuda",
    "Benfica",
    "Carnide",
    "Alcântara",
    "Sete Rios",
    "Alto da Faia",
    "Campo de Ourique",
    "Campolide",
    "Santos",
    "Alvalade",
    "Arroios",
    "Anjos",
    "Graça",
    "Encarnação",
    "Penha de França",
    "Marvila",
    "Poço do Bispo",
    "Oriente",
};

pub const layout = blk: {
    @setEvalBranchQuota(100000);
    var data: struct { positions: [names.len]Point, fleet: [names.len]usize, pads: [names.len]usize } = undefined;
    var rows = std.mem.tokenizeScalar(u8, sites, '\n');
    _ = rows.next();
    var drones: usize = 0;
    var chargers: usize = 0;
    for (0..names.len) |i| {
        var cells = std.mem.splitScalar(u8, rows.next().?, ',');
        _ = cells.next(); // OSM type
        _ = cells.next(); // OSM ID
        const x = parseField(cells.next().?);
        const z = parseField(cells.next().?);
        _ = cells.next(); // footprint
        data.positions[i] = .{ .x = @floatFromInt(x), .z = @floatFromInt(z) };
        data.fleet[i] = @intCast(parseField(cells.next().?));
        data.pads[i] = @intCast(parseField(cells.next().?));
        if (cells.next() != null or data.pads[i] == 0 or data.pads[i] > data.fleet[i]) @compileError("Invalid Lisbon depot");
        drones += data.fleet[i];
        chargers += data.pads[i];
    }
    if (rows.next() != null or drones != 6000 or chargers != 1000) @compileError("Invalid Lisbon allocation");
    break :blk data;
};

fn parseField(text: []const u8) i32 {
    return std.fmt.parseInt(i32, text, 10) catch @compileError("Invalid Lisbon depot field");
}

pub fn fingerprint() u64 {
    var hash = std.hash.Wyhash.init(0);
    hash.update(sites);
    hash.update(@embedFile("data/lisbon/metro.bin"));
    hash.update(@embedFile("data/lisbon/tiles.bin"));
    hash.update(@embedFile("data/lisbon/map.bin"));
    return hash.final();
}

// No local restrictions are modelled yet. Direct legs still use the
// shared wind, repulsion, separation and charging simulation.
pub const Assignment = struct {
    depot: usize,
    distance: f32,

    pub fn init(home: Point) Assignment {
        var best = Assignment{ .depot = 0, .distance = std.math.inf(f32) };
        for (layout.positions, 0..) |hub, i| {
            const distance = hub.distance(home);
            if (distance < best.distance) best = .{ .distance = distance, .depot = i };
        }
        return best;
    }

    pub fn leg(self: Assignment, _: f32, _: bool) Route {
        return .{ .distance = self.distance };
    }
};

test "Lisbon allocates aircraft and chargers by site and flies direct in both directions" {
    const t = std.testing;
    const model = try t.allocator.create(sim.Lisbon);
    defer t.allocator.destroy(model);
    model.* = sim.Lisbon.start();
    var fleet: [names.len]usize = @splat(0);
    for (&model.drones) |*drone| {
        try t.expectEqual(layout.positions[drone.depot], drone.pos);
        try t.expectEqual(fleet[drone.depot] % 2 != 0, drone.split_sjf);
        fleet[drone.depot] += 1;
    }
    try t.expectEqual(layout.fleet, fleet);
    var served: [names.len]usize = @splat(0);
    for (model.homes, model.assignments) |home, assignment| {
        served[assignment.depot] += 1;
        const distance = model.depots[assignment.depot].distance(home);
        for (model.depots) |hub| try t.expect(distance <= hub.distance(home));
        try t.expect(distance > 0 and distance < 2300);
        for ([_]bool{ false, true }) |returning| {
            const route = assignment.leg(120, returning);
            try t.expectEqual(distance, route.distance);
            try t.expect(route.len == 0 and !route.avoid_events);
        }
    }
    for (served, 0..) |stops, i| {
        try t.expect(stops > 0);
        try t.expectEqual(layout.pads[i], model.padsAt(i));
    }
}
