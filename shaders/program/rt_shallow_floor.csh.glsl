// Read the native C6 and C9 banks and write only a separate shallow-bed image.
#include "/settings.glsl"
#include "/lib/uniforms.glsl"
#include "/lib/core/common.glsl"
#include "/lib/core/space_forward.glsl"
#include "/lib/water/surface_access.glsl"
#include "/lib/water/river_surface_geometry.glsl"
#define RT_SHALLOW_FLOOR_WRITE
#include "/lib/water/shallow_floor_storage.glsl"
layout(local_size_x = 8, local_size_y = 8) in;
const vec2 workGroupsRender = vec2(1.0, 1.0);

#if SIMPLE_DIMENSION == 0 && ENABLE_TAA == 1 && DEBUG_VIEW == 0
uniform sampler2D colortex6;
uniform sampler2D colortex9;
uniform sampler2D depthtex0;
uniform sampler2D depthtex1;
uniform sampler2D depthtex2;
#include "/lib/water/shallow_floor_filter.glsl"

void main() {
    if (isEyeInWater != 0) return;
    ivec2 size = imageSize(rtShallowBed);
    ivec2 pixel = ivec2(gl_GlobalInvocationID.xy);
    if (any(greaterThanEqual(pixel, size))
        || any(notEqual(size, ivec2(round(vec2(viewWidth, viewHeight)))))
        || any(notEqual(size, textureSize(colortex9, 0)))
        || any(lessThan(gl_NumWorkGroups.xy * 8u, uvec2(size)))) return;
    if (all(equal(pixel, ivec2(0)))) {
        imageStore(rtShallowBed, pixel, vec4(riverFloorEpoch(), 0.0, 1.0));
        return;
    }
    vec4 water = texelFetch(colortex9, pixel, 0);
    if (water.a < 0.5 || !(water.b > 0.001)) return;

    // Invalid current water pixels receive zero. The following raster pass
    // never consumes stale colour from a pixel which now fails this proof.
    vec4 filtered = vec4(0.0);
    ivec2 sourceSize = textureSize(colortex6, 0);
    if (all(equal(size, sourceSize)) && all(equal(size, textureSize(depthtex2, 0)))) {
        vec4 bed = texelFetch(colortex6, pixel, 0);
        float depth = texelFetch(depthtex2, pixel, 0).r;
        if (bed.a == riverPlainFloorTag && depth < 0.999999) {
            vec2 uv = (vec2(pixel) + 0.5) / vec2(size);
            vec3 surfaceView = waterSurfacePosition(uv, water.b);
            float f = bslSurfaceFresnel(dot(-normalize(surfaceView), riverNormal(water.xy)))
                * WATER_REFLECTION_STRENGTH;
            if (f < 0.30) {
                vec3 bedView = screenToView(uv, depth);
                filtered = riverShallowFloor(pixel, uv, bed, depth, viewToWorld(bedView),
                    viewToWorld(surfaceView), water.b, riverBedFootprint(bedView), f);
            }
        }
    }
    imageStore(rtShallowBed, pixel, filtered);
}
#else
void main() {}
#endif
