#ifndef LUCULENT_WORLD_GLOSS
#define LUCULENT_WORLD_GLOSS
#include "/lib/rt/world_cache.glsl"

// The emitting geometry sets the position and angular width of the highlight.
// Evaluate the BRDF at the actual surface point before applying its visibility.
vec3 wlSourceGloss(uint key, SurfaceMaterial material, vec3 normal, vec3 tangent, vec3 view, vec3 world,
                   float anisotropy) {
    uint slot = wlFindSource(key);
    if (slot >= wlSourceCount)
        return vec3(0.0);
    uvec4 lamp = wlSources[slot];
    ivec3 cell = ivec3(floor(world));
    ivec3 source = wlPosition(lamp.x, cell);
    source.y = wlSourceHeight[slot];
    uvec3 bounds = uvec3(wlSourceBounds[slot], wlSourceBoundsZ[slot]);
    vec3 lo = vec3(findLSB(bounds)) / 16.0;
    vec3 hi = vec3(findMSB(bounds)) / 16.0;
    vec3 ray = vec3(source - cell) + (lo + hi) * 0.5 - (world - vec3(cell));
    float distance = length(ray);
    vec3 rgb = unpackUnorm4x8(lamp.z).rgb;
    vec3 flux = rgb * rgb * lpvSourceEnergy(distance, float(lamp.y));
    float angle = min(0.5, length(hi - lo) * 0.25 / max(distance, 0.5));
    material.roughness = sqrt(min(1.0, material.roughness * material.roughness + angle * angle));
    return materialAnisotropicSpecular(material, normal, tangent, view, ray / max(distance, 0.001), flux,
                                       anisotropy);
}

// Filter the per-source RGB visibility across the same surface footprint as
// diffuse. A common lamp in adjacent cells needs just one BRDF evaluation.
vec3 wlGloss(SurfaceMaterial material, vec3 normal, vec3 tangent, vec3 view, vec3 world,
             float anisotropy) {
    uvec4 receivers;
    vec4 weights;
    wlSurfaceSamples(world, normal, receivers, weights);
    uint bank = (uint(frameCounter) & 1u) * wlReceiverCount;
    uint lastKey = 0u;
    vec3 lastGloss = vec3(0.0);
    vec3 sum = vec3(0.0);
    for (int i = 0; i < 4; ++i) {
        uint receiver = receivers[i];
        if (receiver >= wlReceiverCount || weights[i] == 0.0)
            continue;
        for (uint head = wlFirstContribution[bank + receiver]; head != 0u;) {
            uvec4 item = wlContributions[head - 1u];
            head = item.x;
            if (item.y != lastKey) {
                lastKey = item.y;
                lastGloss = wlSourceGloss(lastKey, material, normal, tangent, view, world, anisotropy);
            }
            sum += weights[i] * wlUnpack(item.zw) * lastGloss;
        }
    }
    return sum;
}
#endif
