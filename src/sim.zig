const economics = @import("economics.zig");
const traffic = @import("traffic.zig");
const std = @import("std");

pub const Point = struct {
    x: f32,
    z: f32,

    pub fn distance(a: Point, b: Point) f32 {
        const dx = a.x - b.x;
        const dz = a.z - b.z;
        return @sqrt(dx * dx + dz * dz);
    }
};

pub const Purpose = enum { full, sweep };
pub const State = enum { idle, outbound, returning, waiting, charging, grounded };
pub const Policy = enum { fcfs, sjf, llv, split, rate, hrrn };

const speed = 16; // metres per second
const range = 16000; // metres on a full battery
const charge_seconds = 360;
// Thesis chapter 7, 8355.1 W in motion and £55/MWh wholesale electricity.
pub const battery_cost: f32 = 8355.1 * (range / speed) / 3600.0 * 0.000055;

// Synthetic front in map metres. At a fixed point the two shoulders and core
// last 30, 60 and 30 seconds, matching the uniform squall.
pub const Front = struct {
    start: f32,
    metro: bool,
    pub const outer = 3000.0;
    pub const core = 1500.0;
    const pace = 50.0;

    pub fn center(self: Front, elapsed: f32) f32 {
        return (elapsed - self.start) * pace - @as(f32, if (self.metro) 10000 else 6000);
    }

    pub fn end(self: Front) f32 {
        return self.start + @as(f32, if (self.metro) 480 else 240);
    }

    pub fn at(self: Front, x: f32, elapsed: f32) Weather {
        const dx = x - self.center(elapsed);
        if (dx >= -core and dx < core) return .storm;
        if (dx >= -outer and dx < outer) return .breeze;
        return .calm;
    }
};

// Live edits belong to the current clock. The timeline logs them at tick boundaries.
pub const Interventions = struct {
    holds: std.StaticBitSet(32) = .empty,
    front: ?Front = null,
    squall: ?struct { end: f32, previous: Weather } = null,

    // The front overtakes even a downwind aircraft. Each straight leg can
    // therefore cross each edge only once. Carry time into the return leg.
    // A uniform squall has the same phases at every x, so only time
    // advances its forecast. Both events restore the prior preset.
    fn leg(self: *const Interventions, x: f32, east: f32, length: f32, payload: f32, preset: Weather, now: *f32) f32 {
        const end = if (self.front) |f| f.end() else self.squall.?.end;
        const background = if (self.squall) |s| s.previous else preset;
        const drift = if (self.front != null) east else 0;
        var dx = if (self.front) |f| x - f.center(now.*) else (end - now.* - 60) * Front.pace;
        var left = length;
        var energy: f32 = 0;
        for ([_]f32{ Front.outer, Front.core, -Front.core, -Front.outer, -std.math.inf(f32) }, [_]Weather{ .calm, .breeze, .storm, .breeze, .calm }) |edge, wind| {
            if (dx <= edge) continue;
            const velocity = speed + wind.wind() * east;
            const seconds = @min((dx - edge) / (Front.pace - velocity * drift), end - now.*);
            if (seconds <= 0) break;
            const travel = @min(left, velocity * seconds);
            const duration = travel / velocity;
            energy += duration * wind.power(payload);
            now.* += duration;
            left -= travel;
            if (left == 0) return energy;
            dx = edge;
        }
        const remaining = left / (speed + background.wind() * east);
        now.* += remaining;
        return energy + remaining * background.power(payload);
    }

    pub fn toggleStorm(self: *Interventions, weather: *Weather, now: f32) void {
        self.front = null;
        if (self.squall) |event| {
            weather.* = event.previous;
            self.squall = null;
        } else {
            self.squall = .{ .end = now + 120, .previous = weather.* };
            weather.* = .breeze;
        }
    }

    pub fn toggleFront(self: *Interventions, weather: *Weather, now: f32, metro: bool) void {
        if (self.squall != null) self.toggleStorm(weather, now);
        self.front = if (self.front != null) null else .{ .start = now, .metro = metro };
    }

    pub fn advance(self: *Interventions, weather: *Weather, now: f32) void {
        if (self.front) |front| {
            if (now >= front.end()) self.front = null;
        }
        const event = self.squall orelse return;
        const left = event.end - now;
        if (left <= 0) return self.toggleStorm(weather, now);
        weather.* = if (left > 90 or left <= 30) .breeze else .storm;
    }
};

pub const Weather = enum {
    calm,
    breeze,
    storm,

    /// Eastbound wind in metres per second.
    pub fn wind(self: Weather) f32 {
        return switch (self) {
            .calm => 0,
            .breeze => 3,
            .storm => 7,
        };
    }

    fn groundSpeed(self: Weather, from: Point, to: Point, distance: f32) f32 {
        if (distance == 0) return speed;
        return speed + self.wind() * (to.x - from.x) / distance;
    }

    pub fn power(self: Weather, payload: f32) f32 {
        const factor: f32 = switch (self) {
            .calm => 1,
            .breeze => 1.05,
            .storm => 1.25,
        };
        return factor * (1 + 0.15 * payload);
    }
};

// At day scale a single tick of energy can be smaller than one f32 ULP.
pub const Stats = struct {
    delivered: u32 = 0,
    dropped: u32 = 0,
    wait_seconds: f64 = 0,
    delivery_seconds: f64 = 0,
    revenue: f64 = 0,
    evicted_value: f64 = 0,
    energy: f64 = 0,
};

pub const Drone = struct {
    route: traffic.Route = .{},
    payload: f32 = 0,
    dispatched: f32 = 0,
    pos: Point,
    target: Point,
    depot: u8,
    battery: f32 = 1,
    altitude: f32 = 0,
    pulse_start: f32 = -2,
    state: State = .idle,
    split_sjf: bool = false,
    order: Order = undefined,

    pub const pulse_duration = 1.5;

    pub fn signal(self: *Drone, now: f32) void {
        if (now - self.pulse_start >= pulse_duration) self.pulse_start = now;
    }
};

const Order = struct {
    stop: u16 = 0,
    tvf: economics.Tvf,
    tier: economics.Tier,
    package: economics.Package,
    payload: f32,
    destination: Point,
    created: f32,
    transferred: bool = false,
    duration: f32,
    fee: f32,

    fn value(self: Order, arrival: f32) f32 {
        return self.tvf.value(self.fee, arrival - self.created);
    }
};

const Queue = struct {
    const capacity = 40;
    // Include the incoming order in the eviction decision.
    items: [capacity + 1]Order = undefined,
    len: usize = 0,

    fn llvScores(self: *const Queue, now: f32, out: []f32) void {
        const orders = self.items[0..self.len];
        @memset(out, 0);
        var longest: f32 = 0;
        for (orders) |order| longest = @max(longest, order.duration);

        // Both TVFs only decrease. If the longest delay costs nothing,
        // this order contributes zero to every candidate's score.
        var avoided: [capacity + 1]f32 = @splat(0);
        for (orders, 0..) |order, i| {
            const arrival = now + order.duration;
            const value = order.value(arrival);
            if (value == order.value(arrival + longest)) continue;
            for (orders, out, 0..) |candidate, *score, j| {
                if (i == j) continue;
                const loss = value - order.value(arrival + candidate.duration);
                score.* += loss;
                avoided[i] = @max(avoided[i], loss);
            }
        }
        // Keep the original addition order and subtract last for exact f32 ties.
        for (out, 0..) |*score, i| score.* -= avoided[i];
    }

    fn select(self: *const Queue, policy: Policy, now: f32, evict: bool) usize {
        if (policy == .fcfs) return if (evict) self.len - 1 else 0;
        var losses: [capacity + 1]f32 = undefined;
        if (policy == .llv or policy == .split) self.llvScores(now, losses[0..self.len]);
        var selected: usize = 0;
        var best: f32 = undefined;
        for (self.items[0..self.len], 0..) |order, i| {
            const score = switch (policy) {
                .fcfs => unreachable,
                .sjf => order.duration,
                .hrrn => -(now - order.created) / @max(0.25, order.duration),
                .rate => -order.value(now + order.duration) / @max(0.25, 2 * order.duration),
                .split, .llv => losses[i],
            };
            if (i == 0 or (if (evict) score >= best else score < best)) {
                best = score;
                selected = i;
            }
        }
        return selected;
    }

    fn remove(self: *Queue, policy: Policy, now: f32, evict: bool) Order {
        const selected = self.select(policy, now, evict);
        const result = self.items[selected];
        self.len -= 1;
        std.mem.copyForwards(Order, self.items[selected..self.len], self.items[selected + 1 .. self.len + 1]);
        return result;
    }
};

