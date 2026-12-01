#include "/lib/rt/radiance.glsl"
// Refract once at the observed interface. Use the pre-hand HDR source when it
// sees the same world hit, otherwise shade the stored surface at the ray hit.
vec3 rtWaterBed(vec2 uv, vec3 position, vec3 normal, vec3 scatter) {
    float eta = 1.0 / mix(1.0, WATER_IOR, WATER_REFRACTION_STRENGTH);
    vec3 viewRay = refract(normalize(position), normal, eta);
    vec3 ray = normalize(mat3(gbufferModelViewInverse) * viewRay);
    vec3 start = (gbufferModelViewInverse * vec4(position, 1.0)).xyz + fract(cameraPosition);
    float travelled = 0.004;
    vec3 transfer = vec3(1.0);
    for (int layer = 0; layer < 4; ++layer) {
        RtHit hit;
        if (rtFirstHit(start + ray * travelled, ray, 48.0 - travelled, hit) != RT_HIT) break;
        travelled += hit.distance;
        vec3 point = start + ray * travelled;
        if (hit.glass) {
            transfer *= mix(vec3(1.0), sqrt(hit.albedo), 0.65);
            travelled += 0.004;
            continue;
        }
        vec3 viewHit = position + viewRay * travelled;
        vec2 texel;
        vec3 bed = waterCameraSeesBed(viewHit, hit.normal, texel)
            ? textureLod(colortex6, texel, 0.0).rgb
            : rtOutgoing(hit, point, rtSunlight(hit, point, shadowtex0));
        vec3 attenuation = exp(-(waterExtinctionCoefficient() + WATER_SURFACE_OPACITY * 3.0) * travelled);
        return mix(scatter, bed * transfer, attenuation);
    }
    // At the finite scene boundary the existing distant solver projects the
    // same Snell direction onto a bed observed in native pre-water depth.
    return distantWaterBed(uv, position, normal, scatter);
}
