// Read the native sky-light column captured while the terrain lightmap is bound.
#ifndef LUCULENT_WATER_LIGHTMAP_SNAPSHOT
#define LUCULENT_WATER_LIGHTMAP_SNAPSHOT
#include "/lib/core/color_space.glsl"
#include "/lib/water_screen_images.glsl"

vec3 waterLightmapLevel(float level) {
    ivec2 p = ivec2(clamp(level, 0.0, 15.0), imageSize(colorimg5).y - 1);
    return toLinearSpace(unpackUnorm4x8(imageLoad(colorimg5, p).r).rgb);
}
#endif
