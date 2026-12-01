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
    ivec2 size = textureSize(depths, 0);
    vec2 coordinate = uv.xy * vec2(size) - 0.5;
    ivec2 base = ivec2(floor(coordinate));
    vec2 f = fract(coordinate);
    vec4 visibility;
    for (int i = 0; i < 4; ++i) {
        ivec2 tap = clamp(base + ivec2(i & 1, i >> 1), ivec2(0), size - 1);
        visibility[i] = step(uv.z - 0.00025, texelFetch(depths, tap, 0).r);
    }
    float visible = mix(mix(visibility.x, visibility.y, f.x), mix(visibility.z, visibility.w, f.x), f.y);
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
