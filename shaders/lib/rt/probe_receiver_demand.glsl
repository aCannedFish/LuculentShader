#ifndef LUCULENT_PROBE_RECEIVER_DEMAND
#define LUCULENT_PROBE_RECEIVER_DEMAND

#include "/lib/rt/receiver_queue.glsl"

#include "/lib/rt/dense_demand_storage.glsl"

// Mark cells from native probe hits only when the early queue already admits them.
bool wlDemandIncluded(uint slot) {
    ivec3 cell = wlPosition(wlReadReceiverKeys(slot), ivec3(floor(cameraPosition)));
    cell.y = wlReadReceiverHeight(slot);
    uint group = wlFindLit(cell >> 3, uint(frameCounter) & 1u);
    if (group >= wlTileCount) return false;
    ivec3 address = cell & 3;
    int bit = address.x + 4 * address.y + 16 * address.z;
    uint bucket = 8u * group + uint(wlReceiverOctant(cell));
    return (wlShadeMasks[bucket][bit >> 5] & (1u << uint(bit & 31))) != 0u;
}

void wlMarkProbeReceivers(vec3 world, vec3 normal) {
    uvec4 slots;
    vec4 weights;
    wlGatherSurfaceSamples(world, normal, false, slots, weights);
    uint frame = uint(frameCounter) + 1u;
    for (int i = 0; i < 4; ++i) {
        uint slot = slots[i];
        if (slot < wlReceiverCount && weights[i] != 0.0 && wlDemandIncluded(slot))
            atomicExchange(wlDemandReceiverFrame[slot], frame);
    }
}
#endif
