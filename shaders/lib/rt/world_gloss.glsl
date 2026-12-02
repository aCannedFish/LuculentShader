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
    uvec4 lamp = wlReadSources(slot);
    ivec3 cell = ivec3(floor(world));
    ivec3 source = wlPosition(lamp.x, cell);
    source.y = wlReadSourceHeight(slot);
    uvec3 bounds = uvec3(wlReadSourceBounds(slot), wlReadSourceBoundsZ(slot));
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
vec3 wlGlossFromSamples(SurfaceMaterial material, vec3 normal, vec3 tangent, vec3 view, vec3 world,
                        float anisotropy, uvec4 receivers, vec4 weights) {
    uint bank = (uint(frameCounter) & 1u) * wlReceiverCount;
    uint lastKey = 0u;
    vec3 lastGloss = vec3(0.0);
    vec3 sum = vec3(0.0);
    for (int i = 0; i < 4; ++i) {
        uint receiver = receivers[i];
        if (receiver >= wlReceiverCount || weights[i] == 0.0)
            continue;
        ivec3 cell = wlPosition(wlReadReceiverKeys(receiver), ivec3(floor(world)));
        for (uint head = wlReadFirstContribution(bank + receiver); head != 0u;) {
            uint index = head - 1u;
            uvec2 item = wlVisibilityNodes[index];
            head = item.x;
            uint emitter = wlVisibilityKey(item, cell);
            if (emitter != lastKey) {
                lastKey = emitter;
                lastGloss = wlSourceGloss(emitter, material, normal, tangent, view, world, anisotropy);
            }
            sum += weights[i] * wlUnpack(wlVisibilityValue(index, item.y)) * lastGloss;
        }
    }
    return sum;
}
vec3 wlGloss(SurfaceMaterial material, vec3 normal, vec3 tangent, vec3 view, vec3 world,
             float anisotropy) {
    uvec4 receivers;
    vec4 weights;
#ifdef WL_TERRAIN_RECEIVER
    receivers = wlTerrainReceivers;
    weights = wlTerrainWeights;
#else
    wlSurfaceSamples(world, normal, receivers, weights);
#endif
    return wlGlossFromSamples(material, normal, tangent, view, world, anisotropy, receivers, weights);
}
#endif