pub const Sim = Fleet(60);
pub const Thesis = Network(30, .thesis);
pub const Metro = Network(6000, .metro);
pub const Lisbon = Network(6000, .lisbon);
// Existing tags are part of the replay wire format. Append new cities at the end.
pub const Kind = enum {
    thesis,
    stress,
    metro,
    lisbon,
    newyork,
    singapore,
    sydney,
    capetown,
    toronto,
    buenosaires,
    tokyo,
    barcelona,

    pub fn isLondon(kind: Kind) bool {
        return switch (kind) {
            .thesis, .stress, .metro => true,
            else => false,
        };
    }

    pub fn label(kind: Kind) [:0]const u8 {
        return switch (kind) {
            .thesis, .stress, .metro => "London",
            .lisbon => "Lisbon",
            .newyork => "New York",
            .singapore => "Singapore",
            .sydney => "Sydney",
            .capetown => "Cape Town",
            .toronto => "Toronto",
            .buenosaires => "Buenos Aires",
            .tokyo => "Tokyo",
            .barcelona => "Barcelona",
        };
    }

    // Replay and CLI tools use the generated IDs without linking every mesh.
    pub fn sweepId(kind: Kind) u64 {
        const id = kind.mapId();
        return if (kind.isLondon()) id else std.hash.Wyhash.hash(id, "direct-battery-v1");
    }

    pub fn mapId(kind: Kind) u64 {
        const ids = @import("data/sweep_ids.zig");
        return switch (kind) {
            .thesis, .stress, .metro => ids.london,
            inline else => |city| @field(ids, @tagName(city)),
        };
    }

    pub fn fingerprint(comptime kind: Kind) u64 {
        return @import("metros.zig").fingerprint(kind);
    }

    pub fn model(comptime kind: Kind) type {
        return switch (kind) {
            .thesis => Thesis,
            .stress => Fleet(3000),
            .metro => Metro,
            else => Network(6000, kind),
        };
    }
};

pub const policies = std.enums.values(Policy);
pub const labels = [_][:0]const u8{ "FCFS", "SJF", "LLV", "Split", "Rate", "HRRN" };

pub fn Fleet(comptime n: usize) type {
    return Network(n, .stress);
}

