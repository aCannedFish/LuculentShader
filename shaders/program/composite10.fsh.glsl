#define WL_RAW_RASTER_READ
#define RT_WATER_MATCH_LIGHTING
// Water optical stage 10: transmitted radiance.
/* RENDERTARGETS: 7 */
#include "/lib/water/native_optics.glsl"
#include "/lib/labpbr_decode.glsl"
#include "/lib/pbr_height.glsl"
#include "/lib/transparent_pbr.glsl"
#include "/lib/water_glass.glsl"

#include "/lib/rt/transmission.glsl"
#if DEBUG_VIEW == 0 && RT_OPTICS_STRIDE > 1
uniform sampler2D colortex10;
#endif

// Save one shaded receiver per water pixel. The composition pass integrates
// their coverage before applying this pixel's Fresnel, fog and weather.
void main() {
    ivec2 pixel = ivec2(gl_FragCoord.xy);
    vec2 uv = gl_FragCoord.xy / vec2(viewWidth, viewHeight);
    vec4 surface = waterSurfaceAtPixel(colortex9, ivec2(gl_FragCoord.xy));
    fullOut1 = vec4(0.0);
    if (isEyeInWater == 1) {
        fullOut0 = texelFetch(colortex7, pixel, 0);
        return;
    }
    if (isEyeInWater != 0 || surface.a <= 0.001) {
        fullOut0 = vec4(0.0);
        return;
    }
#if RT_OPTICS_STRIDE > 1
    ivec2 anchor = rtWaterAnchor(colortex9, pixel);
    if (any(notEqual(anchor, pixel))) {
        // Tag skipped pixels for reconstruction before normal Fresnel mixing.
        fullOut0 = vec4(0.0, 0.0, 0.0, -1.0);
        return;
    }
#endif
    vec3 position = waterSurfacePosition(uv, surface.a);
    vec3 world = viewToAbsoluteWorld(position);
    vec3 normal = waterInterfaceNormal(position, world, waterImpactSlope(position, world, surface.b));
#if DEBUG_VIEW == 0 && RT_OPTICS_STRIDE > 1
    vec3 scatter = texelFetch(colortex7, pixel, 0).rgb;
    // Match the forward lighting inputs at each native transmission sample.
    // The sky-light column is captured before translucent drawing.
    vec3 lighting = texelFetch(colortex10, pixel, 0).rgb;
    samplingWaterCaster = true;
    scatter = waterDiffuse(scatter, decodeWaterNormal(surface.xy), lighting.xy, lighting.z, position);
    samplingWaterCaster = false;
    fullOut0 = vec4(rtWaterBed(uv, position, normal, scatter), 0.0);
#else
    fullOut0 = vec4(rtWaterBed(uv, position, normal, texelFetch(colortex7, pixel, 0).rgb), 0.0);
#endif
}
