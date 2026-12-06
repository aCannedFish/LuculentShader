// The primary camera ray owns the bottom and shore silhouettes. Only reflected
// light and the underwater view into air query another direction.
#ifndef LUCULENT_RIVER_COMPOSITION
#define LUCULENT_RIVER_COMPOSITION
#define SIMPLE_VARYING in
layout(location=0) out vec4 fullOut0;
#include "/lib/atmosphere/clouds_water.glsl"
#include "/lib/atmosphere/sky_background_water.glsl"
#include "/lib/lighting/shadow_filter_water.glsl"
#include "/lib/water/surface_access.glsl"
#include "/lib/water_interface.glsl"
#include "/lib/water/river_medium.glsl"
#include "/lib/water/river_waves.glsl"
#include "/lib/surface/transparency.glsl"
#include "/lib/atmosphere/volume_resolution.glsl"
#include "/lib/weather/weather.glsl"

uniform sampler2D colortex0;
uniform sampler2D colortex4;
uniform sampler2D colortex6;
uniform sampler2D colortex7;
uniform sampler2D colortex9;
uniform sampler2D colortex15;
uniform sampler2D depthtex0;
uniform sampler2D depthtex1;
uniform sampler2D depthtex2;
in vec3 vRiverScatter;

// The atmosphere also clips to the rasterized interface. Read an actual texel
// so a weighted depth cannot grow a fictitious surface across a dry bank.
vec4 readWaterSurface(sampler2D geometry, vec2 uv) {
    ivec2 size = textureSize(geometry, 0);
    return waterSurfaceAtPixel(geometry, clamp(ivec2(uv * vec2(size)), ivec2(0), size - 1));
}
#include "/lib/water/water_shafts_filter.glsl"
#include "/lib/atmosphere/atmosphere_media_water.glsl"
#include "/lib/atmosphere/volume_reconstruction.glsl"

vec3 riverNormal(vec2 packedNormal) {
    vec2 p = packedNormal * 2.0 - 1.0;
    vec3 n = vec3(p, 1.0 - abs(p.x) - abs(p.y));
    n.xy += vec2(p.x < 0.0 ? 1.0 : -1.0, p.y < 0.0 ? 1.0 : -1.0) * max(-n.z, 0.0);
    return normalize(n);
}

// A falling sheet has air behind its native fluid cell. Bound its optical
// thickness by the first cell exit rather than fogging an entire valley.
float riverSheetDistance(vec3 position, vec3 ray) {
    vec3 start = fract(position + ray * 0.001);
    vec3 remaining = mix(start, 1.0 - start, step(vec3(0.0), ray));
    vec3 travel = remaining / max(abs(ray), vec3(0.000001));
    return min(min(travel.x, travel.y), travel.z) + 0.001;
}

// Solar focusing changes irradiance on the actual bottom. The determinant of
// the wave-slope mapping gives relative flux; filtering bounds unresolved folds.
float riverCaustic(vec3 receiver, float depth, float footprint, float sunlight) {
#if SIMPLE_DIMENSION == 0 && ENABLE_WATER_WAVES == 1
    if (WATER_CAUSTICS_STRENGTH <= 0.0 || sunlight <= 0.0 || depth <= 0.0) return 1.0;
    vec3 sun = normalize(mat3(gbufferModelViewInverse) * sunPosition);
    if (sun.y <= 0.0) return 1.0;
    float eta = 1.0 / 1.333;
    vec3 down = refract(-sun, vec3(0.0, 1.0, 0.0), eta);
    float path = depth / max(-down.y, 0.1);
    vec2 entry = mod(cameraPosition.xz, 1024.0) + receiver.xz - down.xz * path;
    vec2 slope;
    vec3 curvature;
    riverWaveField(entry, frameTimeCounter, max(footprint, 0.025 * path), slope, curvature);
    float focus = path * (-down.y - eta * sun.y);
    float determinant = (1.0 + focus * curvature.x) * (1.0 + focus * curvature.z)
                      - focus * focus * curvature.y * curvature.y;
    float gain = clamp(1.0 / max(abs(determinant), 0.45), 0.65, 1.65);
    float strength = smoothstep(0.04, 0.28, sun.y) * sunlight * exp(-0.14 * path);
    return 1.0 + (gain - 1.0) * strength * WATER_CAUSTICS_STRENGTH;
#else
    return 1.0;
#endif
}

// The finite angular size of the source and the normal footprint broaden the
// highlight. The incoming sun and moon share the captured surface shadow.
vec3 riverHighlight(vec3 n, vec3 view, vec3 light, vec3 radiance, float alpha2) {
    float nl = max(dot(n, light), 0.0);
    if (nl <= 0.0) return vec3(0.0);
    float nv = max(dot(n, view), 0.001);
    vec3 halfVector = safeNormalize(view + light, n);
    float nh = max(dot(n, halfVector), 0.0);
    float d = nh * nh * (alpha2 - 1.0) + 1.0;
    float visibility = 0.5 / max(nl * sqrt(nv * nv * (1.0 - alpha2) + alpha2)
        + nv * sqrt(nl * nl * (1.0 - alpha2) + alpha2), 0.0001);
    float fresnel = waterDielectricFresnel(clamp(dot(view, halfVector), 0.0, 1.0), 1.0 / 1.333);
    return radiance * (nl * fresnel * visibility * alpha2 / (3.141593 * d * d));
}