fn Network(comptime n: usize, comptime mode: Kind) type {
    return struct {
        const Self = @This();
        const space = if (thesis) @import("airspace.zig") else if (metro) @import("metro.zig") else traffic;
        const plan = if (thesis) space.plan else traffic.plan;
        const repulsion = @import("repulsion.zig");
        const Field = repulsion.Field(n);
        pub const kind = mode;
        pub const thesis = kind == .thesis;
        const metros = @import("metros.zig");
        const direct = !kind.isLondon();
        const layout = if (direct) metros.layout(kind) else {};
        pub const metro = kind == .metro or direct;
        // At the same fleet size, London and Lisbon had fewer nearby pairs
        // than five-depot stress. Four lanes paid off later on M5 Pro.
        pub const full_threshold = if (metro) 1024 else repulsion.threshold;
        const scenario = @import("scenario.zig");
        pub const names = switch (kind) {
            .thesis => scenario.campus_names,
            .stress => scenario.names,
            .metro => scenario.metro_names,
            else => metros.names(kind),
        };
        const slots = if (metro) names.len else 5;
        pub const stops = if (metro) 1024 else 128;
        pub const hubs = names.len;
        const per_hub = if (direct) std.mem.max(usize, &layout.fleet) else (n + hubs - 1) / hubs;
        comptime {
            if (hubs > 256 or stops > 65536) @compileError("Scenario exceeds depot or stop index range");
        }
        const Assignment = if (direct) metros.Assignment else @import("metro.zig").Assignment;
        const Dock = struct {
            busy: usize = 0,
            head: usize = 0,
            count: usize = 0,
            line: [per_hub]std.math.IntFittingRange(0, n) = undefined,
        };
        assignments: [if (metro) stops else 0]Assignment = undefined,
        next_launch: f32 = 10,
        stats: [hubs]Stats = @splat(.{}),
        docks: [hubs]Dock = @splat(.{}),
        pads_per_depot: usize = if (metro) per_hub / 6 else (n + 29) / 30,
        weather: Weather = .calm,
        events: Interventions = .{},
        // Earlier direct-route recordings allowed flights beyond battery range.
        enforce_range: bool = direct,
        range_drops: u32 = 0,
        grounded: u32 = 0,
        depots: [slots]Point,
        homes: [stops]Point,
        drones: [n]Drone = undefined,
        queues: [hubs]Queue = @splat(.{}),
        elapsed: f32 = 0,
        delivered: u32 = 0,
        queued: usize = 0,
        requested: u32 = 0,
        sharing: bool = false,
        transfers: u32 = 0,
        transferred_deliveries: u32 = 0,
        dropped: u32 = 0,
        policy: Policy = .fcfs,
        rate: f32 = 30,
        random: std.Random.DefaultPrng = std.Random.DefaultPrng.init(724),
        until_next: f32 = 0,

        pub fn fleetAt(depot: usize) usize {
            return if (direct) layout.fleet[depot] else n / hubs + @as(usize, @intFromBool(depot < n % hubs));
        }

        pub fn padsAt(self: *const Self, depot: usize) usize {
            return if (direct) layout.pads[depot] else self.pads_per_depot;
        }

        pub fn init(depots: [slots]Point, homes: [stops]Point) Self {
            var sim = Self{ .depots = depots, .homes = homes };
            // Keep ID order round-robin even when the depots have unequal fleets.
            var id: usize = 0;
            for (0..per_hub) |round| {
                for (0..hubs) |depot| {
                    if (round >= fleetAt(depot)) continue;
                    sim.drones[id] = .{ .pos = depots[depot], .target = depots[depot], .depot = @intCast(depot), .split_sjf = round % 2 != 0 };
                    id += 1;
                }
            }
            if (metro) for (&sim.assignments, homes) |*entry, home| {
                entry.* = if (direct) .init(home, &sim.depots) else .init(home);
            };
            return sim;
        }

        pub fn start() Self {
            var result = switch (kind) {
                .metro => init(scenario.metro_depots, scenario.metroAddresses()),
                .stress, .thesis => blk: {
                    var locations = scenario.depots;
                    if (thesis) locations[0..2].* = scenario.campuses;
                    break :blk init(locations, scenario.addresses());
                },
                else => init(layout.positions, scenario.decodeAddresses(@embedFile("data/" ++ @tagName(kind) ++ "/metro.bin"))),
            };
            result.rate = if (thesis) 60.0 / 11.0 else if (metro) 3000 else n;
            result.random = std.Random.DefaultPrng.init(42);
            return result;
        }

        pub fn active(self: *const Self) usize {
            var count: usize = 0;
            for (&self.drones) |*drone| {
                if (drone.state == .outbound or drone.state == .returning) count += 1;
            }
            return count;
        }

        pub fn waiting(self: *const Self) usize {
            var count: usize = 0;
            for (&self.docks) |*dock| count += dock.count;
            return count;
        }

        // Only the two-campus experiment shares orders. An accepting campus
        // gets no extra dispatch slot and the original fee clock keeps running.
        fn transfer(self: *Self, from: usize, order: Order) bool {
            const to = 1 - from;
            const queue = &self.queues[to];
            if (order.transferred or self.events.holds.isSet(to) or queue.len != 0 or self.depots[to].distance(order.destination) <= 250) return false;
            for (&self.drones) |*d| {
                if (d.depot == to and d.state == .idle) break;
            } else return false;
            const duration = plan(self.depots[to], order.destination).distance / 10;
            if (!std.math.isFinite(duration)) return false;
            const arrival = @max(self.elapsed, self.next_launch) + duration;
            if (order.value(arrival) <= duration * 2 * battery_cost * speed / range) return false;
            queue.items[0] = order;
            queue.items[0].duration = duration;
            queue.items[0].transferred = true;
            queue.len = 1;
            self.queued += 1;
            self.transfers += 1;
            return true;
        }

        fn request(self: *Self, destination: Point, shipment: economics.Shipment) void {
            var depot: usize = 0;
            var nearest = std.math.inf(f32);
            for (self.depots[0..hubs], 0..) |point, i| {
                const distance = if (thesis) point.distance(destination) else traffic.plan(point, destination).distance;
                if (thesis and distance <= 250) continue;
                if (distance < nearest) {
                    nearest = distance;
                    depot = i;
                }
            }
            if (thesis) nearest = plan(self.depots[depot], destination).distance;
            self.enqueue(destination, shipment, depot, nearest, 0);
        }
        pub fn weatherAt(self: *const Self, x: f32, elapsed: f32) Weather {
            if (self.events.front) |front| {
                if (elapsed < front.end()) return front.at(x, elapsed);
            }
            return self.weather;
        }

        fn enqueue(self: *Self, destination: Point, shipment: economics.Shipment, depot: usize, nearest: f32, stop: usize) void {
            self.requested += 1;
            if (!std.math.isFinite(nearest)) {
                self.dropped += 1;
                return;
            }

            const queue = &self.queues[depot];
            queue.items[queue.len] = .{
                .destination = destination,
                .stop = @intCast(stop),
                .created = self.elapsed,
                .duration = if (thesis) nearest / 10 else nearest / self.weatherAt(self.depots[depot].x, self.elapsed).groundSpeed(self.depots[depot], destination, nearest),
                .payload = shipment.payload,
                .fee = shipment.fee,
                .tvf = shipment.tvf,
                .tier = shipment.tier,
                .package = shipment.package,
            };
            queue.len += 1;
            if (queue.len > Queue.capacity) {
                const evicted = queue.remove(self.policy, self.elapsed, true);
                if (thesis and self.sharing and self.transfer(depot, evicted)) return;
                self.drop(depot, evicted);
            } else self.queued += 1;
        }

        // A turn may neither clip a restriction this tick nor strand the
        // aircraft on the wrong side of one for the remainder of this leg.
        fn clear(a: Point, b: Point, events: bool) bool {
            return if (metro) space.visible(a, b, events) else space.visible(a, b);
        }

        fn steer(field: *const Field, id: usize, drone: *const Drone, next: Point, travel: f32, distance: f32, wind: Weather, dt: f32) ?Point {
            const from = drone.pos;
            const events = drone.route.avoid_events;
            const wall: ?Point = if (direct) null else if (metro) space.nearest(from, events) else space.nearest(from);
            var to = field.steer(id, from, next, travel, wall) orelse return null;
            if (!thesis and wind != .calm) {
                const length = from.distance(to);
                if (length == 0) return null;
                const ratio = wind.groundSpeed(from, to, length) * dt / length;
                to.x = from.x + (to.x - from.x) * ratio;
                to.z = from.z + (to.z - from.z) * ratio;
            }
            // Even against a 7 m/s headwind, preserve the minimum progress
            // used to anticipate temporary closures in metro.Assignment.
            if (metro and to.distance(next) > distance - 6 * dt) return null;
            if (direct) return to;
            // Metro's nearest-edge query already covers a short step, including
            // wind drift. The remaining leg can still cross a restriction.
            const short_clear = metro and wall == null and from.distance(to) < repulsion.influence;
            if (!short_clear and !clear(from, to, events)) return null;
            if (!clear(to, next, events)) return null;
            return to;
        }

        pub const Motion = struct { used: f32, arrived: bool };
        pub fn move(field: ?*const Field, i: usize, drone: *Drone, weather: Weather, elapsed: f32, dt: f32) Motion {
            const next = drone.route.next(drone.target);
            const distance = drone.pos.distance(next);
            const velocity: f32 = if (thesis) 10 else weather.groundSpeed(drone.pos, next, distance);
            const travel = @min(distance, velocity * dt);
            // Flight time determines energy, including slower progress into wind.
            const used = travel / velocity * (speed / @as(f32, range)) * (if (thesis) 1 else weather.power(drone.payload));
            drone.battery = @max(0, drone.battery - used);

            if (travel < distance) {
                const turn = if (field) |f| steer(f, i, drone, next, travel, distance, weather, dt) else null;
                if (turn) |to| {
                    // Signal when at least a tenth of the requested step
                    // goes across the planned leg.
                    const side = (next.x - drone.pos.x) * (to.z - drone.pos.z) - (next.z - drone.pos.z) * (to.x - drone.pos.x);
                    if (@abs(side) >= 0.1 * distance * travel) drone.signal(elapsed);
                    drone.pos = to;
                } else {
                    drone.pos.x += (next.x - drone.pos.x) * travel / distance;
                    drone.pos.z += (next.z - drone.pos.z) * travel / distance;
                }
                return .{ .used = used, .arrived = false };
            }
            drone.pos = next;
            return .{ .used = used, .arrived = !drone.route.advance() };
        }

        // If changed wind or steering spent the reserve, land in place
        // rather than starting a step that could exhaust the pack.
        fn landNow(self: *const Self, d: *const Drone, dt: f32) bool {
            // Even a 2.3 kg payload in a storm uses less than 0.002 packs/s.
            if (!direct or !self.enforce_range or d.battery > dt * 0.002) return false;
            const distance = d.pos.distance(d.target);
            const wind = self.weatherAt(d.pos.x, self.elapsed);
            const velocity = wind.groundSpeed(d.pos, d.target, distance);
            const travel = @min(distance, velocity * dt);
            const needed = travel / velocity * (speed / @as(f32, range)) * wind.power(d.payload);
            if (d.state == .returning and travel == distance) return d.battery < needed;
            return d.battery <= needed;
        }

        fn flight(self: *const Self, field: ?*const Field, i: usize, d: *Drone, dt: f32, results: anytype) Motion {
            if (self.landNow(d, dt)) {
                const available = d.battery;
                d.battery = 0;
                return .{ .used = available, .arrived = false };
            }
            if (@TypeOf(results) != @TypeOf(null)) return results[i].apply(d, self.elapsed);
            return move(field, i, d, self.weatherAt(d.pos.x, self.elapsed), self.elapsed, dt);
        }

        // Each aircraft moves using the position snapshot at the start of the tick.
        // Commit shared counters, arrivals and altitude reservations in ID order.
        const Flights = struct {
            const lanes = repulsion.lanes;
            model: *Self,
            field: ?*const Field,
            dt: f32,
            limit: usize = n,
            results: [n]Motion = undefined,
            fn run(context: *anyopaque, lane: usize) callconv(.c) void {
                const job: *@This() = @ptrCast(@alignCast(context));
                const s = job.model;
                for (lane * job.limit / lanes..(lane + 1) * job.limit / lanes) |i| {
                    const d = &s.drones[i];
                    if (d.state == .outbound or d.state == .returning) job.results[i] = s.flight(job.field, i, d, job.dt, null);
                }
            }
        };

        /// Advance one fixed tick. The caller controls wall-clock playback speed.
        pub fn step(self: *Self, dt: f32) void {
            self.stepWithRepulsion(dt, true);
        }

        /// Disable horizontal steering only. Flight plans and altitude reservations still apply.
        pub fn stepWithRepulsion(self: *Self, dt: f32, enabled: bool) void {
            self.stepInner(dt, true, .full, .{ .repel = enabled }, null);
        }

        // Across independent worlds the caller already occupies the worker pool.
        pub fn stepSerial(self: *Self, dt: f32) void {
            self.stepInner(dt, false, .full, .{}, null);
        }

        /// Policy sweeps discard altitude and pulse history. Never resume
        /// one of these worlds as a replay or use it to audit separation.
        pub fn stepSweep(self: *Self, dt: f32, comptime parallel: bool) void {
            self.stepInner(dt, parallel, .sweep, .{}, null);
        }

        // Keep the bound local to consecutive ticks. Restoring a checkpoint
        // starts a new run and can bring back higher IDs.
        pub const Run = struct {
            state: *Self,
            limit: usize,

            pub fn step(self: *Run, comptime parallel: bool) void {
                self.state.stepInner(0.25, parallel, .full, .{ .prefix = &self.limit }, null);
            }
        };

        pub fn run(self: *Self) Run {
            var limit: usize = n;
            while (limit > 0 and self.drones[limit - 1].state == .idle) limit -= 1;
            return .{ .state = self, .limit = limit };
        }

        pub fn advanceSweep(self: *Self, ticks: usize, comptime parallel: bool) void {
            var limit = self.run().limit;
            for (0..ticks) |_| self.stepInner(0.25, parallel, .sweep, .{ .prefix = &limit }, null);
        }

        // Redirect only new demand. Existing orders keep their original stop
        // and return route when a neighbourhood burst starts or ends.
        pub fn stepMapped(self: *Self, dt: f32, destinations: *const [stops]usize) void {
            self.stepInner(dt, false, .full, .{ .destinations = destinations }, null);
        }

        /// Consume forces for the current tick and collect the next snapshot
        /// during the same ID-ordered pass over the fleet.
        pub fn stepWithForces(self: *Self, comptime purpose: Purpose, dt: f32, field: *const Field, next: anytype) void {
            self.stepInner(dt, false, purpose, .{}, .{ .field = field, .next = next });
        }

        // Resident flight changes legs only at launches, waypoints and arrivals.
        // Keep the CPU in charge of the route, queue and accounting transitions.
        pub fn stepWithMotion(self: *Self, results: anytype, next: anytype, limit: *usize) void {
            self.stepInner(0.25, false, .sweep, .{ .prefix = limit }, .{ .results = results, .next = next });
        }

        fn beginTick(self: *Self, dt: f32, options: StepOptions) void {
            self.elapsed += dt;
            if (self.rate > 0) {
                // Periodic thesis demand, Poisson arrivals for the stress scenario.
                self.until_next -= dt * self.rate / 60;
                const rng = self.random.random();
                while (self.until_next <= 0) {
                    const draw = if (thesis) 0 else rng.uintLessThan(usize, self.homes.len);
                    const stop = if (options.destinations) |map| map[draw] else draw;
                    const home = if (thesis) block: {
                        while (true) {
                            const pt = Point{ .x = 680 + (rng.float(f32) - 0.5) * 4800, .z = -400 + (rng.float(f32) - 0.5) * 3800 };
                            if (!@import("airspace.zig").contains(pt)) break :block pt;
                        }
                    } else self.homes[stop];
                    const shipment = economics.Shipment.generate(rng);
                    if (metro) {
                        const entry = &self.assignments[stop];
                        self.enqueue(home, shipment, entry.depot, entry.leg(self.elapsed, false).distance, stop);
                    } else self.request(home, shipment);
                    self.until_next += if (thesis) 1 else -@log(1 - rng.float(f32));
                }
            }
        }

        fn drop(self: *Self, depot: usize, order: Order) void {
            self.stats[depot].dropped += 1;
            self.stats[depot].evicted_value += order.value(self.elapsed + order.duration) - 2 * order.duration * 0.000055 * 8355.1 / 3600;
            self.dropped += 1;
        }

        fn roundTrip(self: *const Self, origin: Point, order: Order) f32 {
            const dest = order.destination;
            const distance = self.assignments[order.stop].distance;
            if (self.events.front != null or self.events.squall != null) {
                if (distance == 0) return 0;
                var at = self.elapsed;
                const east = (dest.x - origin.x) / distance;
                const loaded = self.events.leg(origin.x, east, distance, order.payload, self.weather, &at);
                const empty = self.events.leg(dest.x, -east, distance, 0, self.weather, &at);
                return (loaded + empty) * (speed / @as(f32, range));
            }
            const outbound = distance / self.weather.groundSpeed(origin, dest, distance);
            const returning = distance / self.weather.groundSpeed(dest, origin, distance);
            return (outbound * self.weather.power(order.payload) + returning * self.weather.power(0)) * (speed / @as(f32, range));
        }

        fn dispatchIdle(self: *Self, drone: *Drone) bool {
            const queue = &self.queues[drone.depot];
            const origin = self.depots[drone.depot];
            const policy: Policy = if (self.policy == .split) (if (drone.split_sjf) .sjf else .llv) else self.policy;
            while (queue.len > 0) {
                const order = queue.remove(policy, self.elapsed, false);
                self.queued -= 1;
                // Recheck wind and scheduled changes at launch. Keep ten
                // percent of a full pack for steering and rounding.
                if (direct and self.enforce_range and self.roundTrip(origin, order) + 0.10 > drone.battery) {
                    self.range_drops += 1;
                    self.drop(drone.depot, order);
                    continue;
                }
                drone.order = order;
                break;
            } else return false;
            drone.target = drone.order.destination;
            drone.state = .outbound;
            drone.pulse_start = -2;
            drone.dispatched = self.elapsed;
            drone.payload = drone.order.payload;
            drone.route = if (metro) self.assignments[drone.order.stop].leg(self.elapsed, false) else plan(origin, drone.target);
            return true;
        }

        fn beginReturn(self: *const Self, drone: *Drone) void {
            drone.state = .returning;
            drone.target = self.depots[drone.depot];
            drone.payload = 0;
            drone.route = if (metro) self.assignments[drone.order.stop].leg(self.elapsed, true) else plan(drone.pos, drone.target);
        }

        // Only launches can extend the non-idle prefix during a Metal run.
        // Include charging and waiting aircraft when seeding it at handoff.
        pub const Launches = struct {
            limit: usize = 0,
            ids: std.StaticBitSet(n) = undefined,
        };

        // Prepare N's dispatches once. Work assigned to an idle aircraft during
        // N can first move at N+1. Keep it idle in the N force snapshot.
        pub fn prepareMotion(self: *Self, next: anytype, launches: *Launches) void {
            const previous = self.elapsed;
            defer self.elapsed = previous;
            self.beginTick(0.25, .{});
            launches.ids = .empty;
            for (&self.drones, 0..) |*d, i| switch (d.state) {
                .idle => {
                    if (self.queued == 0) {
                        if (i >= launches.limit) break;
                        continue;
                    }
                    if (self.queues[d.depot].len == 0) continue;
                    if (!self.dispatchIdle(d)) continue;
                    next.add(i, d, true);
                    launches.ids.set(i);
                    launches.limit = @max(launches.limit, i + 1);
                    d.state = .idle;
                },
                .outbound, .returning => {
                    if (self.landNow(d, 0.25)) {
                        var copy = d.*;
                        copy.state = .grounded;
                        next.add(i, &copy, false);
                        continue;
                    }
                    // Steering is only attempted when travel < distance.
                    // Arrival outcomes for this tick depend solely on the
                    // current waypoint, position and weather.
                    const dest = d.route.next(d.target);
                    const dx = dest.x - d.pos.x;
                    const dz = dest.z - d.pos.z;
                    // Pad the maximum step so borderline arrivals use the exact test.
                    const bound = (speed + 7) * @as(f32, 0.25) + 1;
                    if (dx * dx + dz * dz > bound * bound) continue;
                    const distance = d.pos.distance(dest);
                    const travel = @min(distance, self.weatherAt(d.pos.x, self.elapsed).groundSpeed(d.pos, dest, distance) * 0.25);
                    if (travel < distance) continue;
                    var copy = d.*;
                    if (!copy.route.advance()) {
                        if (copy.state == .outbound) {
                            self.beginReturn(&copy);
                        } else copy.state = .waiting;
                    }
                    next.add(i, &copy, false);
                },
                else => {},
            };
        }

        pub fn finishMotion(self: *Self, results: anytype, next: anytype, launches: *Launches) void {
            self.stepInner(0.25, false, .sweep, .{ .prefix = &launches.limit }, .{ .results = results, .next = next, .launched = &launches.ids });
        }

        const StepOptions = struct {
            repel: bool = true,
            destinations: ?*const [stops]usize = null,
            prefix: ?*usize = null,
        };

        fn stepInner(self: *Self, dt: f32, comptime parallel: bool, comptime purpose: Purpose, options: StepOptions, batch: anytype) void {
            if (dt <= 0) return;
            const staged = @TypeOf(batch) != @TypeOf(null) and @hasField(@TypeOf(batch), "launched");
            if (staged) self.elapsed += dt else self.beginTick(dt, options);

            var launch: [hubs]bool = @splat(!thesis);
            if (thesis and self.elapsed >= self.next_launch) {
                launch = @splat(true);
                self.next_launch += 10;
            }
            // Reservations expire at the tick boundary. Keep them out of replay checkpoints.
            const external = @TypeOf(batch) != @TypeOf(null);
            const resident = external and @hasField(@TypeOf(batch), "results");
            var local: Field = undefined;
            const limit = if (options.prefix) |end| end.* else n;
            const cutoff = if (purpose == .full) full_threshold else repulsion.threshold;
            if (!external and options.repel) local.buildFor(self.drones[0..limit], if (parallel) cutoff else null);
            const field: ?*const Field = if (external and !resident) batch.field else if (options.repel) &local else null;
            var flights = Flights{ .model = self, .field = field, .dt = dt, .limit = limit };
            const distribute = parallel and @import("builtin").os.tag == .macos and n >= repulsion.threshold and
                (if (field) |f| f.parallel else self.active() >= repulsion.threshold);
            if (distribute) repulsion.dispatch(&flights, Flights.run);
            var grid: traffic.Grid(n) = undefined;
            if (purpose == .full) grid.reset();
            for (&self.drones, 0..) |*drone, i| {
                const dock = &self.docks[drone.depot];
                const stats = &self.stats[drone.depot];
                const before = drone.state;
                switch (before) {
                    .idle => {
                        if (staged) {
                            if (i >= limit) break;
                            if (!batch.launched.isSet(i)) continue;
                            drone.state = .outbound;
                        } else {
                            const queue = &self.queues[drone.depot];
                            if (queue.len == 0) {
                                if (i >= limit and self.queued == 0) break;
                                continue;
                            }
                            if (purpose == .full and self.events.holds.isSet(drone.depot)) continue;
                            if (thesis) {
                                if (!launch[drone.depot]) continue;
                                launch[drone.depot] = false;
                            }
                            if (!self.dispatchIdle(drone)) continue;
                            if (options.prefix) |end| end.* = @max(limit, i + 1);
                        }
                    },
                    .charging => {
                        drone.battery = @min(1, drone.battery + dt / charge_seconds);
                        if (drone.battery == 1) {
                            drone.state = .idle;
                            dock.busy -= 1;
                        }
                    },
                    .waiting, .grounded => {},
                    .outbound, .returning => {
                        const motion = if (distribute)
                            flights.results[i]
                        else
                            self.flight(field, i, drone, dt, if (resident) batch.results else null);
                        stats.energy += motion.used;
                        if (direct and self.enforce_range and drone.battery == 0 and !motion.arrived) {
                            if (before == .outbound) self.drop(drone.depot, drone.order);
                            self.grounded += 1;
                            drone.state = .grounded;
                            drone.altitude = 0;
                        } else if (motion.arrived) {
                            if (drone.state == .outbound) {
                                const duration = self.elapsed - drone.order.created;
                                const value = drone.order.value(self.elapsed);
                                stats.delivered += 1;
                                stats.wait_seconds += drone.dispatched - drone.order.created;
                                stats.delivery_seconds += duration;
                                stats.revenue += value;
                                self.delivered += 1;
                                if (drone.order.transferred) self.transferred_deliveries += 1;
                                self.beginReturn(drone);
                            } else {
                                drone.altitude = 0;
                                if (thesis) {
                                    drone.state = .idle;
                                    drone.battery = 1;
                                } else if (drone.battery < 1) {
                                    drone.state = .waiting;
                                    dock.line[(dock.head + dock.count) % per_hub] = @intCast(i);
                                    dock.count += 1;
                                } else drone.state = .idle;
                            }
                        }
                    },
                }
                if (drone.state == .outbound or drone.state == .returning) {
                    if (purpose == .full) {
                        const altitude = grid.reserve(drone.pos, drone.state == .returning, i, drone.altitude);
                        if (before == drone.state and altitude != drone.altitude) drone.signal(self.elapsed);
                        drone.altitude = altitude;
                    }
                    if (external and !resident) batch.next.add(i, drone);
                }
                if (resident) {
                    const launched = before == .idle and drone.state == .outbound;
                    const flew = before == .outbound or before == .returning;
                    if (launched or (flew and (drone.state != before or batch.results[i].advanced())))
                        batch.next.add(i, drone, launched);
                }
            }
            // Admit only after all arrivals and completions, preserving FIFO order.
            for (&self.docks, 0..) |*dock, depot| {
                while (dock.count > 0 and dock.busy < self.padsAt(depot)) {
                    self.drones[dock.line[dock.head]].state = .charging;
                    dock.head = (dock.head + 1) % per_hub;
                    dock.count -= 1;
                    dock.busy += 1;
                }
            }
            if (!thesis) self.events.advance(&self.weather, self.elapsed);
        }
    };
}

