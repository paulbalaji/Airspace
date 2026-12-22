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
    Raw raw[6000];
    uint count, pad;
    Track unsorted[6000];
};

// One row per world. Each of 4096 threads clears four buckets.
// The scan writes the extra end sentinel.
kernel void clearHeads(device Input *inputs [[buffer(0)]],
                       uint2 p [[thread_position_in_grid]]) {
    ((device uint4 *)inputs[p.y].heads)[p.x] = 0;
}

kernel void countTracks(device Input *inputs [[buffer(0)]],
                        uint2 p [[thread_position_in_grid]]) {
    device Input &w = inputs[p.y];
    if (p.x >= w.count) return;
    const Raw r = w.raw[p.x];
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
    if (p.x == 0) w.heads[16384] = w.count;
}

// Counting down leaves each head at the start of its bucket.
kernel void scatter(device Input *inputs [[buffer(0)]],
                    uint2 p [[thread_position_in_grid]]) {
    device Input &w = inputs[p.y];
    if (p.x >= w.count) return;
    const Track t = w.unsorted[p.x];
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
                       uint2 p [[thread_position_in_grid]]) {
    device const Input &w = inputs[p.y];
    const uint count = w.heads[16384];
    const uint index = p.x / 2;
    if (index >= count) return;
    // 6000 forces and a 16-byte tail for the Zig field metadata and alignment.
    out += 6001 * p.y;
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
    if (lane == 0) out[a.id] = float4(nearest, best, pred);
}
