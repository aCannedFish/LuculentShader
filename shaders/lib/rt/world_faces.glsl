#ifndef LUCULENT_WORLD_FACES
#define LUCULENT_WORLD_FACES
#include "/lib/rt/world_lights.glsl"

// An opaque, unit-aligned triangle is exactly one half of a block face.
// Store its missing corner as a mask. Irregular, alpha-tested and glass
// primitives keep their original native positions, UVs and alpha.
uint wlAddReceiver(ivec3 cell) {
    uint key = wlKey(cell);
    uint hash = wlHash(key);
    uint slot = hash & (wlReceiverCount - 1u);
    for (uint n = 0u; n < wlProbeLimit; ++n) {
        uint seen = atomicCompSwap(wlReceiverKeys[slot], 0u, key);
        if (seen == key)
            return slot;
        if (seen == 0u) {
            wlReceiverHeight[slot] = cell.y;
            wlReceiverList[atomicAdd(wlCounts[6], 1u)] = slot;
            return slot;
        }
        slot = (slot + wlProbeStride(hash)) & (wlReceiverCount - 1u);
    }
    atomicOr(wlCounts[7], 32u);
    return wlReceiverCount;
}

// A native surface publishes the adjacent cells used for tangent interpolation.
// Fluid interfaces receive light but never consume a local-light blocker record.
void wlAddSurfaceReceivers(vec3 lo, vec3 hi) {
    ivec3 camera = ivec3(floor(cameraPosition));
    ivec3 first = camera + ivec3(floor(lo - 0.52));
    ivec3 last = camera + ivec3(floor(hi + 0.52));
    for (int z = first.z; z <= last.z; ++z) {
        for (int y = first.y; y <= last.y; ++y) {
            for (int x = first.x; x <= last.x; ++x) {
                wlAddReceiver(ivec3(x, y, z));
            }
        }
    }
}

bool wlFaceContains(uint mask, vec2 uv) {
    return ((mask & 1u) != 0u && uv.x + uv.y >= 0.99999) ||
           ((mask & 8u) != 0u && uv.x + uv.y <= 1.00001) ||
           ((mask & 2u) != 0u && uv.y >= uv.x - 0.00001) || ((mask & 4u) != 0u && uv.x >= uv.y - 0.00001);
}
#endif
