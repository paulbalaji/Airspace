#include <metal_stdlib>
using namespace metal;

// Each row starts with the number of airborne drones and distance squared.
// One thread owns the earlier half of the pair list for a single drone.
kernel void checkPairs(device const float4 *frames [[buffer(0)]],
                       device atomic_uint *hits [[buffer(1)]],
                       constant uint &stride [[buffer(2)]],
                       uint2 gid [[thread_position_in_grid]]) {
    // Match the two rounded products and addition in Zig at exactly 8 m.
    #pragma clang fp contract(off)
    device const float4 *row = frames + gid.y * stride;
    uint i = gid.x;
    if (i >= uint(row[0].x)) return;
    float4 a = row[1+i];
    for (uint j = 0; j < i; ++j) {
        float4 b = row[1+j];
        float2 d = a.xy - b.xy;
        if (abs(a.z - b.z) < 3 && d.x*d.x + d.y*d.y < row[0].y) {
            atomic_fetch_min_explicit(hits + gid.y, uint(a.w)*stride + uint(b.w), memory_order_relaxed);
            return;
        }
    }
}
