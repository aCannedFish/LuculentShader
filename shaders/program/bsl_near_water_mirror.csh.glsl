// Fill only the unresolved part of an air-side BSL reflection. C15 retains
// the native screen contribution and the actual coverage it already found.
#define WL_RAW_RASTER_READ
#define RT_WATER_MATCH_LIGHTING
#define WATER_REFLECTION_COMPUTE
#include "/settings.glsl"
#if SIMPLE_DIMENSION == 0 && DEBUG_VIEW == 0 && (ENABLE_COLOURED_LIGHTING == 1 || GI_QUALITY > 0)
#define RT_NEAR_WATER_ALPHA_OPENING
#endif
#include "/lib/atmosphere/clouds_water.glsl"
#include "/lib/core/space_forward.glsl"
#include "/lib/water/surface_access.glsl"
#include "/lib/water/lightmap_snapshot.glsl"
#include "/lib/rt/radiance.glsl"
layout(local_size_x = 8, local_size_y = 8) in;
const vec2 workGroupsRender = vec2(1.0, 1.0);
layout(rgba16f) uniform image2D colorimg15;
uniform sampler2D colortex9;
#define RT_NATIVE_WATER_COVERAGE_WRITE
#include "/lib/water/native_reflection_coverage.glsl"

#if ENABLE_COLOURED_LIGHTING == 1 || GI_QUALITY > 0
// Read the same current atlas rectangle proof used by world light capture.
// An unknown row, a mask atlas or a newly seen rectangle remains unresolved.
bool nearWaterOpaqueSprite(RtTriangle triangle) {
    vec2 a = unpackUnorm2x16(triangle.uvA);
    vec2 b = unpackUnorm2x16(triangle.uvB);
    vec2 c = unpackUnorm2x16(triangle.uvC);
    ivec2 atlas = textureSize(rtBlockAtlas, 0);
    vec2 size = vec2(atlas);
    ivec2 first = clamp(ivec2(floor(min(a, min(b, c)) * size + 0.125)), ivec2(0), atlas - 1);
    ivec2 last = clamp(ivec2(ceil(max(a, max(b, c)) * size - 0.125)), first + 1, atlas);
    if (any(greaterThan(last - first, ivec2(64)))) return false;
    uint key = 1u + uint(first.x) + (uint(first.y) << 16u);
    uint end = uint(last.x) + (uint(last.y) << 16u);
    uint slot = wlHash(key ^ wlHash(end)) & (wlSpriteCount - 1u);
    for (int i = 0; i < 4; ++i) {
        uvec4 proof = wlReadSpriteProof(slot);
        if (proof.x == key && proof.y == end)
            return proof.w == uint(frameCounter) && (proof.z & wlOpaqueSpriteBit) != 0u;
        if (proof.x == 0u) return false;
        slot = (slot + 1u) & (wlSpriteCount - 1u);
    }
    return false;
}
// The first experiment changes only genuinely offscreen source points.
// Fade over a handful of actual viewport pixels at the screen boundary.
float nearWaterOffscreenWeight(vec3 nativePoint) {
    vec3 relative = nativePoint - fract(cameraPosition);
    vec4 clip = gbufferProjection * gbufferModelView * vec4(relative, 1.0);
    if (clip.w <= near) return 1.0;
    vec2 outside = (abs(clip.xy / clip.w) - 1.0) * vec2(viewWidth, viewHeight) * 0.5;
    return smoothstep(0.0, 4.0, max(outside.x, outside.y));
}

