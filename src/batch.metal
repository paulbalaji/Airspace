#include <metal_stdlib>
using namespace metal;
#pragma clang fp contract(off)

struct Track {
    float2 pos, dir;
    float remaining;
    uint next, hash, id;
};

struct Raw {
    float2 pos, dest;
    uint id, pad;
};

struct Input {
    uint heads[16385];
    Track tracks[6000];
#if !FLIGHT
    Raw raw[6000];
#endif
    uint count, pad;
    Track unsorted[6000];
};
#if FLIGHT
static_assert(sizeof(Input) == 449552, "Check flight input size in batch.zig");
#endif

// The Zig field reserves 16 bytes per world for metadata and alignment.
constant uint forceStride = 6001;

#if FLIGHT
struct Agent {
    float2 pos, dest;
    float battery, payload;
    uint stage, id;
};

struct Batch {
    uint count;
    float wind, factor;
    uint active, front;
    float center;
    Agent changes[6000];
    ushort ids[6000], inverse[6000];
};

struct Sample {
    float2 pos;
    float battery, used;
    uint flags, pad;
};

// See metal_geometry.zig. One bit per edge, in planner order.
struct Axis {
    uint4 near[128], starts[128], ends[128];
};

struct Geometry {
    float4 edges[128];
    uint4 permanent;
    Axis x, z;
};
void move(float4 force, float distance, device Agent &agent, device const Batch &batch,
          device Sample &record, constant Geometry &map);

void arrive(device Agent &a, device Sample &record, float battery, float used) {
    const uint flags = (a.stage << 8) | ((a.stage & 4) ? 1u : 2u);
    record = Sample{a.dest, battery, used, flags, 0};
    a.pos = a.dest;
    a.battery = battery;
}
#endif

// One row per world. Each of 4096 threads clears four buckets.
// The scan writes the extra end sentinel.
kernel void clearHeads(device Input *inputs [[buffer(0)]],
#if FLIGHT
                       device Agent *agents [[buffer(2)]],
                       device const Batch *batches [[buffer(3)]],
                       device Sample *records [[buffer(4)]],
#endif
                       uint2 p [[thread_position_in_grid]]) {
    ((device uint4 *)inputs[p.y].heads)[p.x] = 0;
#if FLIGHT
    // Apply CPU route changes before taking the snapshot. Only launches
    // reset position and battery. Other aircraft keep their GPU state.
    device const Batch &batch = batches[p.y];
    if (p.x == 0) inputs[p.y].count = batch.active;
    for (uint j = p.x; j < batch.count; j += 4096) {
        const Agent change = batch.changes[j];
        const uint id = 6000 * p.y + (change.id & 0xffffu);
        device Agent &a = agents[id];
        if (change.stage == 0) records[id].flags = 0;
        if (change.id & 0x10000u) {
            a.pos = change.pos;
            a.battery = change.battery;
        }
        a.dest = change.dest;
        a.payload = change.payload;
        a.stage = change.stage;
    }
#endif
}

kernel void countTracks(device Input *inputs [[buffer(0)]],
#if FLIGHT
                        device float4 *out [[buffer(1)]],
                        device Agent *agents [[buffer(2)]],
                        device const Batch *batches [[buffer(3)]],
                        device Sample *records [[buffer(4)]],
                        constant bool &verify [[buffer(6)]],
#endif
                        uint2 p [[thread_position_in_grid]]) {
    device Input &w = inputs[p.y];
    if (p.x >= w.count) return;
#if FLIGHT
    const uint id = batches[p.y].ids[p.x];
    const Agent a = agents[6000 * p.y + id];
    // Arrivals still produce a movement sample but have no direction
    // and must not enter the neighbourhood scan.
    if (all(a.pos == a.dest)) {
        if (verify) out[forceStride * p.y + id] = float4(0, 0, 1024, 0);
        const uint i = 6000 * p.y + id;
        arrive(agents[i], records[i], max(0.f, a.battery), 0.f);
        w.unsorted[p.x].hash = 0xffffffffu;
        return;
    }
    const Raw r = {a.pos, a.dest, id, 0};
#else
    const Raw r = w.raw[p.x];
#endif
    const float2 delta = r.dest - r.pos;
    const float d = precise::sqrt(delta.x * delta.x + delta.y * delta.y);
    const uint x = uint(int(floor(r.pos.x / 68.f)));
    const uint z = uint(int(floor(r.pos.y / 68.f)));
    const uint hash = (x * 128u + z) & 16383u;
    w.unsorted[p.x] = Track{r.pos, delta * (1.f / d), d, 0, hash, r.id};
    atomic_fetch_add_explicit((device atomic_uint *)(w.heads + hash), 1u, memory_order_relaxed);
}

