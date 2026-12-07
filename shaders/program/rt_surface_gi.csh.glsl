// Opaque terrain has already resolved its native visibility and material data.
// Evaluate the same world-space probe visibility once for the front fragment.
#define WL_RAW_RASTER_READ
#define RT_GI_HOME_INTERIOR
#include "/lib/uniforms.glsl"
#include "/lib/core/common.glsl"
#include "/lib/lighting/local_volume.glsl"
#include "/lib/lighting/local_irradiance.glsl"
#include "/lib/rt/terrain_lighting_data.glsl"
layout(local_size_x = 8, local_size_y = 8) in;
const vec2 workGroupsRender = vec2(1.0, 1.0);
uniform sampler2D colortex0;
uniform sampler2D colortex8;
uniform sampler2D colortex10;
uniform sampler2D colortex15;
uniform sampler2D depthtex0;
uniform sampler2D depthtex2;
layout(rgba16f) uniform writeonly image2D rtTerrainIndirectImage;

void main() {
#if GI_QUALITY > 0 && DEBUG_VIEW == 0
    bool colourFrame = rtTransportFrame[0].x == uint(frameCounter) + 1u;
#ifdef RT_GI_SCALAR_ONLY
    if (colourFrame) return;
#else
    if (!colourFrame) return;
#endif
    ivec2 pixel = ivec2(gl_GlobalInvocationID.xy);
    if (any(greaterThanEqual(pixel, imageSize(rtTerrainIndirectImage)))) return;
    float depth = texelFetch(depthtex2, pixel, 0).r;
    bool hand = texelFetch(depthtex0, pixel, 0).r != depth;
    float tag = hand ? texelFetch(colortex15, pixel, 0).a : texelFetch(colortex0, pixel, 0).a;
    vec3 irradiance = vec3(0.0);
    if (depth < 0.999999 && wlHasTerrainLight(tag)) {
        WlLateTerrain terrain = wlReadTerrain(texelFetch(colortex8, pixel, 0), texelFetch(colortex10, pixel, 0));
        irradiance = rtGiAtReceiver(terrain.position, terrain.normal, terrain.geometric);
    }
    imageStore(rtTerrainIndirectImage, pixel, vec4(irradiance, 0.0));
#endif
}