const base = Point{ .x = 0, .z = 0 };
const address = Point{ .x = 160, .z = 0 };

test "delivery recorded once, then return and recharge" {
    var sim = Sim.init(@splat(base), @splat(address));
    sim.rate = 0;
    sim.request(address, .{ .fee = 10, .payload = 0 });
    sim.step(1);
    try std.testing.expectEqual(1, sim.active());
    for (0..10) |_| sim.step(1);
    try std.testing.expectEqual(1, sim.delivered);
    try std.testing.expectEqual(11, sim.stats[0].delivery_seconds);
    try std.testing.expectEqual(State.returning, sim.drones[0].state);
    try std.testing.expectEqual(address, sim.drones[0].pos);
    for (0..10) |_| sim.step(1);
    try std.testing.expectEqual(State.charging, sim.drones[0].state);
    try std.testing.expectEqual(base, sim.drones[0].pos);
    try std.testing.expectApproxEqAbs(0.98, sim.drones[0].battery, 0.00001);
    for (0..8) |_| sim.step(1);
    try std.testing.expectEqual(State.idle, sim.drones[0].state);
    try std.testing.expectEqual(1, sim.drones[0].battery);
    try std.testing.expectEqual(1, sim.delivered);
}

test "external forces collect next-tick flights from launch through landing in ID order" {
    const Snapshot = struct {
        count: usize = 0,
        ids: [2]usize = undefined,
        targets: [2]Point = undefined,

        pub fn add(self: *@This(), id: usize, drone: *const Drone) void {
            self.ids[self.count] = id;
            self.targets[self.count] = drone.target;
            self.count += 1;
        }
    };
    var s = Sim.init(@splat(base), @splat(address));
    s.rate = 0;
    for (0..2) |_| s.request(address, .{ .fee = 10, .payload = 0 });
    var control = s;
    for (0..21) |tick| {
        var field: Sim.Field = undefined;
        field.buildFor(&s.drones, null);
        var next = Snapshot{};
        s.stepWithForces(.full, 1, &field, &next);
        control.stepSerial(1);
        try std.testing.expectEqualDeep(control.stats, s.stats);
        try std.testing.expectEqual(control.active(), next.count);
        if (tick == 20) {
            try std.testing.expectEqual(0, next.count);
        } else {
            try std.testing.expectEqualSlices(usize, &.{ 0, Sim.hubs }, next.ids[0..next.count]);
            for (next.targets) |target| try std.testing.expectEqual(if (tick < 10) address else base, target);
        }
    }
}

