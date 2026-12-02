#ifndef LUCULENT_WORLD_FACES
#define LUCULENT_WORLD_FACES
#include "/lib/rt/world_lights.glsl"
#include "/lib/rt/receiver_view.glsl"
#include "/lib/rt/receiver_queue.glsl"

// An opaque, unit-aligned triangle is exactly one half of a block face.
// Store its missing corner as a mask. Irregular, alpha-tested and glass
// primitives keep their original native positions, UVs and alpha.
#ifndef WL_RAW_RASTER_READ
uint wlAddReceiver(ivec3 cell) {
    uint key = wlKey(cell);
    uint hash = wlHash(key);
    uint slot = hash & (wlReceiverCount - 1u);
    for (uint n = 0u; n < wlProbeBudget(); ++n) {
        uint seen = atomicCompSwap(wlReceiverKeyWord(slot), 0u, key);
        if (seen == key)
            return slot;
        if (seen == 0u) {
            wlStoreHeight(slot, cell.y);
            wlReceiverSlotWord(atomicAdd(wlCountWord(6), 1u)) = slot;
            return slot;
        }
        slot = (slot + wlProbeStride(hash)) & (wlReceiverCount - 1u);
    }
    atomicOr(wlCountWord(7), 32u);
    return wlReceiverCount;
}
#endif

// A native surface publishes the adjacent cells used for tangent interpolation.
// Fluid interfaces receive light but never consume a local-light blocker record.
#ifndef WL_RAW_RASTER_READ
void wlAddSurfaceReceivers(vec3 lo, vec3 hi, uint requests) {
    vec3 relative = 0.5 * (lo + hi) - fract(cameraPosition);
    vec3 extent = 0.5 * (hi - lo);
    if (!wlMayShade(relative, extent)) return;
    // Ordinary far geometry remains a ray blocker. Allocate its interpolation
    // taps after observing the actual depth-tested fragments.
    if (ENABLE_COLOURED_LIGHTING == 1 && DEBUG_VIEW == 0 && requests == 0u) {
        float margin = max(extent.x, max(extent.y, extent.z)) + 2.0;
        if (!wlKeepWorldLighting(relative, -margin)) return;
    }
    ivec3 camera = ivec3(floor(cameraPosition));
    ivec3 first = camera + ivec3(floor(lo - 0.52));
    ivec3 last = camera + ivec3(floor(hi + 0.52));
    for (int z = first.z; z <= last.z; ++z) {
        for (int y = first.y; y <= last.y; ++y) {
            for (int x = first.x; x <= last.x; ++x) {
                uint slot = wlAddReceiver(ivec3(x, y, z));
                if (requests != 0u && slot < wlReceiverCount) atomicOr(wlFaceMaskWord(slot), requests);
            }
        }
    }
}
#endif

#endif
