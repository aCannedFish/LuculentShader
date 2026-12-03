// Air-side reflection normal stays separate from the Snell interface normal.
#ifndef LIB_WATER_MIRROR_NORMAL_GLSL
#define LIB_WATER_MIRROR_NORMAL_GLSL
#include "/lib/reflections/bsl_water_surface.glsl"
#include "/lib/weather/weather.glsl"
#include "/lib/weather/rain_ripples.glsl"

// Reflections and refraction see the same impact at the same world position.
// A coarse optical grid and a grazing sightline both widen the projected sample.
vec2 waterImpactSlope(vec3 position, vec3 world, float sky) {
    float exposure = smoothstep(0.95, 0.995, sky);
    if (exposure <= 0.0 || weatherRainAmount() <= 0.001) return vec2(0.0);
    vec3 up = mat3(gbufferModelView) * vec3(0.0, 1.0, 0.0);
    float cosine = max(abs(dot(normalize(position), up)), 0.10);
    float width = -position.z * 2.0 * abs(gbufferProjectionInverse[1][1])
        * float(RT_OPTICS_STRIDE) / (max(viewHeight, 1.0) * cosine);
    return exposure * rainRippleSlope(world.xz, frameTimeCounter, max(width, 0.018));
}

vec3 waterMirrorNormal(vec3 position, vec3 world, vec2 rainSlope) {
    vec3 normal = bslWaterReflectionNormal(position, world, vec3(0.0, 1.0, 0.0));
    if (all(equal(rainSlope, vec2(0.0)))) return normal;
    return normalize(normal + mat3(gbufferModelView) * vec3(-rainSlope.x, 0.0, -rainSlope.y));
}
#endif