test "FCFS picks oldest, SJF shortest, LLV highest avoided loss" {
    var sim = Sim.init(@splat(base), @splat(address));
    sim.request(.{ .x = 320, .z = 0 }, .{ .fee = 4, .payload = 0 });
    sim.request(address, .{ .fee = 5, .payload = 0 });
    sim.request(.{ .x = 240, .z = 0 }, .{ .fee = 16, .payload = 0 });
    for ([_]Policy{ .fcfs, .sjf, .llv }, [_]f32{ 4, 5, 16 }) |policy, fee| {
        var queue = sim.queues[0];
        try std.testing.expectEqual(fee, queue.remove(policy, 335, false).fee);
    }
}

test "LLV matches pairwise losses at value boundaries, including the incoming order" {
    var network = Sim.init(@splat(base), @splat(address));
    for (0..Queue.capacity) |i| {
        network.request(.{ .x = @floatFromInt((i + 1) * 16), .z = 0 }, .{
            .fee = @as(f32, @floatFromInt(i + 1)) / 3,
            .tvf = if (i % 2 == 0) .stepwise else .halvening,
            .payload = 0,
        });
    }
    const queue = &network.queues[0];
    queue.items[queue.len] = queue.items[0];
    queue.len += 1;
    var scores: [Queue.capacity + 1]f32 = undefined;
    for ([_]f32{ 0, 320, 1760, 3560, 3600 }) |now| {
        queue.llvScores(now, &scores);
        for (queue.items, scores, 0..) |order, score, i| {
            var lost: f32 = 0;
            var longest: f32 = 0;
            for (queue.items, 0..) |other, j| {
                if (i == j) continue;
                const arrival = now + other.duration;
                lost += other.value(arrival) - other.value(arrival + order.duration);
                longest = @max(longest, other.duration);
            }
            const arrival = now + order.duration;
            const avoided = order.value(arrival) - order.value(arrival + longest);
            try std.testing.expectEqual(lost - avoided, score);
        }
    }
    try std.testing.expectEqual(0, queue.select(.llv, 0, false));
    try std.testing.expectEqual(Queue.capacity, queue.select(.split, 0, true));
}