// Resolve clear water against the exact camera pixel. Keep the solid HDR
// colour, its depth, the material tag and any submerged transparent layer paired.
vec3 riverSurface(vec2 uv, ivec2 pixel, vec4 surface, vec3 position, vec3 normal,
                  float normalVariance, vec4 submergedLayer, vec3 glassCorrection) {
    float depth = texelFetch(depthtex2, pixel, 0).r;
    vec3 receiverView = screenToView(uv, min(depth, 0.999999));
    vec3 receiver = (gbufferModelViewInverse * vec4(receiverView, 1.0)).xyz;
    vec3 relative = (gbufferModelViewInverse * vec4(position, 1.0)).xyz;
    vec3 incident = normalize(position);
    float path = depth < 0.999999 ? max(dot(receiverView - position, incident), 0.0) : far;
    float encoded = imageLoad(colorimg1, pixel).g;
    float sun = clamp(abs(encoded) - 1.0, 0.0, 1.0);
    bool sheet = encoded < 0.0;
    if (sheet) {
        vec3 ray = mat3(gbufferModelViewInverse) * incident;
        path = min(path, riverSheetDistance(fract(cameraPosition) + relative, ray));
    }
    vec4 nativeBed = texelFetch(colortex6, pixel, 0);
    vec3 bed = nativeBed.rgb;
    float footprint = max(0.001, -receiverView.z * 2.0 * abs(gbufferProjectionInverse[1][1]) / viewHeight);
    bool floorFace = int(fract(nativeBed.a) * 16.0) == 3;
    if (!sheet && floorFace && depth < 0.999999)
        bed *= riverCaustic(receiver, max(relative.y - receiver.y, 0.0), footprint, sun);
    submergedLayer.rgb += glassCorrection * submergedLayer.a;
    bed = applyTransparentLayer(bed, submergedLayer);
    vec3 scatter = texelFetch(colortex7, pixel, 0).rgb;
    vec3 transmitted = riverVolume(bed, scatter, path);
    float f = waterDielectricFresnel(abs(dot(-incident, normal)), 1.0 / 1.333) * WATER_REFLECTION_STRENGTH;
    vec3 reflection = f > 0.0001 ? rtReadMirror(colortex15, colortex9, pixel) : vec3(0.0);
    vec3 colour = mix(transmitted, reflection * WATER_REFLECTION_BRIGHTNESS, f);
#if SIMPLE_DIMENSION == 0
    if (sun > 0.0 && WATER_SPECULAR_STRENGTH * WATER_REFLECTION_STRENGTH > 0.0) {
        float alpha2 = max(0.0016, pow(WATER_ROUGHNESS, 4.0)) + min(normalVariance, 0.04);
        vec3 glint = riverHighlight(normal, -incident, normalize(sunPosition), getSunLightColor(), alpha2);
        glint += riverHighlight(normal, -incident, normalize(moonPosition), getMoonLightColor(), alpha2);
        colour += glint * sun * WATER_SPECULAR_STRENGTH * WATER_REFLECTION_STRENGTH;
    }
#endif
    return applyFog(colour, length(position));
}

// Below the surface, preserve native geometry and the first-person viewmodel.
// Only pixels actually looking through the interface receive the exit/TIR pair.
vec3 riverUnderwater(vec2 uv, ivec2 pixel, float closestDepth, vec4 surface) {
    float opaqueDepth = texelFetch(depthtex1, pixel, 0).r;
    vec3 opaque = screenToView(uv, min(opaqueDepth, 0.999999));
    vec3 colour = texelFetch(colortex0, pixel, 0).rgb;
    float path = opaqueDepth < 0.999999 ? length(opaque) : far;
    vec4 layer = waterScreenLayer(uv);
    if (surface.a > 0.001 && (opaqueDepth >= 0.999999 || surface.a < -opaque.z)) {
        vec3 position = waterSurfacePosition(uv, surface.a);
        vec4 air = texelFetch(colortex7, pixel, 0);
        vec3 reflected = rtReadMirror(colortex15, colortex9, pixel);
        colour = mix(reflected, air.rgb, clamp(air.a, 0.0, 1.0));
        path = length(position);
        if (transparentLayerInFront(-screenToView(uv, closestDepth).z, surface.a, layer.a))
            colour = applyTransparentLayer(colour, layer);
    } else if (opaqueDepth < 0.999999 && opaqueDepth == texelFetch(depthtex2, pixel, 0).r) {
        vec4 bed = texelFetch(colortex6, pixel, 0);
        if (int(fract(bed.a) * 16.0) == 3) {
            vec3 relative = (gbufferModelViewInverse * vec4(opaque, 1.0)).xyz;
            float thickness = max(estimateUnderwaterDepth() - relative.y, 0.0);
            float footprint = -opaque.z * 2.0 * abs(gbufferProjectionInverse[1][1]) / viewHeight;
            vec4 sunClip = shadowProjection * shadowModelView * vec4(relative, 1.0);
            vec3 up = mat3(gbufferModelView) * vec3(0.0, 1.0, 0.0);
            float sun = (WATER_CAUSTICS_STRENGTH > 0.0 ? sampleSoftDirectionalShadow(shadowtex1, sunClip, up, path) : 0.0)
                      * clamp(float(eyeBrightnessSmooth.y) / 240.0, 0.0, 1.0) * (1.0 - rainStrength);
            colour *= riverCaustic(relative, thickness, footprint, sun);
        }
    }
    return riverVolume(colour, vRiverScatter, path) + sampleWaterShafts(uv, path);
}
#endif
