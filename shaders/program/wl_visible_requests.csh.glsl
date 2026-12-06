// Depth-tested opaque fragments request their four world-space lighting taps.
#include "/lib/uniforms.glsl"
#include "/lib/core/common.glsl"
#include "/lib/rt/world_faces.glsl"
#include "/lib/rt/receiver_queue.glsl"
#include "/lib/rt/terrain_lighting_data.glsl"
#include "/lib/rt/light_depth_blocks.glsl"
shared uint furthest;
layout(local_size_x = 8, local_size_y = 8) in;
const vec2 workGroupsRender = vec2(1.0, 1.0);
uniform sampler2D colortex0;
uniform sampler2D colortex8;
uniform sampler2D colortex15;
uniform sampler2D depthtex0;
uniform sampler2D depthtex2;

// A projected quad often covers most of this group. Share its repeated
// world-cell requests in local memory. Crowded groups retain a direct path.
shared uint requestedKey[128];
shared int requestedHeight[128];

void wlRequestVisibleCell(ivec3 cell, uint bank) {
    uint group = wlFindLit(cell >> 3, bank);
    if (group >= wlTileCount || (wlGroupFlags[group] & wlOutsideReceiverView) != 0u
        || !wlSupportsBin(group, bank, cell >> 1)) return;
    ivec3 p = cell & 3;
    int bit = p.x + 4 * p.y + 16 * p.z;
    uint bucket = 8u * group + uint(wlReceiverOctant(cell));
    uint flag = 1u << uint(bit & 31);
    if ((wlShadeMasks[bucket][bit >> 5] & flag) != 0u) return;
    if (wlAddReceiver(cell) >= wlReceiverCount) return;
#ifdef WL_MEASURE_RECEIVER_STATS
    uint previous = atomicOr(wlShadeMasks[bucket][bit >> 5], flag);
    if ((previous & flag) == 0u) atomicAdd(wlCounts[15], 1u);
#else
    atomicOr(wlShadeMasks[bucket][bit >> 5], flag);
#endif
}

void wlRequestGroupCell(ivec3 cell, uint bank) {
    uint key = wlKey(cell);
    uint slot = wlHash(key) & 127u;
    for (int attempt = 0; attempt < 8; ++attempt) {
        uint previous = atomicCompSwap(requestedKey[slot], 0u, key);
        if (previous == 0u) {
            requestedHeight[slot] = cell.y;
            return;
        }
        if (previous == key) return;
        slot = (slot + 1u) & 127u;
    }
    wlRequestVisibleCell(cell, bank);
}

void wlRequestFromPixel(ivec2 pixel, uint bank);

void main() {
    if (!wlDelayTerrainLight()) return;
    uint lane = gl_LocalInvocationIndex;
    uint bank = uint(frameCounter) & 1u;
    requestedKey[lane] = 0u;
    requestedKey[lane + 64u] = 0u;
    barrier();
    ivec2 pixel = ivec2(gl_GlobalInvocationID.xy);
    ivec2 size = textureSize(colortex8, 0);
    bool inside = all(lessThan(pixel, size));
    if (wlDepthExtentSupported()) {
        if (gl_LocalInvocationIndex == 0u) furthest = 0u;
        barrier();
        float opaque = inside ? texelFetch(depthtex2, pixel, 0).r : 1.0;
        atomicMax(furthest, floatBitsToUint(opaque));
        barrier();
        if (gl_LocalInvocationIndex == 0u) {
            wlSceneDepth[wlDepthBlockIndex(ivec2(gl_WorkGroupID.xy))] = furthest;
        }
    }
    if (inside) wlRequestFromPixel(pixel, bank);
    barrier();

    ivec3 reference = ivec3(floor(cameraPosition));
    for (uint offset = 0u; offset < 128u; offset += 64u) {
        uint slot = lane + offset;
        uint key = requestedKey[slot];
        if (key == 0u) continue;
        ivec3 cell = wlPosition(key, reference);
        cell.y = requestedHeight[slot];
        wlRequestVisibleCell(cell, bank);
    }
}

void wlRequestFromPixel(ivec2 pixel, uint bank) {
    bool hand = texelFetch(depthtex0, pixel, 0).r != texelFetch(depthtex2, pixel, 0).r;
    float tag = hand ? texelFetch(colortex15, pixel, 0).a : texelFetch(colortex0, pixel, 0).a;
    if (!wlHasTerrainLight(tag)) return;
    vec4 inputPosition = texelFetch(colortex8, pixel, 0);
    vec3 normal = wlUnpackTerrainNormal(uint(inputPosition.w) & 0xfffffu);
    vec3 position = (gbufferModelViewInverse * vec4(inputPosition.xyz, 1.0)).xyz;
    if (!wlDeferTerrainLocal(position)) return;
    vec3 world = position + cameraPosition;
    vec3 magnitude = abs(normal);
    int axis = magnitude.x >= max(magnitude.y, magnitude.z) ? 0 : (magnitude.y >= magnitude.z ? 1 : 2);
    int a = (axis + 1) % 3;
    int b = (axis + 2) % 3;
    vec3 point = world + normal * 0.035;
    vec3 grid = point - 0.5;
    grid[axis] = floor(point[axis]);
    ivec3 base = ivec3(floor(grid));
    for (int i = 0; i < 4; ++i) {
        ivec3 cell = base;
        cell[a] += i & 1;
        cell[b] += i >> 1;
        wlRequestGroupCell(cell, bank);
    }
}
