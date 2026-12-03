#define WL_RAW_RASTER_READ
#define RT_WATER_MATCH_LIGHTING
// Water optical stage 9: reflected radiance.
/* RENDERTARGETS: 15 */
#define SIMPLE_VARYING in
layout(location=0) out vec4 fullOut0;
#define RT_WATER_COLOUR_MIPS
const bool colortex6MipmapEnabled = true;
// Reflection needs sky, surface access and air transport, without scene tracing.
#include "/lib/atmosphere/clouds_water.glsl"
#include "/lib/core/space_forward.glsl"
#include "/lib/lighting/shadow_filter_water.glsl"
#include "/lib/water/surface_access.glsl"
#include "/lib/water/mirror_normal.glsl"
#include "/lib/water/reflected_environment.glsl"
#include "/lib/atmosphere/reflected_air.glsl"
uniform sampler2D colortex6;
uniform sampler2D colortex9;
uniform sampler2D colortex15;
uniform sampler2D depthtex2;
#include "/lib/water/lightmap_snapshot.glsl"
#include "/lib/reflections/bsl_water_reflection.glsl"

// Resolve reflection separately from refraction to keep both programs within
// native driver instruction limits. Preserve the pre-hand source underwater.
void main() {
    ivec2 pixel = ivec2(gl_FragCoord.xy);
    if (isEyeInWater != 0) {
        fullOut0 = texelFetch(colortex15, pixel, 0);
        return;
    }
    fullOut0 = vec4(0.0);
    vec4 surface = waterSurfaceAtPixel(colortex9, pixel);
    if (surface.a <= 0.001 || WATER_REFLECTION_STRENGTH <= 0.0) return;
    if (any(notEqual(rtWaterAnchor(colortex9, pixel), pixel))) return;
    vec2 uv = gl_FragCoord.xy / vec2(viewWidth, viewHeight);
    vec3 position = waterSurfacePosition(uv, surface.a);
    vec3 world = viewToAbsoluteWorld(position);
    vec3 mirrorNormal = waterMirrorNormal(position, world, waterImpactSlope(position, world, surface.b));
    vec3 direction = reflect(normalize(position), mirrorNormal);
    vec3 receiver;
    vec4 reflected = traceBslWaterReflection(colortex6, depthtex2, position, mirrorNormal, receiver);
    if (reflected.a > 0.0) {
        // C6 is intrinsic surface radiance. Transport it through the reflected
        // air segment before Fresnel composition; C11 handles eye-to-water air.
        vec3 segment = receiver - position;
        reflected.rgb = reflectionAirMedium(reflected.rgb, length(segment), segment, position);
    }
    // Complete reflection coverage needs no background sky contribution.
    if (reflected.a >= 1.0) {
        fullOut0 = vec4(reflected.rgb, 1.0);
        return;
    }
    vec3 sky = waterEnvironment(viewToAbsoluteWorld(position),
        mat3(gbufferModelViewInverse) * direction, bslWaterSkyWeight(surface.b), false);
    // The BSL result is already blended with the sky. Do not run the former
    // geometry/environment fallback or reinterpret alpha as a hit distance.
    fullOut0 = vec4(mix(sky, reflected.rgb, reflected.a), 1.0);
}
