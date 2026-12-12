#ifndef LUCULENT_RT_RADIANCE
#define LUCULENT_RT_RADIANCE
#include "/lib/rt/trace.glsl"
#include "/lib/rt/material_emission.glsl"
#include "/lib/rt/lights.glsl"
#include "/lib/lighting/local_volume.glsl"

#include "/lib/lighting/shadow_transmission_inputs.glsl"

// Secondary surface lighting queries the same current native shadow graph.
vec3 rtSunVisibility(RtHit hit, vec3 position, sampler2D depths) {
#if SIMPLE_DIMENSION == 0
    vec3 normal = hit.normal;
    vec3 rel = position - fract(cameraPosition) + normal * 0.035;
    vec4 clip = shadowProjection * shadowModelView * vec4(rel, 1.0);
    vec3 uv = distortShadow(clip.xyz / clip.w) * 0.5 + 0.5;
    if (any(lessThan(uv, vec3(0.0))) || any(greaterThan(uv, vec3(1.0)))) return vec3(0.0);
    ivec2 size = textureSize(depths, 0);
    vec2 coordinate = uv.xy * vec2(size) - 0.5;
    ivec2 base = ivec2(floor(coordinate));
    vec2 f = fract(coordinate);
    vec3 visibility[4];
    float receiver = uv.z - 0.00025;
    for (int i = 0; i < 4; ++i) {
        ivec2 tap = clamp(base + ivec2(i & 1, i >> 1), ivec2(0), size - 1);
        visibility[i] = vec3(1.0);
        if (receiver > texelFetch(depths, tap, 0).r) {
            vec4 caster = texelFetch(shadowcolor0, tap, 0);
            bool transparent = abs(caster.a - 0.5) < 0.125 && receiver <= texelFetch(shadowtex1, tap, 0).r;
#if ENABLE_COLOURED_LIGHTING == 1
            visibility[i] = transparent ? caster.rgb : vec3(0.0);
#else
            visibility[i] = transparent ? vec3(dot(caster.rgb, vec3(0.2126, 0.7152, 0.0722))) : vec3(0.0);
#endif
        }
    }
    return mix(mix(visibility[0], visibility[1], f.x), mix(visibility[2], visibility[3], f.x), f.y);
#else
    return vec3(0.0);
#endif
}

vec3 rtSunlight(RtHit hit, vec3 position, sampler2D depths) {
#if SIMPLE_DIMENSION == 0
    vec3 normal = hit.normal;
    vec3 dir = normalize(mat3(gbufferModelViewInverse) * shadowLightPosition);
    vec3 visible = rtSunVisibility(hit, position, depths);
    // A probe can update on either side of the sun/moon shadow-map switch.
    // Fade each source through the horizon as in the primary lighting pass.
    float sunHeight = dot(normalize(sunPosition), normalize(upPosition));
    vec3 sunlight = vec3(1.0, 0.89, 0.74) * smoothstep(0.0, 0.04, sunHeight);
    vec3 moonlight = vec3(0.055, 0.073, 0.11) * smoothstep(0.0, 0.04, -sunHeight);
    return (sunlight + moonlight) * visible * max(dot(normal, dir), 0.0)
        * (1.0 - 0.75 * rainStrength);
#else
    return vec3(0.0);
#endif
}

vec3 rtOutgoing(RtHit hit, vec3 position, vec3 sunVisibility) {
    vec3 block = vec3(0.0);
#if ENABLE_COLOURED_LIGHTING == 1 || GI_QUALITY > 0
    block = wlSurface(position + floor(cameraPosition), hit.normal);
    block += rtHandLighting(position, hit.normal);
#endif
    vec3 sky = pow(max(skyColor, vec3(0.0)), vec3(2.2)) * hit.light.y * hit.light.y * 0.28;
    float emission = hit.light.z * rtMaterialEmission(hit, 1.0);
    vec3 light = sky + block + sunVisibility + emission * 1.8;
    if ((rtTriangles[hit.triangle].flags & rtPlayerBit) != 0u) {
        light += max(0.0, MIN_AMBIENT_LIGHT - luma(light));
    }
    return hit.albedo * light;
}
#ifdef RT_WATER_MATCH_LIGHTING
#include "/lib/lighting/lighting_transport.glsl"

