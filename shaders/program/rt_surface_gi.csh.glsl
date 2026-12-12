// One stable screen-space gather per 2x2 footprint. The resolve keeps
// geometry edges at native resolution and ignores missing neighbours.
#define WL_RAW_RASTER_READ
#define RT_GI_HOME_INTERIOR
#include "/lib/uniforms.glsl"
#include "/lib/core/common.glsl"
#include "/lib/lighting/local_volume.glsl"
#include "/lib/lighting/local_irradiance.glsl"
#include "/lib/rt/terrain_lighting_data.glsl"
layout(local_size_x = 8, local_size_y = 8) in;
const vec2 workGroupsRender = vec2(0.5, 0.5);
uniform sampler2D colortex0;
uniform sampler2D colortex8;
uniform sampler2D colortex10;
uniform sampler2D colortex15;
uniform sampler2D depthtex0;
uniform sampler2D depthtex2;
#if GI_QUALITY > 0 && DEBUG_VIEW == 0
layout(rgba16f) uniform writeonly image2D rtScreenBounceImage;
#include "/lib/lighting/screen_bounce.glsl"
#endif

void main() {
#if GI_QUALITY > 0 && DEBUG_VIEW == 0
    bool colourFrame = rtTransportFrame[0].x == uint(frameCounter) + 1u;
#ifdef RT_GI_SCALAR_ONLY
    if (colourFrame) return;
#else
    if (!colourFrame) return;
#endif
    ivec2 samplePixel = ivec2(gl_GlobalInvocationID.xy);
    bool inside = all(lessThan(samplePixel, imageSize(rtScreenBounceImage)));
    ivec2 size = textureSize(depthtex2, 0);
    ivec2 pixel = min(samplePixel * 2, size - 1);
    float depth = texelFetch(depthtex2, pixel, 0).r;
    bool hand = texelFetch(depthtex0, pixel, 0).r != depth;
    float tag = hand ? texelFetch(colortex15, pixel, 0).a : texelFetch(colortex0, pixel, 0).a;
    bool valid = inside && depth < 0.999999 && wlHasTerrainLight(tag);
    WlLateTerrain terrain = wlReadTerrain(valid ? texelFetch(colortex8,pixel,0) : vec4(0.0), vec4(0.0));
    vec4 irradiance = rtHybridBounce(pixel, size, terrain, valid);
    if (inside) imageStore(rtScreenBounceImage, samplePixel, irradiance);
#endif
}