test "overflow retains earlier ties and admits shorter orders under SJF" {
    var sim = Sim.init(@splat(base), @splat(address));
    for (0..Queue.capacity) |_| sim.request(address, .{ .fee = 4, .payload = 0 });
    sim.request(base, .{ .fee = 5, .payload = 0 });
    try std.testing.expectEqual(4, sim.queues[0].items[Queue.capacity - 1].fee);
    sim.policy = .sjf;
    sim.request(base, .{ .fee = 6, .payload = 0 });
    try std.testing.expectEqual(6, sim.queues[0].items[Queue.capacity - 1].fee);
    try std.testing.expectEqual(2, sim.dropped);
    try std.testing.expectEqual(Queue.capacity, sim.queued);
}

test "seeded arrivals replay and all orders are accounted for" {
    var a = Sim.init(@splat(base), @splat(address));
    a.depots[3] = .{ .x = 80, .z = 0 };
    a.rate = 90;
    var b = a;
    for (0..1200) |_| {
        a.step(0.25);
        b.step(0.25);
    }
    try std.testing.expect(a.delivered > 0);
    try std.testing.expectEqualDeep(a.stats, b.stats);
    try std.testing.expectEqual(a.requested, b.requested);
    var pending = a.queued;
    for (a.drones) |drone| {
        if (drone.state != .idle) try std.testing.expectEqual(3, drone.depot);
        if (drone.state == .outbound) pending += 1;
    }
    try std.testing.expectEqual(@as(usize, a.requested), pending + a.delivered + a.dropped);
}

test "wind changes speed and payload raises outbound energy only" {
    var sim = Sim.init(@splat(base), @splat(address));
    sim.rate = 0;
    sim.weather = .storm;
    sim.request(address, .{ .fee = 10, .payload = 2 });
    sim.request(address, .{ .fee = 10, .payload = 0 });
    sim.step(1);
    sim.step(1);
    try std.testing.expectEqual(23, sim.drones[0].pos.x);
    try std.testing.expect(sim.drones[0].battery < sim.drones[5].battery);
    for (0..6) |_| sim.step(1);
    try std.testing.expectEqual(2, sim.delivered);
    try std.testing.expectEqual(0, sim.drones[0].payload);
    sim.step(1);
    try std.testing.expectEqual(151, sim.drones[0].pos.x);
    try std.testing.expectEqual(20, sim.stats[0].revenue);
    try std.testing.expectEqual(16, sim.stats[0].delivery_seconds);
    try std.testing.expectEqual(2, sim.stats[0].wait_seconds);
    const consumed = (1 - sim.drones[0].battery) + (1 - sim.drones[5].battery);
    try std.testing.expectApproxEqAbs(consumed, sim.stats[0].energy, 0.00001);
}

test "single charging pad admits waiting drones in arrival order" {
    var sim = Sim.init(@splat(base), @splat(address));
    sim.rate = 0;
    sim.pads_per_depot = 1;
    sim.request(address, .{ .fee = 10, .payload = 0 });
    sim.request(address, .{ .fee = 10, .payload = 0 });
    sim.request(address, .{ .fee = 10, .payload = 0 });
    for (0..21) |_| sim.step(1);
    try std.testing.expectEqual(2, sim.waiting());
    try std.testing.expectEqual(State.charging, sim.drones[0].state);
    for (0..8) |_| sim.step(1);
    try std.testing.expectEqual(1, sim.waiting());
    try std.testing.expectEqual(State.charging, sim.drones[5].state);
    try std.testing.expectEqual(State.waiting, sim.drones[10].state);
    try std.testing.expectApproxEqAbs(0.98, sim.drones[10].battery, 0.00001);
    for (0..16) |_| sim.step(1);
    try std.testing.expectEqual(0, sim.waiting());
    try std.testing.expectEqual(0, sim.docks[0].busy);
    try std.testing.expectEqual(State.idle, sim.drones[10].state);
}

test "every London destination fits a round trip under worst-case wind and payload" {
    const london = @import("scenario.zig");
    const worst = Weather.storm;
    const min_speed = speed - worst.wind();
    for (london.addresses()) |home| {
        var nearest = std.math.inf(f32);
        var hub: Point = undefined;
        for (london.depots) |depot| {
            const distance = traffic.plan(depot, home).distance;
            if (distance < nearest) {
                nearest = distance;
                hub = depot;
            }
        }
        try std.testing.expect(std.math.isFinite(nearest));
        const back = traffic.plan(home, hub).distance;
        const energy = (nearest * worst.power(2.3) + back * worst.power(0)) * speed / min_speed / range;
        try std.testing.expect(energy < 1);
    }
}

test "rate favours revenue density, HRRN favours relative waiting time" {
    var s = Sim.init(@splat(base), @splat(address));
    s.request(.{ .x = 320, .z = 0 }, .{ .fee = 4, .payload = 0 });
    s.elapsed = 90;
    s.request(address, .{ .fee = 6, .payload = 0 });
    var q = s.queues[0];
    try std.testing.expectEqual(6, q.remove(.rate, 100, false).fee);
    try std.testing.expectEqual(4, s.queues[0].remove(.hrrn, 100, false).fee);
}

test "blocked delivery is rejected before dispatch" {
    var s = Sim.init(@splat(base), @splat(address));
    s.request(traffic.zone.min, .{ .fee = 10, .payload = 0 });
    try std.testing.expectEqual(1, s.dropped);
    try std.testing.expectEqual(0, s.queued);
}

