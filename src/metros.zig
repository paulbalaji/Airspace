// Fictional hubs named for nearby places, ordered west to east.
const std = @import("std");
const sim = @import("sim.zig");
const Point = sim.Point;
const Route = @import("traffic.zig").Route;
const hubs = 20;
const Layout = struct {
    positions: [hubs]Point,
    fleet: [hubs]usize,
    pads: [hubs]usize,
};

pub fn names(comptime kind: sim.Kind) [hubs][:0]const u8 {
    return switch (kind) {
        .lisbon => .{
            "Venda Nova", "Alfragide",    "Ajuda",            "Benfica",
            "Carnide",
            "Alcântara",
            "Sete Rios",  "Alto da Faia", "Campo de Ourique", "Campolide",
            "Santos",     "Alvalade",     "Arroios",          "Anjos",
            "Graça",
            "Encarnação",
            "Penha de França",
            "Marvila",
            "Poço do Bispo",
            "Oriente",
        },
        .newyork => .{
            "Hamilton Park", "The Shades",    "West Village", "Seaport",
            "Clinton",       "Alphabet City", "Tudor City",   "Kent Avenue",
            "Lenox Hill",    "Greenpoint",    "Marcy Avenue", "Montrose Avenue",
            "Astoria",       "Sunnyside",     "36th Street",  "Ridgewood",
            "Maspeth",       "Steinway",      "Fresh Pond",   "Glendale",
        },
        .singapore => .{
            "Port",           "Ghim Moh",         "Pasir Panjang 2", "Orchid Village",
            "Commonwealth",   "Alexandra Hill",   "Bukit Merah",     "Tiong Bahru",
            "Toa Payoh West", "Anson",            "Balestier",       "Kampong Java",
            "Sungei Road",    "Woodleigh",        "Bendemeer",       "Kallang Way",
            "Aljunied",       "Upper Paya Lebar", "Geylang East",    "Eunos",
        },
        .sydney => .{
            "Clemton Park", "Five Dock",       "Ashfield",       "Haberfield",
            "Marrickville", "Docks Precinct",  "Stanmore",       "Enmore",
            "Forest Lodge", "Greenwich Point", "Pyrmont",        "Golden Grove",
            "Surry Hills",  "Wynyard",         "Zetland",        "North Sydney",
            "Kirribilli",   "Randwick",        "Bondi Junction", "Ben Buckler",
        },
        .capetown => .{
            "City Centre", "Albertus Street", "Cross Berth",     "District Six",
            "Woodstock",   "Salt River",      "Victoria Road",   "Brickfield Road",
            "Albert Road", "Observatory",     "Lower Main Road", "Anson Street",
            "Rosebank",    "Brooklyn",        "Rugby",           "Park Estate",
            "Ndabeni",     "Hazendal",        "Windermere",      "Pinelands",
        },
        .toronto => .{
            "Swansea",         "Silverthorn",      "Earlscourt",      "Sunnyside",
            "Wallace Emerson", "Briar Hill",       "Little Tibet",    "Hillcrest",
            "Seaton Village",  "Niagara",          "Chinatown",       "Chaplin Estates",
            "Little Tokyo",    "The Danforth",     "Lower Don Lands", "Leaside",
            "The Pocket",      "Danforth Village", "Parkview Hills",  "Danforth East",
        },
        .buenosaires => .{
            "Mataderos",     "Villa Urquiza",   "Villa del Parque", "Villa Santa Rita",
            "Villa Ortúzar",
            "Chacarita",     "Caballito",       "Villa Crespo",     "Palermo Soho",
            "Almagro",       "Avenida Dorrego", "Abasto",           "Boedo",
            "San Cristóbal",
            "La Containera", "Colonia Sola",
            "Constitución",
            "Barrio YPF",    "La Boca",         "Rodrigo Bueno",
        },
        .tokyo => .{
            "Wakabayashi",  "Sasazuka",   "Honcho",   "Nishi-Shinjuku",
            "Shimo-Ochiai", "Udagawacho", "Higashi",  "Sekiguchi",
            "Sengoku",      "Shibaura",   "Atago",    "Otemachi",
            "Harumi",       "Eitai",      "Ryusen",   "Kuramae",
            "Toyosu",       "Tatekawa",   "Shinsuna", "Narihira",
        },
        .barcelona => .{
            "Sant Ildefons",   "Can Serra",     "Centre",        "Sant Ramon",
            "Les Tres Torres",
            "Santa Eulàlia",
            "Sants-Badal",     "Sants",         "Les Corts",     "Galvany",
            "La Clota",
            "França Xica",
            "Gràcia",
            "El Raval",        "El Fort Pienc", "Pati Milagros", "Sant Pere",
            "Sant Andreu",
            "Sant Martí",
            "Sant Adrià Nord",
        },
        else => unreachable,
    };
}

