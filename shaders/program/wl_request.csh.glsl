// Group only eligible receivers by current world octant before tracing.
#include "/lib/uniforms.glsl"
#include "/lib/rt/world_lights.glsl"
#include "/lib/rt/receiver_view.glsl"
#include "/lib/rt/receiver_queue.glsl"
layout(local_size_x = 128) in;
const ivec3 workGroups = ivec3(8192, 1, 1);

void main() {
    uint i = gl_GlobalInvocationID.x;
#if SIMPLE_DIMENSION == -1 && defined(WL_MEASURE_RECEIVER_STATS)
    // Packet construction has finished. Return its scratch counter to
    // the cache-hit observer before the first receiver can be shaded.
    if (i == 0u) wlCounts[11] = 0u;
#endif
    if (i >= wlCounts[6]) return;
    uint slot = wlReceiverList[i];
    ivec3 cell = wlPosition(wlReceiverKeys[slot], ivec3(floor(cameraPosition)));
    cell.y = wlReceiverHeight[slot];
    vec3 relative = vec3(cell - ivec3(floor(cameraPosition))) + 0.5 - fract(cameraPosition);
    if (ENABLE_COLOURED_LIGHTING == 1 && DEBUG_VIEW == 0
        && (wlFaceMasks[slot] & wlEarlyReceiverBit) == 0u && !wlKeepWorldLighting(relative, 0.0)) return;
    uint bank = uint(frameCounter) & 1u;
    uint group = wlFindLit(cell >> 3, bank);
    if (group >= wlTileCount || (wlGroupFlags[group] & wlOutsideReceiverView) != 0u
        || !wlSupportsBin(group, bank, cell >> 1)) return;
    ivec3 p = cell & 3;
    int bit = p.x + 4 * p.y + 16 * p.z;
    uint bucket = 8u * group + uint(wlReceiverOctant(cell));
    atomicOr(wlShadeMasks[bucket][bit >> 5], 1u << uint(bit & 31));
#ifdef WL_MEASURE_RECEIVER_STATS
    atomicAdd(wlCounts[14], 1u);
#endif
}