test "overflow changes campus once, keeps age, and counts against normal launch slots" {
    var s = Thesis.start();
    s.sharing = true;
    s.rate = 0;
    const home = Point{ .x = 900, .z = -1700 };
    for (0..Queue.capacity) |_| s.request(home, .{ .fee = 5, .payload = 1 });
    s.elapsed = 5;
    s.request(home, .{ .fee = 6, .payload = 1 });
    try std.testing.expectEqual(41, s.queued);
    try std.testing.expectEqual(1, s.transfers);
    const shared = s.queues[1].items[0];
    try std.testing.expectEqual(5, shared.created);
    try std.testing.expect(shared.duration > s.queues[0].items[0].duration);
    s.request(home, .{ .fee = 7, .payload = 1 });
    try std.testing.expectEqual(1, s.dropped);
    for (0..20) |_| s.step(0.25);
    try std.testing.expectEqual(2, s.active());
    try std.testing.expect(s.drones[1].order.transferred);
    for (0..2000) |_| s.step(0.25);
    try std.testing.expectEqual(1, s.transferred_deliveries);
    try std.testing.expectEqual(5, s.stats[1].wait_seconds);
}

test "sharing needs idle aircraft, a viable fee and an eligible destination" {
    var s = Thesis.start();
    const home = Point{ .x = 900, .z = -1700 };
    s.request(home, .{ .fee = 5, .payload = 1 });
    var order = s.queues[0].items[0];
    order.transferred = true;
    try std.testing.expect(!s.transfer(0, order));
    order.transferred = false;
    s.elapsed = 3600;
    try std.testing.expect(!s.transfer(0, order));
    s.elapsed = 0;
    for (&s.drones) |*d| d.state = .returning;
    try std.testing.expect(!s.transfer(0, order));
    try std.testing.expectEqual(0, s.transfers);
}

test "opposing aircraft steer in the model, pulse, and return to their routes" {
    const p = @import("scenario.zig").p;
    var s = Sim.init(@splat(base), @splat(address));
    s.rate = 0;
    for ([_]f32{ -1, 1 }, 0..) |side, id| {
        s.drones[id] = .{ .depot = @intCast(id), .state = .outbound, .pos = p(side * 28, 0), .target = p(-side * 120, 0) };
    }
    var straight = s;
    var separated = false;
    for (0..30) |_| {
        straight.stepWithRepulsion(0.25, false);
        const left = straight.drones[0];
        const right = straight.drones[1];
        try std.testing.expectEqual(0, left.pos.z);
        try std.testing.expectEqual(0, right.pos.z);
        if (left.pos.distance(right.pos) < traffic.separation) {
            try std.testing.expect(left.altitude != right.altitude);
            separated = true;
        }
        s.step(0.25);
        const a = s.drones[0];
        const b = s.drones[1];
        try std.testing.expect(a.pos.distance(b.pos) > traffic.separation);
        try std.testing.expectEqual(a.altitude, b.altitude);
        if (s.elapsed == 2) {
            try std.testing.expect(a.pos.z > 4 and b.pos.z < -4);
            try std.testing.expect(a.pulse_start > 0 and b.pulse_start > 0);
        }
    }
    try std.testing.expect(separated);
    try std.testing.expect(s.drones[0].pos.x > 70 and @abs(s.drones[0].pos.z) < 5);
    try std.testing.expect(s.elapsed - s.drones[0].pulse_start > Drone.pulse_duration);
}

test "switching horizontal steering preserves the incoming order stream" {
    var on = Sim.start();
    var off = on;
    for (0..1200) |_| {
        on.step(0.25);
        off.stepWithRepulsion(0.25, false);
        try std.testing.expectEqual(on.requested, off.requested);
        try std.testing.expectEqual(on.until_next, off.until_next);
        try std.testing.expectEqualDeep(on.random, off.random);
    }
    try std.testing.expect(on.requested > 0);
}

test "Metro checks both the rejoin and a long turn past a temporary closure" {
    const p = @import("scenario.zig").p;
    const Model = Network(2, .metro);
    const next = p(4500, -3400);
    var pair = [_]Drone{
        .{ .depot = 0, .state = .outbound, .pos = p(3100, -3400), .target = next },
        .{ .depot = 0, .state = .outbound, .pos = p(3100, -3390), .target = next },
    };
    var field: Model.Field = undefined;
    field.build(&pair);
    const d = &pair[0];
    try std.testing.expect(Model.space.nearest(d.pos, true) == null);
    for ([_]f32{ 4, 700 }) |travel| {
        d.route.avoid_events = false;
        const to = Model.steer(&field, 0, d, next, travel, d.pos.distance(next), .calm, travel / speed).?;
        try std.testing.expectEqual(travel < 32, Model.space.visible(d.pos, to, true));
        try std.testing.expectEqual(travel >= 32, Model.space.visible(to, next, true));
        d.route.avoid_events = true;
        try std.testing.expect(Model.steer(&field, 0, d, next, travel, d.pos.distance(next), .calm, travel / speed) == null);
    }
}

test "flight partitions cover uneven ranges, including aircraft already at a waypoint" {
    const Model = Fleet(7);
    const repulsion = @import("repulsion.zig");
    var s = Model.init(@splat(base), @splat(address));
    for (&s.drones) |*d| {
        d.state = .returning;
        d.target = address;
    }
    s.drones[0].route.len = 1;
    s.drones[0].route.waypoints[0] = base;
    s.drones[2].state = .idle;
    s.drones[6].target = base;

    var field: Model.Field = undefined;
    field.build(&s.drones);
    var flights = Model.Flights{ .model = &s, .field = &field, .dt = 0.25 };
    repulsion.dispatch(&flights, Model.Flights.run);
    try std.testing.expectEqual(1, s.drones[0].route.index);
    try std.testing.expect(!flights.results[0].arrived);
    try std.testing.expectEqual(base, s.drones[2].pos);
    for ([_]usize{ 1, 3, 4, 5 }) |i| try std.testing.expect(s.drones[i].battery < 1);
    try std.testing.expect(flights.results[6].arrived);
    try std.testing.expectEqual(0, flights.results[6].used);
}

test "small flight energy debits survive a long run" {
    var sim = Sim.init(@splat(base), @splat(address));
    sim.rate = 0;
    sim.request(address, .{ .fee = 10, .payload = 0 });
    sim.step(0.25);
    var fresh = sim;
    sim.stats[0].energy = 16384;
    for (0..8) |_| {
        fresh.step(0.25);
        sim.step(0.25);
    }
    try std.testing.expect(fresh.stats[0].energy > 0);
    try std.testing.expectApproxEqAbs(fresh.stats[0].energy, sim.stats[0].energy - 16384, 1e-9);
}

test "sweep advances through idle gaps and resumes waiting and charging drones" {
    var s = Sim.init(@splat(base), @splat(address));
    s.rate = 0;
    s.pads_per_depot = 1;
    // All three orders go to depot zero. Their drone IDs are separated by
    // idle aircraft, and simultaneous returns queue for the one pad.
    for (0..3) |_| s.request(address, .{ .fee = 10, .payload = 0 });
    var reference = s;
    for ([_]usize{ 2, 79, 4, 90 }, 0..) |ticks, phase| {
        s.advanceSweep(ticks, false);
        for (0..ticks) |_| reference.stepSweep(0.25, false);
        try std.testing.expectEqualDeep(reference.stats, s.stats);
        try std.testing.expectEqual(reference.queued, s.queued);
        try std.testing.expectEqual(reference.waiting(), s.waiting());
        try std.testing.expectEqual(reference.requested, s.requested);
        try std.testing.expectEqualDeep(reference.random, s.random);
        for (&s.drones, &reference.drones) |*actual, *expected| {
            try std.testing.expectEqual(expected.state, actual.state);
            try std.testing.expectEqual(expected.pos, actual.pos);
            try std.testing.expectEqual(expected.battery, actual.battery);
        }
        if (phase == 0) try std.testing.expectEqual(3, s.active());
        if (phase == 1) try std.testing.expectEqual(2, s.waiting());
        if (phase == 2) {
            // New arrivals after a CPU handoff must still find idle IDs.
            s.rate = 60;
            reference.rate = s.rate;
        }
    }
}

