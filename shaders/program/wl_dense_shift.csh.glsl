// Remove only baseline requests unavailable to a front raster hit or GI.
#include "/settings.glsl"
#include "/lib/uniforms.glsl"
#include "/lib/rt/world_lights.glsl"
#include "/lib/rt/receiver_queue.glsl"
#include "/lib/rt/dense_demand_storage.glsl"
layout(local_size_x = 64) in;
const ivec3 workGroups = ivec3(1024, 8, 1);
shared uvec2 removed;

bool wlDenseBehind(ivec3 cell, ivec3 reference) {
    vec3 relative = vec3(cell - reference) + 0.5 - fract(cameraPosition);
    if (all(lessThanEqual(abs(relative), vec3(4.0)))) return false;
    vec3 row = vec3(gbufferModelView[0].z, gbufferModelView[1].z, gbufferModelView[2].z);
    return dot(row, relative) + gbufferModelView[3].z > 3.0 * dot(abs(row), vec3(1.0)) + 0.02;
}

void main() {
    if (!wlDenseActive()) return;
    uint bank = uint(frameCounter) & 1u;
    uint count = min(wlCounts[2u + bank], wlTileCount);
    uint lane = gl_LocalInvocationIndex;
    int octant = int(gl_WorkGroupID.y);
    ivec3 corner = 4 * ivec3(octant & 1, (octant >> 1) & 1, octant >> 2);
    ivec3 inside = ivec3(int(lane & 3u), int((lane >> 2u) & 3u), int(lane >> 4u));
    ivec3 reference = ivec3(floor(cameraPosition));
    uint bit = 1u << (lane & 31u);
    for (uint i = gl_WorkGroupID.x; i < count; i += gl_NumWorkGroups.x) {
        uint group = wlLitList[bank * wlTileCount + i];
        uint bucket = 8u * group + uint(octant);
        if (lane == 0u) removed = uvec2(0u);
        barrier();
        if ((wlShadeMasks[bucket][lane >> 5u] & bit) != 0u) {
            ivec3 tile = wlPosition(wlLitKeys[bank * wlTileCount + group], reference >> 3);
            ivec3 cell = tile * 8 + corner + inside;
            uint slot = wlFindReceiver(cell);
            if (slot < wlReceiverCount && wlReadReceiverHeight(slot) == cell.y
                && (wlReadFaceMasks(slot) & (wlEarlyReceiverBit | wlForwardReceiverBit)) == 0u
                && wlDemandReceiverFrame[slot] != wlDenseState.x && wlDenseBehind(cell, reference)) {
                atomicOr(removed[lane >> 5u], bit);
            }
        }
        barrier();
        if (lane == 0u && any(notEqual(removed, uvec2(0u)))) {
            uint record = atomicAdd(wlDenseState.z, 1u);
            if (record < wlDenseCapacity) {
                wlDensePending[record] = uvec4(bucket, removed, wlDenseState.x);
                wlShadeMasks[bucket] &= ~removed;
                atomicOr(wlDenseState.w, 1u);
            }
        }
        barrier();
    }
}
