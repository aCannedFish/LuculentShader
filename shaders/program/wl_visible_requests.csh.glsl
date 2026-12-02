// Depth-tested opaque fragments request their four world-space lighting taps.
#include "/lib/uniforms.glsl"
#include "/lib/core/common.glsl"
#include "/lib/rt/world_faces.glsl"
#include "/lib/rt/receiver_queue.glsl"
#include "/lib/rt/terrain_lighting_data.glsl"
layout(local_size_x = 8, local_size_y = 8) in;
const vec2 workGroupsRender = vec2(1.0, 1.0);
uniform sampler2D colortex0;
uniform sampler2D colortex8;
uniform sampler2D colortex15;
uniform sampler2D depthtex0;
uniform sampler2D depthtex2;

void main() {
    if (!wlDelayTerrainLight()) return;
    ivec2 pixel = ivec2(gl_GlobalInvocationID.xy);
    if (any(greaterThanEqual(pixel, textureSize(colortex8, 0)))) return;
    bool hand = texelFetch(depthtex0, pixel, 0).r != texelFetch(depthtex2, pixel, 0).r;
    float tag = hand ? texelFetch(colortex15, pixel, 0).a : texelFetch(colortex0, pixel, 0).a;
    if (!wlHasTerrainLight(tag)) return;
    vec4 inputPosition = texelFetch(colortex8, pixel, 0);
    vec3 normal = wlUnpackTerrainNormal(uint(inputPosition.w) & 0xfffffu);
    vec3 world = (gbufferModelViewInverse * vec4(inputPosition.xyz, 1.0)).xyz + cameraPosition;
    vec3 magnitude = abs(normal);
    int axis = magnitude.x >= max(magnitude.y, magnitude.z) ? 0 : (magnitude.y >= magnitude.z ? 1 : 2);
    int a = (axis + 1) % 3;
    int b = (axis + 2) % 3;
    vec3 point = world + normal * 0.035;
    vec3 grid = point - 0.5;
    grid[axis] = floor(point[axis]);
    ivec3 base = ivec3(floor(grid));
    uint bank = uint(frameCounter) & 1u;
    for (int i = 0; i < 4; ++i) {
        ivec3 cell = base;
        cell[a] += i & 1;
        cell[b] += i >> 1;
        uint group = wlFindLit(cell >> 3, bank);
        if (group >= wlTileCount || (wlGroupFlags[group] & wlOutsideReceiverView) != 0u
            || !wlSupportsBin(group, bank, cell >> 1)) continue;
        if (wlAddReceiver(cell) >= wlReceiverCount) continue;
        ivec3 p = cell & 3;
        int bit = p.x + 4 * p.y + 16 * p.z;
        uint bucket = 8u * group + uint(wlReceiverOctant(cell));
        uint previous = atomicOr(wlShadeMasks[bucket][bit >> 5], 1u << uint(bit & 31));
        if ((previous & (1u << uint(bit & 31))) == 0u) atomicAdd(wlCounts[15], 1u);
    }
}