test "full replay expands past idle gaps and resumes charging without losing separation" {
    var s = Sim.init(@splat(base), @splat(address));
    s.rate = 0;
    var run = s.run();
    try std.testing.expectEqual(0, run.limit);
    for (0..3) |_| s.request(address, .{ .fee = 10, .payload = 0 });
    var reference = s;
    for (0..100) |tick| {
        if (tick == 82) {
            // Flights have ended. The last drone is waiting for a pad.
            try std.testing.expectEqual(0, s.active());
            run = s.run();
            try std.testing.expectEqual(2 * Sim.hubs + 1, run.limit);
        }
        reference.step(0.25);
        run.step(false);
        for (&s.drones, &reference.drones) |*d, *other| {
            try std.testing.expectEqual(other.state, d.state);
            try std.testing.expectEqual(other.pos, d.pos);
            try std.testing.expectEqual(other.altitude, d.altitude);
            try std.testing.expectEqual(other.pulse_start, d.pulse_start);
            try std.testing.expectEqual(other.battery, d.battery);
        }
    }
}

test "a held depot completes airborne work and charging, then drains its backlog" {
    var s = Sim.init(@splat(base), @splat(address));
    s.rate = 0;
    s.request(address, .{ .fee = 10, .payload = 0 });
    s.step(1);
    s.events.holds.set(0);
    for (0..Queue.capacity + 1) |_| s.request(address, .{ .fee = 10, .payload = 0 });
    for (0..29) |_| s.step(1);
    try std.testing.expectEqual(1, s.delivered);
    try std.testing.expectEqual(1, s.dropped);
    try std.testing.expectEqual(Queue.capacity, s.queued);
    try std.testing.expectEqual(State.idle, s.drones[0].state);
    try std.testing.expectEqual(0, s.active());
    s.events.holds.unset(0);
    s.step(1);
    try std.testing.expectEqual(Sim.fleetAt(0), s.active());
    try std.testing.expectEqual(s.requested, s.delivered + s.dropped + s.queued + s.active());
}

test "direct dispatch rechecks wind, drops an infeasible load and launches the next one" {
    const t = std.testing;
    const s = try t.allocator.create(Lisbon);
    defer t.allocator.destroy(s);
    const home = Point{ .x = 4550, .z = 0 };
    s.* = Lisbon.init(@splat(base), @splat(home));
    s.rate = 0;
    s.enqueue(home, .{ .payload = 2.3, .fee = 10 }, 0, 4550, 0);
    s.enqueue(home, .{ .payload = 0, .fee = 12 }, 0, 4550, 0);
    s.weather = .storm;
    s.stepSerial(0.25);
    try t.expectEqual(2, s.requested);
    try t.expectEqual(1, s.dropped);
    try t.expectEqual(1, s.stats[0].dropped);
    try t.expectEqual(1, s.range_drops);
    try t.expectEqual(0, s.queued);
    try t.expectEqual(1, s.active());
    try t.expectEqual(0, s.drones[0].payload);
    try t.expectEqual(0, s.stats[0].energy);
}

test "direct flights unable to cover another step land in place, except a reachable pad" {
    const t = std.testing;
    const s = try t.allocator.create(Lisbon);
    defer t.allocator.destroy(s);
    s.* = Lisbon.init(@splat(base), @splat(address));
    s.rate = 0;
    for (0..3) |_| s.enqueue(address, .{ .payload = 0, .fee = 10 }, 0, 160, 0);
    s.stepSerial(0.25);
    const outbound = &s.drones[0];
    const returning = &s.drones[Lisbon.hubs];
    const landing = &s.drones[2 * Lisbon.hubs];
    outbound.battery = 0.00028;
    returning.battery = 0.00028;
    returning.pos = address;
    s.beginReturn(returning);
    landing.pos = .{ .x = 2.25, .z = 0 };
    landing.battery = 0.25 * @as(f32, 0.001) * Weather.storm.power(0);
    s.beginReturn(landing);
    s.weather = .storm;
    s.stepSerial(0.25);
    try t.expectEqual(2, s.grounded);
    try t.expectEqual(State.grounded, outbound.state);
    try t.expectEqual(State.grounded, returning.state);
    try t.expectEqual(State.charging, landing.state);
    try t.expectEqual(0, landing.battery);
    try t.expectEqual(0, s.active());
    try t.expectEqual(1, s.dropped);
    try t.expectEqual(1, s.stats[0].dropped);
    try t.expectEqual(0, s.delivered);
    const energy = s.stats[0].energy;
    s.stepSerial(0.25);
    try t.expectEqual(energy, s.stats[0].energy);
    try t.expectEqual(base, outbound.pos);
    try t.expectEqual(address, returning.pos);
    try t.expectEqual(0, returning.altitude);
    try t.expectEqual(0, outbound.battery);
}

test "front crosses each fixed stop with the same exposure as a squall" {
    const f = Front{ .start = 150, .metro = true };
    var model = Fleet(60).start();
    model.events.front = f;
    for ([_]f32{ -7000, 0, 10999 }) |x| {
        var counts: [3]usize = @splat(0);
        for (1..1921) |tick| {
            const weather = model.weatherAt(x, f.start + 0.25 * @as(f32, @floatFromInt(tick)));
            counts[@backingInt(weather)] += 1;
        }
        try std.testing.expectEqual([_]usize{ 1440, 240, 240 }, counts);
    }
    model.weather = .storm;
    try std.testing.expectEqual(Weather.storm, model.weatherAt(0, f.end()));
}

test "front forecast follows loaded and empty legs across weather boundaries" {
    const f = Front{ .start = 0, .metro = true };
    // Compare continuous crossings with the existing quarter-second movement.
    for ([_]f32{ 0, 135, 290, 470 }) |launch| {
        for ([_]f32{ -1, 0, 1 }) |east| {
            const origin = Point{ .x = -1300 * east, .z = 0 };
            const stop = Point{ .x = 1300 * east, .z = if (east == 0) 2600 else 0 };
            var at = launch;
            var tick = launch;
            var d = Drone{ .pos = origin, .target = stop, .depot = 0, .state = .outbound, .payload = 2 };
            for ([_]f32{ east, -east }) |direction| {
                const events = Interventions{ .front = f };
                const expected = events.leg(d.pos.x, direction, 2600, d.payload, .storm, &at);
                const start = d.battery;
                while (true) {
                    tick += 0.25;
                    const wind = if (tick < f.end()) f.at(d.pos.x, tick) else Weather.storm;
                    if (Lisbon.move(null, 0, &d, wind, tick, 0.25).arrived) break;
                }
                try std.testing.expectApproxEqAbs(expected / 1000, start - d.battery, 0.001);
                try std.testing.expectApproxEqAbs(at, tick, 1);
                d.state = .returning;
                d.target = origin;
                d.payload = 0;
            }
        }
    }
}

test "uniform squall forecast uses its clearing time and the previous preset" {
    var events = Interventions{};
    var wind = Weather.calm;
    events.toggleStorm(&wind, 10);
    var at: f32 = 10;
    // Northbound for 100 seconds, then south for 100. No projected wind.
    const loaded = events.leg(1000, 0, 1600, 2, wind, &at);
    const empty = events.leg(1000, 0, 1600, 0, wind, &at);
    try std.testing.expectApproxEqAbs(@as(f32, (40 * 1.05 + 60 * 1.25) * 1.3), loaded, 0.001);
    try std.testing.expectApproxEqAbs(@as(f32, 20 * 1.05 + 80), empty, 0.001);
    try std.testing.expectEqual(210, at);
}
