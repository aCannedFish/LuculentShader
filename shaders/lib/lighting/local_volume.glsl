// Native near-scene occupancy is used by probes and water. Coloured direct lighting is world indexed.
#ifndef SIMPLE_CONVENTIONAL_LPV_GLSL
#define SIMPLE_CONVENTIONAL_LPV_GLSL
#include "/lib/rt/native_cells.glsl"

#if ENABLE_COLOURED_LIGHTING == 1 || GI_QUALITY > 0
#include "/lib/rt/world_cache.glsl"
// Volumetric media query the same world-space radiance as opaque surfaces.
vec3 lpvSample(vec3 world) {
    return wlSurface(world, vec3(0.0, 1.0, 0.0));
}

// Smooth finite-range attenuation depends on each emitter's own level. A nearby
// lamp cannot extend another colour's range by raising the native maximum level.
float lpvSourceEnergy(float distance, float emission) {
    float fraction = clamp(distance / max(emission, 1.0), 0.0, 1.0);
    float cutoff = 1.0 - fraction * fraction * fraction * fraction;
    return 4.0 * BLOCK_LIGHT_STRENGTH * emission / 15.0 * cutoff * cutoff
        / (1.0 + (BLOCK_LIGHT_FALLOFF / 6.0) * (distance + 2.0) * (distance + 2.0));
}

#include "/lib/rt/held_light.glsl"

vec3 lpvBlockLight(vec3 viewPosition, vec3 normalView, vec3 nativeRadiance) {
    vec3 point = (gbufferModelViewInverse * vec4(viewPosition, 1.0)).xyz + fract(cameraPosition);
    vec3 normal = normalize(mat3(gbufferModelViewInverse) * normalView);
    vec3 held = rtHandLighting(point, normal);
#if defined(WL_TERRAIN_RECEIVER) && ENABLE_COLOURED_LIGHTING == 1
    vec3 captured = wlTerrainIrradiance * surfaceDirectLightGain;
    return mix(nativeRadiance, captured, COLOURED_LIGHT_INTENSITY) + held;
#else
    vec3 world = (gbufferModelViewInverse * vec4(viewPosition, 1.0)).xyz + cameraPosition;
    return mix(nativeRadiance, wlSurface(world, normal), COLOURED_LIGHT_INTENSITY) + held;
#endif
}
#endif
#endif