// Inclusive bucket ends. Exactly one threadgroup of eight 32-lane SIMD
// groups per world, with 64 consecutive counts per thread.
kernel void scanHeads(device Input *inputs [[buffer(0)]],
                      uint2 p [[thread_position_in_grid]]) {
    device Input &w = inputs[p.y];
    device uint4 *heads = (device uint4 *)w.heads;
    threadgroup uint totals[8];
    const uint lane = p.x & 31, group = p.x >> 5;
    uint4 values[16];
    uint sum = 0;
    for (uint j = 0; j < 16; ++j) {
        uint4 v = heads[p.x * 16 + j];
        v.y += v.x;
        v.z += v.y;
        v.w += v.z;
        values[j] = v + sum;
        sum += v.w;
    }
    uint offset = simd_prefix_exclusive_sum(sum);
    if (lane == 31) totals[group] = offset + sum;
    threadgroup_barrier(mem_flags::mem_threadgroup);
    for (uint i = 0; i < group; ++i) offset += totals[i];
    for (uint j = 0; j < 16; ++j) heads[p.x * 16 + j] = values[j] + offset;
    // Only counted tracks enter the scan, including when an active
    // aircraft is already at its waypoint.
    if (p.x == 255) w.heads[16384] = offset + sum;
}

// Counting down leaves each head at the start of its bucket.
kernel void scatter(device Input *inputs [[buffer(0)]],
                    uint2 p [[thread_position_in_grid]]) {
    device Input &w = inputs[p.y];
    if (p.x >= w.count) return;
    const Track t = w.unsorted[p.x];
#if FLIGHT
    if (t.hash == 0xffffffffu) return;
#endif
    const uint end = atomic_fetch_sub_explicit((device atomic_uint *)(w.heads + t.hash),
                                               1u, memory_order_relaxed);
    w.tracks[end - 1] = t;
}

float curve(float t) {
    float u = clamp(t, 0.f, 1.f);
    return u * u * (3.f - 2.f * u);
}

float product(float2 a, float2 b) {
    return a.x * b.x + a.y * b.y;
}

