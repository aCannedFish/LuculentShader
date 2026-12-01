#ifndef LUCULENT_RT_RADIANCE
#define LUCULENT_RT_RADIANCE
#include "/lib/rt/trace.glsl"
#include "/lib/rt/lights.glsl"
#include "/lib/lighting/local_volume.glsl"

// Secondary surface lighting uses the current native shadow map for the sun.
vec3 rtSunlight(RtHit hit, vec3 position, sampler2D depths) {
#if SIMPLE_DIMENSION == 0
    vec3 normal = hit.normal;
    vec3 dir = normalize(mat3(gbufferModelViewInverse) * shadowLightPosition);
    vec3 rel = position - fract(cameraPosition) + normal * 0.035;
    vec4 clip = shadowProjection * shadowModelView * vec4(rel, 1.0);
    vec3 uv = distortShadow(clip.xyz / clip.w) * 0.5 + 0.5;
    if (any(lessThan(uv, vec3(0.0))) || any(greaterThan(uv, vec3(1.0)))) return vec3(0.0);
    float visible = step(uv.z - 0.00025, textureLod(depths, uv.xy, 0.0).r);
    vec3 sun = dot(sunPosition, upPosition) > 0.0 ? vec3(1.0, 0.89, 0.74) : vec3(0.055, 0.073, 0.11);
    return sun * visible * max(dot(normal, dir), 0.0) * (1.0 - 0.75 * rainStrength);
#else
    return vec3(0.0);
#endif
}

vec3 rtOutgoing(RtHit hit, vec3 position, vec3 sunVisibility) {
    vec3 block = vec3(0.0);
#if ENABLE_COLOURED_LIGHTING == 1 || GI_QUALITY > 0
    vec3 receiver = position + hit.normal * 0.02;
    ivec3 cell = ivec3(floor(receiver)) + rtExtent / 2;
    if (lpvInside(cell)) {
        ivec4 ids = rtTileCandidates[rtTileIndex(cell / 4)];
        for (int i = 0; i < 3 && ids[i] >= 0; ++i) {
            ivec3 source = lpvCell(ids[i]);
            uint voxel = lpvVoxel(source);
            if (lpvKind(voxel) != LPV_EMITTER) continue;
            vec3 delta = vec3(source - rtExtent / 2) + 0.5 - receiver;
            float distance = length(delta);
            float cosine = max(dot(hit.normal, delta / max(0.001, distance)), 0.0);
            vec3 rgb = lpvColour(voxel);
            ivec2 address = lpvAddress(cell) + ivec2(0, i * textureSize(colortex8, 0).y);
            vec3 transmission = texelFetch(colortex11, address, 0).rgb;
            block += rgb * rgb * cosine * lpvSourceEnergy(distance, lpvEmission(voxel)) * transmission;
        }
    }
#endif
    vec3 sky = pow(max(skyColor, vec3(0.0)), vec3(2.2)) * hit.light.y * hit.light.y * 0.28;
    return hit.albedo * (sky + block + sunVisibility + hit.light.z * 1.8);
}
// Continue through glass while preserving its surface reflection and colour
// attenuation. If coverage ends, use only locally observed surface lighting.
vec3 rtMirrorLighting(vec3 start, vec3 ray, RtHit first, sampler2D depths, out vec3 lastPoint) {
    RtHit hit = first;
    vec3 result = vec3(0.0);
    vec3 throughput = vec3(1.0);
    for (int layer = 0; layer < 4; ++layer) {
        lastPoint = start + ray * hit.distance;
        vec3 lit = rtOutgoing(hit, lastPoint, rtSunlight(hit, lastPoint, depths));
        if (!hit.glass) return result + throughput * lit;
        float cosine = max(dot(-ray, hit.normal), 0.0);
        float fresnel = 0.04 + 0.96 * pow(1.0 - cosine, 5.0);
        result += throughput * lit * fresnel;
        throughput *= (1.0 - fresnel) * mix(vec3(1.0), sqrt(hit.albedo), 0.65);
        start = lastPoint + ray * 0.003;
        if (rtFirstHit(start, ray, 48.0, hit) != RT_HIT) return result + throughput * lit;
    }
    return result;
}
#endif