// Light a native mirror hit with the primary surface's diffuse model. The
// world hit supplies geometry, lightmap levels and the live material emission.
vec3 rtWaterMirrorOutgoing(RtHit hit, vec3 position, sampler2D depths) {
    // Match the visible terrain when the reflected receiver leaves the screen.
    bool terrain = !hit.glass && (rtTriangles[hit.triangle].flags & 1u) == 0u;
    float directGain = terrain ? surfaceDirectLightGain : 1.0;
    vec2 lightmap = hit.light.xy * (15.0 / 16.0) + (0.5 / 16.0);
    samplingWaterCaster = true;
    vec3 ambient = surfaceAmbient(lightmap, 1.0);
    samplingWaterCaster = false;
#if ENABLE_COLOURED_LIGHTING == 1
    vec3 local = wlSurface(position + floor(cameraPosition), hit.normal) * COLOURED_LIGHT_INTENSITY;
    ambient += local * directGain - blockLightRadiance(lightmap);
    ambient += rtHandLighting(position, hit.normal);
#endif
    vec3 direct = vec3(0.0);
#if SIMPLE_DIMENSION == 0
    float exposure = smoothstep(0.08, 0.85, lightmapLevel(lightmap.y));
    ambient += twilightIrradiance(hit.normal) * exposure * AMBIENT_STRENGTH;
    vec3 normal = normalize(mat3(gbufferModelView) * hit.normal);
    float daylight = smoothstep(0.60, 0.96, lightmapLevel(lightmap.y));
    if (daylight > 0.0) {
        direct = getSunLightColor() * max(dot(normal, normalize(sunPosition)), 0.0)
            + getMoonLightColor() * max(dot(normal, normalize(moonPosition)), 0.0);
        direct *= daylight * rtSunVisibility(hit, position, depths) * directGain;
    }
#else
    ambient += dimensionAmbient(hit.normal) * AMBIENT_STRENGTH;
#endif
    float minimum = MIN_AMBIENT_LIGHT * (0.75 + 0.25 * max(hit.normal.y, 0.0));
    ambient += max(minimum - luma(ambient), 0.0);
    float emission = rtMaterialEmission(hit, hit.light.w) * ORE_GLOW_STRENGTH * 4.0;
    return hit.albedo * (ambient + direct + emission);
}
#endif

// Continue through glass while preserving its surface reflection and colour
// attenuation. If coverage ends, use only locally observed surface lighting.
vec3 rtMirrorLighting(vec3 start, vec3 ray, RtHit first, sampler2D depths, out vec3 lastPoint) {
    RtHit hit = first;
    vec3 result = vec3(0.0);
    vec3 throughput = vec3(1.0);
    for (int layer = 0; layer < 4; ++layer) {
        lastPoint = start + ray * hit.distance;
#ifdef RT_WATER_MATCH_LIGHTING
        vec3 lit = rtWaterMirrorOutgoing(hit, lastPoint, depths);
#else
        vec3 lit = rtOutgoing(hit, lastPoint, rtSunlight(hit, lastPoint, depths));
#endif
        if (!hit.glass) return result + throughput * lit;
        float cosine = max(dot(-ray, hit.normal), 0.0);
        float fresnel = 0.04 + 0.96 * pow(1.0 - cosine, 5.0);
        result += throughput * lit * fresnel;
        throughput *= (1.0 - fresnel) * rtInterfaceTransfer(hit, ray);
        start = lastPoint + ray * 0.003;
        if (rtFirstHit(start, ray, 48.0, hit) != RT_HIT) return result + throughput * lit;
    }
    return result;
}
#endif
