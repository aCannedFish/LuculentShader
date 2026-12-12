// Compact long native lists after triangle indexing and face registration.
#include "/settings.glsl"
#include "/lib/uniforms.glsl"
layout(local_size_x = 64) in;
const ivec3 workGroups = ivec3(1024, 1, 1);

#if ENABLE_COLOURED_LIGHTING == 1 && DEBUG_VIEW == 0
#include "/lib/rt/world_geometry.glsl"
#include "/lib/rt/dense_group_range.glsl"
#include "/lib/rt/bin_packets.glsl"

// Retain link order so equal-distance hits, glass and the first opaque
// blocker have exactly the same priority as in the native list.
uint wlBuildPacket(uint node, uint base, vec3 origin) {
    uvec2 events[48];
    for (int i = 0; i < 48; ++i) events[i] = uvec2(0u);
    for (uint lane = 0u; lane < wlPacketWidth && node != 0u; ++lane) {
        uvec2 link = wlBinLinks[node - 1u];
        node = link.x;
        wlBinLinks[base + wlPacketIds + (lane >> 1u)][lane & 1u] = link.y;
        RtTriangle triangle = wlTriangles[link.y];
        vec3 a = triangle.a - origin;
        vec3 b = a + triangle.ab;
        vec3 c = a + triangle.ac;
        vec3 lo = min(a, min(b, c));
        vec3 hi = max(a, max(b, c));
        // Inflate for the barycentric tolerance of wlHit and roundoff
        // at the far edge of the captured world.
        vec3 pad = 0.002 + 0.00004 * (hi - lo);
        uvec3 first = wlBinBands(lo - pad);
        uvec3 last = wlBinBands(hi + pad);
        uint bit = 1u << lane;
        for (int axis = 0; axis < 3; ++axis) {
            uint offset = uint(axis) * 16u;
            events[offset + first[axis]].x |= bit;
            events[offset + 15u - last[axis]].y |= bit;
        }
    }
    // One prefix per axis encodes both inequalities for interval overlap.
    for (uint axis = 0u; axis < 3u; ++axis) {
        uvec2 mask = uvec2(0u);
        for (uint band = 0u; band < 16u; ++band) {
            uint offset = axis * 16u + band;
            mask |= events[offset];
            wlBinLinks[base + offset] = mask;
        }
    }
    return node;
}

// Each address belongs to a single lane. Limit the build work and publish
// only complete packets. Long tails and allocation misses use the old head.
void wlPackBin(uint address, vec3 origin) {
    uint original = wlBinHeads[address];
    uint head = original & wlBinNodeMask;
    uint count = 0u;
    for (uint node = head; node != 0u; node = wlBinLinks[node - 1u].x) {
        if (++count > 256u) return;
    }
    if (count < 8u) return;
    uint packets = (count + wlPacketWidth - 1u) / wlPacketWidth;
    uint size = 1u + packets * wlPacketWords;
    uint used = atomicAdd(wlCounts[11], size);
    if (used + size > wlBinLinkLimit - wlCounts[5]) return;
    uint header = wlBinLinkLimit - used - size;
    uint next = head;
    for (uint i = 0u; i < packets; ++i)
        next = wlBuildPacket(next, header + 1u + i * wlPacketWords, origin);
    wlBinLinks[header] = uvec2(head, packets);
    wlBinHeads[address] = (original & ~wlBinNodeMask) | wlBinLinkLimit | header;
}
#endif

void main() {
#if ENABLE_COLOURED_LIGHTING == 1 && DEBUG_VIEW == 0
    if (wlCounts[0] < wlDenseGroupMinimumSources || wlCounts[7] != 0u
        || wlCounts[5] >= wlBinLinkLimit || frameCounter <= 1) return;
    uint bank = 1u - (uint(frameCounter) & 1u);
    ivec3 camera = ivec3(floor(cameraPosition));
    int lane = int(gl_LocalInvocationIndex);
    ivec3 local = ivec3(lane & 3, (lane >> 2) & 3, lane >> 4);
    for (uint i = gl_WorkGroupID.x; i < wlCounts[2u + bank]; i += gl_NumWorkGroups.x) {
        uint slot = wlLitList[bank * wlTileCount + i];
        uint address = slot * 64u + uint(lane);
        if ((wlBinHeads[address] & wlBinNodeMask) == 0u) continue;
        ivec3 tile = wlPosition(wlLitKeys[bank * wlTileCount + slot], camera >> 3);
        wlPackBin(address, vec3(tile * 8 + local * 2 - camera));
    }
#endif
}
