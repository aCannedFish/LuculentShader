#include "/lib/rt/world_lights.glsl"
// Concurrent vertices of a lamp publish exactly one physical source. A stable
// rank picks the emitting texel colour without using neighbour light levels.
void wlRegisterSource(ivec3 cell, uint level, uint rgb, vec3 vertexInCell) {
    uint key = wlKey(cell);
    uint hash = wlHash(key);
    uint slot = hash & (wlSourceCount - 1u);
    for (uint n = 0u; n < wlProbeLimit; ++n) {
        uint previous = atomicCompSwap(wlSources[slot].x, 0u, key);
        if (previous == 0u || previous == key) {
            atomicMax(wlSources[slot].y, level);
            atomicMax(wlSources[slot].z, rgb);
            uvec3 q = uvec3(round(clamp(vertexInCell, 0.0, 1.0) * 16.0));
            atomicOr(wlSourceBounds[slot].x, 1u << q.x);
            atomicOr(wlSourceBounds[slot].y, 1u << q.y);
            atomicOr(wlSourceBoundsZ[slot], 1u << q.z);
            if (previous == 0u) {
                uint index = atomicAdd(wlCounts[0], 1u);
                wlSourceList[index] = slot;
                // The vertical section can be over 256 blocks above the camera.
                // Store its absolute height separately from the local colour.
                wlSources[slot].w = uint(cell.y);
            }
            return;
        }
        slot = (slot + wlProbeStride(hash)) & (wlSourceCount - 1u);
    }
    atomicOr(wlCounts[7], 1u);
}
