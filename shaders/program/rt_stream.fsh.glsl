#define WL_RAW_RASTER_READ
#include "/settings.glsl"
#include "/lib/uniforms.glsl"
#include "/lib/atmosphere/clouds_water.glsl"
#include "/lib/core/space_forward.glsl"
#include "/lib/rt/radiance.glsl"
#include "/lib/atmosphere/reflected_air.glsl"
layout(rgba32ui) uniform uimage2D rtStreamImage;
uniform sampler2D depthtex0;
/* RENDERTARGETS: 0 */
uniform sampler2D colortex0;
layout(location=0) out vec4 resolvedColour;

// Flowing water publishes its unresolved reflection after native blending.
// Resolve it once on the same ray and verify the current frontmost depth.
void main() {
    ivec2 pixel = ivec2(gl_FragCoord.xy);
    resolvedColour = texelFetch(colortex0, pixel, 0);
    if (any(greaterThanEqual(pixel, imageSize(rtStreamImage)))) return;
    uvec4 record = imageLoad(rtStreamImage, pixel);
    if (record.y == 0u) return;
    vec2 uv = (vec2(pixel) + 0.5) / vec2(viewWidth, viewHeight);
    vec3 origin = screenToView(uv, texelFetch(depthtex0, pixel, 0).r);
    vec3 delta = vec3(0.0);
    // Polished translucent solids carry a roughness alongside their linear
    // depth. Water keeps its original full-precision interface depth.
    bool solid = (record.y & 0x80000000u) != 0u;
    vec2 material = unpackHalf2x16(record.y & 0x7fffffffu);
    float savedDepth = solid ? material.x : uintBitsToFloat(record.y);
    if (abs(-origin.z - savedDepth) < max(0.008, savedDepth * (solid ? 0.0007 : 0.0002))) {
        vec3 normal = decodeNormal(unpackUnorm2x16(record.x));
        vec3 direction = normalize(reflect(normalize(origin), normal));
        vec3 ray = normalize(mat3(gbufferModelViewInverse) * direction);
        vec3 start = (gbufferModelViewInverse * vec4(origin, 1.0)).xyz + fract(cameraPosition) + ray * 0.02;
        RtHit hit;
        if (rtFirstHit(start, ray, 72.0, hit) == RT_HIT) {
            float footprint = (length(origin) + hit.distance) * 2.0
                * abs(gbufferProjectionInverse[1][1]) / max(viewHeight, 1.0);
            if (solid) footprint += hit.distance * material.y * material.y;
            rtFilterMirrorTexel(hit, ray, footprint);
            vec3 pos;
            vec3 outgoing = rtMirrorLighting(start, ray, hit, shadowtex0, pos);
            if (isEyeInWater == 0)
                outgoing = reflectionAirMedium(outgoing, hit.distance, direction * hit.distance, origin);
            vec2 blueWeight = unpackHalf2x16(record.w);
            vec3 old = vec3(unpackHalf2x16(record.z), blueWeight.x);
            delta = (outgoing - old) * blueWeight.y;
        }
    }
    resolvedColour.rgb += delta;
    imageStore(rtStreamImage, pixel, uvec4(packHalf2x16(delta.rg), record.y,
        packHalf2x16(vec2(delta.b, 0.0)), 0u));
}