pub fn layout(comptime kind: sim.Kind) Layout {
    @setEvalBranchQuota(100000);
    const sites = @embedFile("data/" ++ @tagName(kind) ++ "/depots.csv");
    var data: Layout = undefined;
    var rows = std.mem.tokenizeScalar(u8, sites, '\n');
    _ = rows.next();
    var drones: usize = 0;
    var chargers: usize = 0;
    for (0..hubs) |i| {
        var cells = std.mem.splitScalar(u8, rows.next().?, ',');
        _ = cells.next(); // OSM type
        _ = cells.next(); // OSM ID
        const x = parseField(cells.next().?);
        const z = parseField(cells.next().?);
        _ = cells.next(); // footprint
        data.positions[i] = .{ .x = @floatFromInt(x), .z = @floatFromInt(z) };
        data.fleet[i] = @intCast(parseField(cells.next().?));
        data.pads[i] = @intCast(parseField(cells.next().?));
        if (cells.next() != null or data.pads[i] == 0 or data.pads[i] > data.fleet[i]) @compileError("Invalid metro depot");
        drones += data.fleet[i];
        chargers += data.pads[i];
    }
    if (rows.next() != null or drones != 6000 or chargers != 1000) @compileError("Invalid metro allocation");
    return data;
}

fn parseField(text: []const u8) i32 {
    return std.fmt.parseInt(i32, text, 10) catch @compileError("Invalid metro depot field");
}

pub fn fingerprint(comptime kind: sim.Kind) u64 {
    const dir = "data/" ++ @tagName(kind) ++ "/";
    var hash = std.hash.Wyhash.init(0);
    inline for (.{ "depots.csv", "metro.bin", "tiles.bin", "map.bin" }) |name| {
        hash.update(@embedFile(dir ++ name));
    }
    return hash.final();
}

// No local restrictions are modelled yet. Direct legs still use the
// shared wind, repulsion, separation and charging simulation.
pub const Assignment = struct {
    depot: usize,
    distance: f32,

    pub fn init(home: Point, depots: *const [hubs]Point) Assignment {
        var best = Assignment{ .depot = 0, .distance = std.math.inf(f32) };
        for (depots, 0..) |hub, i| {
            const distance = hub.distance(home);
            if (distance < best.distance) best = .{ .distance = distance, .depot = i };
        }
        return best;
    }

    pub fn leg(self: Assignment, _: f32, _: bool) Route {
        return .{ .distance = self.distance };
    }
};

test "unrestricted cities allocate aircraft and chargers by site and fly direct in both directions" {
    inline for (std.enums.values(sim.Kind)) |kind| {
        if (comptime !kind.isLondon()) try checkLayout(kind);
    }
}

fn checkLayout(comptime kind: sim.Kind) !void {
    const city = comptime layout(kind);
    const Model = kind.model();
    const t = std.testing;
    const model = try t.allocator.create(Model);
    defer t.allocator.destroy(model);
    model.* = Model.start();
    var fleet: [hubs]usize = @splat(0);
    for (&model.drones) |*drone| {
        try t.expectEqual(city.positions[drone.depot], drone.pos);
        try t.expectEqual(fleet[drone.depot] % 2 != 0, drone.split_sjf);
        fleet[drone.depot] += 1;
    }
    try t.expectEqual(city.fleet, fleet);
    var served: [hubs]usize = @splat(0);
    for (model.homes, model.assignments) |home, assignment| {
        served[assignment.depot] += 1;
        const distance = model.depots[assignment.depot].distance(home);
        for (model.depots) |hub| try t.expect(distance <= hub.distance(home));
        try t.expect(distance > 0 and std.math.isFinite(distance));
        if (kind == .lisbon) try t.expect(distance < 2300);
        for ([_]bool{ false, true }) |returning| {
            const route = assignment.leg(120, returning);
            try t.expectEqual(distance, route.distance);
            try t.expect(route.len == 0 and !route.avoid_events);
        }
    }
    for (served, 0..) |stops, i| {
        try t.expect(stops > 0);
        try t.expectEqual(city.pads[i], model.padsAt(i));
    }
}
