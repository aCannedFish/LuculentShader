// Test the exact source buffers consumed by native post-translucency optics.
#include "/settings.glsl"
#include "/lib/uniforms.glsl"
#include "/lib/rt/dense_demand_storage.glsl"
layout(local_size_x = 8, local_size_y = 8) in;
const vec2 workGroupsRender = vec2(1.0, 1.0);
uniform sampler2D colortex9;
uniform sampler2D colortex10;
layout(rgba32ui) uniform readonly uimage2D rtStreamImage;
shared uint seen;

void main() {
    if (!wlDenseActive() || wlDenseState.w == 0u || wlDenseOptics.x != wlDenseOpaqueComplete) return;
    ivec2 size = ivec2(round(vec2(viewWidth, viewHeight)));
    bool valid = all(equal(size, textureSize(colortex9, 0)))
        && all(equal(size, textureSize(colortex10, 0))) && all(equal(size, imageSize(rtStreamImage)))
        && all(greaterThanEqual(gl_NumWorkGroups.xy * 8u, uvec2(size)));
    if (!valid) return;
    if (gl_LocalInvocationIndex == 0u) seen = 0u;
    barrier();
    ivec2 pixel = ivec2(gl_GlobalInvocationID.xy);
    if (all(lessThan(pixel, size))) {
        vec4 water = texelFetch(colortex9, pixel, 0);
        vec4 glass = texelFetch(colortex10, pixel, 0);
        uvec4 stream = imageLoad(rtStreamImage, pixel);
        uint flags = uint(water.a != 0.0 || water.b > 0.0)
            | (uint(glass.a != 0.0 || glass.b > 0.0) << 1u) | (uint(stream.y != 0u) << 2u);
        if (flags != 0u) atomicOr(seen, flags);
    }
    barrier();
    if (gl_LocalInvocationIndex == 0u) {
        uint flags = seen;
        if (all(equal(gl_WorkGroupID.xy, uvec2(0u)))) flags |= wlDenseOpticalComplete;
        if (flags != 0u) atomicOr(wlDenseOptics.y, flags);
    }
}
