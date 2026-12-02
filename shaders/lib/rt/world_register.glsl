#include "/lib/rt/world_lights.glsl"
// Concurrent vertices of a lamp publish exactly one physical source. A stable
// rank picks the emitting texel colour without using neighbour light levels.
uint wlRegisterSource(ivec3 cell, uint level, uint rgb, vec3 vertexInCell) {
    uint key = wlKey(cell);
    uint hash = wlHash(key);
    uint slot = hash & (wlSourceCount - 1u);
    for (uint n = 0u; n < wlProbeBudget(); ++n) {
        uint previous = atomicCompSwap(wlSourceWord(slot, 0), 0u, key);
        if (previous == 0u || previous == key) {
            atomicMax(wlSourceWord(slot, 1), level);
            atomicMax(wlSourceWord(slot, 2), rgb);
            uvec3 q = uvec3(round(clamp(vertexInCell, 0.0, 1.0) * 16.0));
            atomicOr(wlBoundWord(slot, 0), 1u << q.x);
            atomicOr(wlBoundWord(slot, 1), 1u << q.y);
            atomicOr(wlBoundZWord(slot), 1u << q.z);
            if (previous == 0u) {
                uint index = atomicAdd(wlCountWord(0), 1u);
                wlSourceSlotWord(index) = slot;
                // The vertical section can be over 256 blocks above the camera.
                // Store its absolute height separately from the local colour.
                wlSourceWord(slot, 3) = uint(cell.y);
            }
            return slot;
        }
        slot = (slot + wlProbeStride(hash)) & (wlSourceCount - 1u);
    }
    atomicOr(wlCountWord(7), 1u);
    return wlSourceCount;
}
