#ifndef LUCULENT_WORLD_GLOSS
#define LUCULENT_WORLD_GLOSS
#include "/lib/rt/world_cache.glsl"

struct WlSurfaceEmitter {
    vec3 relative;
    vec3 extent;
    vec3 colour;
    float level;
};

WlSurfaceEmitter wlReadSurfaceEmitter(uint key, vec3 world) {
    uint slot = wlFindSource(key);
    if (slot >= wlSourceCount) return WlSurfaceEmitter(vec3(0.0), vec3(0.0), vec3(0.0), 0.0);
    uvec4 lamp = wlReadSources(slot);
    ivec3 cell = ivec3(floor(world));
    ivec3 source = wlPosition(lamp.x, cell);
    source.y = wlReadSourceHeight(slot);
    uvec3 bounds = uvec3(wlReadSourceBounds(slot), wlReadSourceBoundsZ(slot));
    vec3 extent;
    vec3 centre = wlEmitterCentre(bounds, wlReadEmitterAnchor(slot), extent);
    vec3 rgb = unpackUnorm4x8(lamp.z).rgb;
    return WlSurfaceEmitter(vec3(source - cell) + centre - (world - vec3(cell)),
                            extent, rgb * rgb, float(lamp.y));
}

vec3 wlPointDiffuse(WlSurfaceEmitter lamp, vec3 ray, vec3 normal, float distance, float radius) {
    float scale = sqrt(distance * distance + radius * radius);
    vec3 direction = scale > 0.0 ? ray / scale : vec3(0.0, 1.0, 0.0);
    // This is the same six-lobe response as the world cache, with continuous
    // distance and direction now coming from the actual receiver.
    float response = 0.35 + 0.65 * dot(normal * normal, max(direction * sign(normal), 0.0));
    return lamp.colour * lpvSourceEnergy(distance, lamp.level) * response;
}

vec3 wlPointGloss(WlSurfaceEmitter lamp, SurfaceMaterial material, vec3 normal, vec3 tangent,
                  vec3 view, float distance, float anisotropy) {
    vec3 flux = lamp.colour * lpvSourceEnergy(distance, lamp.level);
    float angle = min(0.5, length(lamp.extent) * 0.25 / max(distance, 0.5));
    material.roughness = sqrt(min(1.0, material.roughness * material.roughness + angle * angle));
    return materialAnisotropicSpecular(material, normal, tangent, view,
        lamp.relative / max(distance, 0.001), flux, anisotropy);
}

// Diffuse and glossy terms use the same per-source RGB visibility. Retain the
// broad cached field and replace each near lamp's interpolated distance term
// by its surface value. A smooth 2–5 block blend avoids a sampling boundary.
vec3 wlGlossFromSamples(SurfaceMaterial material, vec3 normal, vec3 tangent, vec3 view, vec3 world,
                       float anisotropy, uvec4 receivers, vec4 weights, bool refineDiffuse,
                       bool evaluateGloss, out vec3 diffuseCorrection) {
    uint bank = (uint(frameCounter) & 1u) * wlReceiverCount;
    uint lastKey = 0u;
    WlSurfaceEmitter lastLamp;
    vec3 lastGloss = vec3(0.0);
    vec3 lastDiffuse = vec3(0.0);
    float nearWeight = 0.0;
    vec3 sum = vec3(0.0);
    diffuseCorrection = vec3(0.0);
    for (int i = 0; i < 4; ++i) {
        uint receiver = receivers[i];
        if (receiver >= wlReceiverCount || weights[i] == 0.0) continue;
        ivec3 origin = ivec3(floor(world));
        ivec3 cell = wlPosition(wlReadReceiverKeys(receiver), origin);
        vec3 fromCentre = (world - vec3(origin)) - (vec3(cell - origin) + 0.5);
        for (uint head = wlReadFirstContribution(bank + receiver); head != 0u;) {
            uint index = head - 1u;
            uvec2 item = wlVisibilityNodes[index];
            head = item.x;
            uint emitter = wlVisibilityKey(item, cell);
            if (emitter != lastKey) {
                lastKey = emitter;
                lastLamp = wlReadSurfaceEmitter(emitter, world);
                float distance = length(lastLamp.relative);
                if (evaluateGloss)
                    lastGloss = wlPointGloss(lastLamp, material, normal, tangent, view, distance, anisotropy);
                if (refineDiffuse) {
                    nearWeight = 1.0 - smoothstep(2.0, 5.0, distance);
                    if (nearWeight > 0.0) {
                        // Finite emitter width keeps the core from getting a
                        // narrow peak where the wall passes close to the lamp.
                        float radius = max(0.45, length(lastLamp.extent) * 0.45);
                        lastDiffuse = wlPointDiffuse(lastLamp, lastLamp.relative, normal, distance, radius);
                    }
                }
            }
            vec3 visibility = weights[i] * wlUnpack(wlVisibilityValue(index, item.y));
            sum += visibility * lastGloss;
            if (nearWeight > 0.0) {
                vec3 onGrid = lastLamp.relative + fromCentre;
                vec3 gridDiffuse = wlPointDiffuse(lastLamp, onGrid, normal, length(onGrid), 0.0);
                diffuseCorrection += visibility * nearWeight * (lastDiffuse - gridDiffuse);
            }
        }
    }
    return sum;
}

vec3 wlGlossFromSamples(SurfaceMaterial material, vec3 normal, vec3 tangent, vec3 view, vec3 world,
                        float anisotropy, uvec4 receivers, vec4 weights) {
    vec3 unusedCorrection;
    return wlGlossFromSamples(material, normal, tangent, view, world, anisotropy,
                              receivers, weights, false, true, unusedCorrection);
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