// Reportable exit codes keep unknown geometry, alpha and media independent
// in the paired native witness. Only an observed first opaque hit adds light.
uint nearWaterMirror(vec3 start, vec3 ray, vec3 origin, out vec3 colour,
                     out float distance, out float weight, out bool cutoutOpening) {
    colour = vec3(0.0);
    distance = 0.0;
    weight = 0.0;
    cutoutOpening = false;
    if (!rtInGrid(rtBin(start))) return 2u;
    RtHit hit;
#ifdef RT_NEAR_WATER_ALPHA_OPENING
    rtWaterRejectedAlphaDistance = 1e30;
#endif
    int state = rtFirstHit(start, ray, 32.0, hit);
    if (state != RT_HIT) return state == RT_CLEAR ? 3u : (state == RT_UNKNOWN ? 2u : 4u);
#ifdef RT_NEAR_WATER_ALPHA_OPENING
    cutoutOpening = rtWaterRejectedAlphaDistance + 0.001 < hit.distance;
#endif
    distance = hit.distance + 0.02;
    RtTriangle triangle = rtTriangles[hit.triangle];
    if (hit.glass || (triangle.flags & 18u) != 0u) return 5u;
    if ((triangle.flags & (5u | rtTriangleLavaBit)) != 0u
        || unpackUnorm4x8(triangle.tint).a < 0.999) return 6u;
    vec3 point = start + ray * hit.distance;
    float outside = nearWaterOffscreenWeight(point);
    if (outside <= 0.0) return 7u;
    if (!nearWaterOpaqueSprite(triangle)) return 8u;

    float footprint = (length(origin) + distance) * 2.0 * abs(gbufferProjectionInverse[1][1])
        * float(RT_OPTICS_STRIDE) / max(viewHeight, 1.0);
    rtFilterMirrorTexel(hit, ray, footprint);
    colour = rtWaterMirrorOutgoing(hit, point, shadowtex0);
    weight = outside;
    return 1u;
}

void main() {
    if (ENABLE_COLOURED_LIGHTING == 0 && GI_QUALITY <= 0) return;
    if (isEyeInWater != 0 || WATER_REFLECTION_STRENGTH <= 0.0) return;
    ivec2 pixel = ivec2(gl_GlobalInvocationID.xy);
    if (any(greaterThanEqual(pixel, imageSize(colorimg15)))) return;
    ivec2 size = imageSize(colorimg15);
    if (any(notEqual(size, textureSize(colortex9, 0)))
        || any(notEqual(size, imageSize(colorimg1)))
        || any(notEqual(size, ivec2(round(vec2(viewWidth, viewHeight)))))) return;
#ifdef RT_NATIVE_WATER_COVERAGE
    bool scratch = nativeWaterCoverageExtent(size);
    bool epochPixel = all(equal(pixel, ivec2(0)));
    if (scratch && epochPixel) imageStore(rtShallowBed, pixel, nativeWaterCoverageEpoch());
    scratch = scratch && !epochPixel;
    vec4 rasterWater = texelFetch(colortex9, pixel, 0);
    bool water = rasterWater.a >= 0.5 && rasterWater.b > 0.0;
    if (scratch && water) imageStore(rtShallowBed, pixel, vec4(0.0));
#endif
    vec4 traced = imageLoad(colorimg15, pixel);
    if (traced.a < 1.0 || traced.a >= 2.0) return;
#ifdef RT_NATIVE_WATER_COVERAGE
    if (!water) return;
    vec4 surface = vec4(rasterWater.rg, imageLoad(colorimg1, pixel).r, rasterWater.b);
#else
    vec4 surface = waterSurfaceAtPixel(colortex9, pixel);
#endif
    if (surface.a <= 0.0 || imageLoad(colorimg1, pixel).g <= 0.5) return;
    vec2 uv = (vec2(pixel) + 0.5) / vec2(viewWidth, viewHeight);
    vec3 origin = waterSurfacePosition(uv, surface.a);
    vec3 reflected = reflect(normalize(origin), decodeNormal(surface.xy));
    vec3 ray = normalize(mat3(gbufferModelViewInverse) * reflected);
    if (ray.y <= 0.005) return;
    vec3 waterPoint = viewToWorld(origin) + fract(cameraPosition);
    vec3 colour;
    float distance, weight;
    bool cutoutOpening;
    uint source = nearWaterMirror(waterPoint + 0.02 * ray, ray, origin, colour, distance, weight, cutoutOpening);
    if (source == 1u) {
        float filled = (2.0 - traced.a) * weight;
#ifdef RT_NATIVE_WATER_COVERAGE
        if (scratch) {
            imageStore(rtShallowBed, pixel, vec4(filled * colour, cutoutOpening ? -filled : filled));
            if (cutoutOpening) return;
        }
#endif
        imageStore(colorimg15, pixel, vec4(traced.rgb + filled * colour, traced.a + filled));
    }
}
#else
void main() {}
#endif
