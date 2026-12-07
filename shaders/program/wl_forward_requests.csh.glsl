// Thin foreground surfaces render after deferred. Use current opaque depth
// to discard only a footprint that is completely hidden by nearer geometry.
#include "/lib/uniforms.glsl"
#include "/lib/post/jitter.glsl"
#include "/lib/rt/receiver_view.glsl"
#include "/lib/rt/world_lights.glsl"
#include "/lib/rt/receiver_queue.glsl"
#include "/lib/rt/light_depth_blocks.glsl"
#if SIMPLE_DIMENSION == -1
#include "/lib/rt/dense_demand_storage.glsl"
#endif
layout(local_size_x = 128) in;
const ivec3 workGroups = ivec3(8192, 1, 1);

bool wlHiddenForwardCell(vec3 centre) {
    if (!wlDepthExtentSupported()) return false;
    vec2 lower = vec2(2.0);
    vec2 upper = vec2(-2.0);
    float nearest = 1.0;
    const float margin = 1.65;
    mat4 transform = gbufferProjection * gbufferModelView;
    for (int i = 0; i < 8; ++i) {
        vec3 corner = vec3(i & 1, (i >> 1) & 1, i >> 2) * 2.0 - 1.0;
        vec4 clip = transform * vec4(centre + corner * margin, 1.0);
        if (clip.w <= near + 0.015) return false;
        vec3 point = 0.5 + 0.5 * clip.xyz / clip.w;
        lower = min(lower, point.xy);
        upper = max(upper, point.xy);
        nearest = min(nearest, point.z);
    }
    vec2 screen = vec2(viewWidth, viewHeight);
    vec2 ends = ceil(screen / 8.0) - 1.0;
    ivec2 first = ivec2(clamp(floor((lower * screen - 1.0) / 8.0), vec2(0.0), ends));
    ivec2 last = ivec2(clamp(floor((upper * screen + 1.0) / 8.0), vec2(0.0), ends));
    if (any(greaterThan(last-first, ivec2(6)))) return false;
    const float tolerance = 0.000002;
    for (int y = first.y; y <= last.y; ++y) {
        for (int x = first.x; x <= last.x; ++x) {
            float occluder = uintBitsToFloat(wlSceneDepth[wlDepthBlockIndex(ivec2(x,y))]);
            if (occluder >= nearest - tolerance) return false;
        }
    }
    return true;
}

void main() {
    if (ENABLE_COLOURED_LIGHTING == 0 || DEBUG_VIEW != 0) return;
    uint i = gl_GlobalInvocationID.x;
#if SIMPLE_DIMENSION == -1
    if (wlDenseActive() && wlDenseOptics.x != wlDenseOpaqueComplete
        && i < min(wlDenseState.z, wlDenseCapacity)) {
        uvec4 pending = wlDensePending[i];
        if (pending.w == wlDenseState.x) {
            if (pending.y != 0u) atomicOr(wlShadeMasks[pending.x].x, pending.y);
            if (pending.z != 0u) atomicOr(wlShadeMasks[pending.x].y, pending.z);
        }
    }
#endif
    if (i >= wlCounts[6]) return;
    uint slot = wlReceiverList[i];
    if ((wlFaceMasks[slot] & wlForwardReceiverBit) == 0u) return;
    ivec3 cell = wlPosition(wlReceiverKeys[slot], ivec3(floor(cameraPosition)));
    cell.y = wlReceiverHeight[slot];
    vec3 relative = vec3(cell - ivec3(floor(cameraPosition))) + 0.5 - fract(cameraPosition);
    if (wlKeepWorldLighting(relative, 0.0)) return;
    uint bank = uint(frameCounter) & 1u;
    uint group = wlFindLit(cell >> 3, bank);
    if (group >= wlTileCount || (wlGroupFlags[group] & wlOutsideReceiverView) != 0u
        || !wlSupportsBin(group, bank, cell >> 1)) return;
    ivec3 p = cell & 3;
    int bit = p.x + 4 * p.y + 16 * p.z;
    uint bucket = 8u * group + uint(wlReceiverOctant(cell));
    if ((wlShadeMasks[bucket][bit >> 5] & (1u << uint(bit & 31))) != 0u) return;
    if (wlHiddenForwardCell(relative)) {
#ifdef WL_MEASURE_RECEIVER_STATS
        atomicAdd(wlCounts[12], 1u);
#endif
        return;
    }
    atomicOr(wlShadeMasks[bucket][bit >> 5], 1u << uint(bit & 31));
}