kernel void checkPairs(device const Input *inputs [[buffer(0)]],
                       device float4 *out [[buffer(1)]],
#if FLIGHT
                       device Agent *agents [[buffer(2)]],
                       device const Batch *batches [[buffer(3)]],
                       device Sample *records [[buffer(4)]],
                       constant Geometry &map [[buffer(5)]],
                       constant bool &verify [[buffer(6)]],
#endif
                       uint2 p [[thread_position_in_grid]]) {
    device const Input &w = inputs[p.y];
    const uint count = w.heads[16384];
    const uint index = p.x / 2;
    if (index >= count) return;
    out += forceStride * p.y;
    const uint lane = p.x & 1;
    const Track a = w.tracks[index];
    float2 nearest = 0;
    float best = 1024.f, pred = 0.f;
    uint bestKey = 0xffffffffu, predKey = 0xffffffffu;

    // A pair of lanes scans alternating entries of the three adjacent
    // buckets in each row, including rows wrapping around the hash table.
    for (uint row = 0; row < 3; ++row) {
        const uint first = (a.hash + 128 * row - 129) & 16383u;
        const uint end = w.heads[(first + 3) & 16383u];
        const uint limit = end + (first > 16380 ? count : 0);
        for (uint other = w.heads[first] + lane; other < limit; other += 2) {
            const Track b = w.tracks[other >= count ? other - count : other];
            if (b.id == a.id) continue;
            const bool earlier = b.id < a.id;
            const float2 delta = earlier ? b.pos - a.pos : a.pos - b.pos;
            const float d2 = product(delta, delta);
            if (d2 >= 4624.f) continue;

            // Atomic scatter has no stable order. Recover Zig's first hit
            // on ties: earlier IDs descend within each cell in row order,
            // then later IDs arrive in increasing order across all cells.
            const uint cell = 3 * row + ((b.hash - first) & 16383u);
            const uint key = earlier ? cell * 6000 + 5999 - b.id : 9 * 6000 + b.id;
            if (d2 != 0 && d2 < 1024.f && (d2 < best || (d2 == best && key < bestKey))) {
                best = d2;
                bestKey = key;
                nearest = earlier ? delta : -delta;
            }
            const float2 rel = earlier ? a.dir - b.dir : b.dir - a.dir;
            const float rate = product(rel, rel);
            const float closing = product(delta, rel);
            if (rate < 0.01f || closing <= 0 ||
                closing >= rate * min(32.f, min(a.remaining, b.remaining))) continue;
            const float along = closing / rate;
            const float2 miss = delta - rel * along;
            const float gap2 = product(miss, miss);
            if (gap2 >= 400.f) continue;
            const float strength = 1.8f * curve(1.f - along / 32.f) *
                                   curve(along / 8.f) * curve(1.f - gap2 / 400.f);
            if (strength > abs(pred) || (strength > 0 && strength == abs(pred) && key < predKey)) {
                predKey = key;
                const float side = product(earlier ? miss : -miss, float2(-a.dir.y, a.dir.x));
                pred = side > 0.01f ? -strength : strength;
            }
        }
    }

    // Both lanes must take part in the shuffle before lane zero writes.
    const float distance = simd_shuffle_xor(best, 1);
    const uint nearKey = simd_shuffle_xor(bestKey, 1);
    const float2 candidate = simd_shuffle_xor(nearest, 1);
    const float lateral = simd_shuffle_xor(pred, 1);
    const uint turnKey = simd_shuffle_xor(predKey, 1);
    if (distance < best || (distance == best && nearKey < bestKey)) {
        best = distance;
        nearest = candidate;
    }
    if (abs(lateral) > abs(pred) || (abs(lateral) == abs(pred) && turnKey < predKey))
        pred = lateral;
    if (lane != 0) return;
    const float4 force = float4(nearest, best, pred);
#if FLIGHT
    // All neighbours read the immutable track snapshot. Only the owning
    // lane writes its agent and sample, even at simultaneous crossings.
    if (verify) out[a.id] = force;
    const uint i = 6000 * p.y + a.id;
    move(force, a.remaining, agents[i], batches[p.y], records[i], map);
#else
    out[a.id] = force;
#endif
}

#if FLIGHT
int2 band(float2 point) {
    return clamp(int2(floor(point / 256.f)) + 64, 0, 127);
}

float orient(float2 a, float2 b, float2 c) {
    return (b.x - a.x) * (c.y - a.y) - (b.y - a.y) * (c.x - a.x);
}

bool visible(constant Geometry &map, uint4 mask, float2 a, float2 b) {
    const float2 low = min(a, b), high = max(a, b);
    const int2 first = band(low), last = band(high);
    mask &= map.x.starts[last.x] & map.x.ends[first.x];
    mask &= map.z.starts[last.y] & map.z.ends[first.y];
    for (uint k = 0; k < 4; ++k) {
        for (uint bits = mask[k]; bits; bits &= bits - 1) {
            const float4 edge = map.edges[32 * k + ctz(bits)];
            const float2 c = edge.xy, d = edge.zw;
            if (any(low > max(c, d)) || any(high < min(c, d))) continue;
            if (orient(a, b, c) * orient(a, b, d) <= 0 &&
                orient(c, d, a) * orient(c, d, b) <= 0) return false;
        }
    }
    return true;
}

bool nearestWall(constant Geometry &map, uint4 mask, float2 pos, thread float2 &wall) {
    const int2 cell = band(pos);
    mask &= map.x.near[cell.x] & map.z.near[cell.y];
    float limit = 1024.f;
    bool found = false;
    for (uint k = 0; k < 4; ++k) {
        for (uint bits = mask[k]; bits; bits &= bits - 1) {
            const float4 edge = map.edges[32 * k + ctz(bits)];
            const float2 a = edge.xy, delta = edge.zw - a;
            const float t = clamp(product(pos - a, delta) / product(delta, delta), 0.f, 1.f);
            const float2 hit = a + t * delta;
            const float d2 = product(pos - hit, pos - hit);
            if (d2 <= limit) {
                wall = hit;
                limit = d2;
                found = true;
            }
        }
    }
    return found;
}

float repel(float2 offset, float2 axis) {
    const float d2 = product(offset, offset);
    if (d2 == 0 || d2 >= 1024.f) return 0;
    const float d = precise::sqrt(d2);
    const float gap = max(1.f, d - 0.5f);
    return -446.78f * product(offset, axis) * curve((32.f - d) / 8.f) / (d * gap * gap);
}

float magnitude(float2 v) {
    return precise::sqrt(product(v, v));
}

// Mirror sim.move and Field.steer at the sweep's fixed quarter-second tick.
// Keep arithmetic order intact so CPU and GPU use the same next-tick inputs.
constant float dt = 0.25f;

bool steer(constant Geometry &map, Agent a, float4 force, float wind,
           float remaining, float travel, thread float2 &to) {
    const uint4 mask = (a.stage & 2) ? uint4(0xffffffffu) : map.permanent;
    float2 wall;
    const bool obstacle = RESTRICTED && nearestWall(map, mask, a.pos, wall);
    if (force.z == 1024.f && force.w == 0 && !obstacle) return false;
    const float2 forward = (a.dest - a.pos) * (1.f / remaining);
    const float2 axis = float2(-forward.y, forward.x);
    float lateral = repel(force.xy, axis) + force.w;
    if (obstacle) lateral += repel(wall - a.pos, axis);
    if (lateral == 0) return false;
    const float turn = clamp(lateral / 1.0038f, -1.f, 1.f) * curve((remaining - travel) / 30.f);
    to = a.pos + (forward + axis * turn) * (travel / precise::sqrt(1.f + turn * turn));
    if (wind != 0) {
        const float d = magnitude(to - a.pos);
        if (d == 0) return false;
        const float ratio = (16.f + wind * (to.x - a.pos.x) / d) * dt / d;
        to = a.pos + (to - a.pos) * ratio;
    }
    // Preserve the progress bound used to predict temporary closures.
    if (magnitude(a.dest - to) > remaining - 6.f * dt) return false;
    if (!RESTRICTED) return true;
    if ((obstacle || magnitude(to - a.pos) >= 32.f) && !visible(map, mask, a.pos, to)) return false;
    return visible(map, mask, to, a.dest);
}

void move(float4 force, float distance, device Agent &agent, device const Batch &batch,
          device Sample &record, constant Geometry &map) {
    const Agent a = agent;
    const float2 delta = a.dest - a.pos;
    float wind = batch.wind, factor = batch.factor;
    if (batch.front) {
        // Match sim.Front.at, including the half-open boundaries.
        const float dx = a.pos.x - batch.center;
        const bool storm = dx >= -1500.f && dx < 1500.f;
        const bool wet = dx >= -3000.f && dx < 3000.f;
        wind = storm ? 7.f : wet ? 3.f : 0.f;
        factor = storm ? 1.25f : wet ? 1.05f : 1.f;
    }
    const float velocity = distance == 0 ? 16.f : 16.f + wind * delta.x / distance;
    const float travel = min(distance, dt * velocity);
    const float used = travel / velocity * 0.001f * (factor * (1.f + 0.15f * a.payload));
    const float battery = max(0.f, a.battery - used);
    uint flags = a.stage << 8;
    float2 to;
    if (travel < distance) {
        if (steer(map, a, force, wind, distance, travel, to)) {
            if (abs(orient(a.pos, a.dest, to)) >= 0.1f * distance * travel) flags |= 4;
        } else {
            to = a.pos + delta * travel / distance;
        }
    } else {
        arrive(agent, record, battery, used);
        return;
    }
    record = Sample{to, battery, used, flags, 0};
    agent.pos = to;
    agent.battery = battery;
}
#endif
