#ifndef LUCULENT_WORLD_GLOSS
#define LUCULENT_WORLD_GLOSS
#include "/lib/rt/world_cache.glsl"

struct WlSurfaceEmitter {
    vec3 relative;
    vec3 extent;
    vec3 colour;
    float level;
};

WlSurfaceEmitter wlReadSurfaceEmitter(uint key, uint storedSlot, ivec3 cell, vec3 cellOffset) {
    uint slot;
    uvec4 lamp = wlResolveVisibilitySource(storedSlot, key, slot);
    if (slot >= wlSourceCount) return WlSurfaceEmitter(vec3(0.0), vec3(0.0), vec3(0.0), 0.0);
    ivec3 source = wlPosition(lamp.x, cell);
    source.y = wlReadSourceHeight(slot);
    uvec3 bounds = uvec3(wlReadSourceBounds(slot), wlReadSourceBoundsZ(slot));
    vec3 extent;
    vec3 centre = wlEmitterCentre(bounds, wlReadEmitterAnchor(slot), extent);
    vec3 rgb = unpackUnorm4x8(lamp.z).rgb;
    return WlSurfaceEmitter(vec3(source - cell) + centre - cellOffset,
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

vec3 wlPointGloss(WlSurfaceEmitter lamp, SurfaceMaterial material, MaterialSpecularBasis basis,
                  vec3 normal, vec3 view, float distance) {
    vec3 flux = lamp.colour * lpvSourceEnergy(distance, lamp.level);
    float angle = min(0.5, length(lamp.extent) * 0.25 / max(distance, 0.5));
    material.roughness = sqrt(min(1.0, material.roughness * material.roughness + angle * angle));
    return materialAnisotropicSpecularWithBasis(material, basis, normal, view,
        lamp.relative / max(distance, 0.001), flux);
}

// The source registration clamps its model bounds and anchor to the unit
// cell. A visibility node gives that exact cell relative to its receiver.
bool wlSurfaceEmitterOutsideResponse(ivec3 emitter, ivec3 origin, vec3 surfaceOffset, vec3 normal,
                                     bool refineDiffuse, bool evaluateGloss) {
    // Guard the original distance and hemisphere thresholds against rounding.
    const float margin = 0.001;
    const float nearReach = 5.0 + margin;
    vec3 lower = vec3(emitter - origin) - surfaceOffset;
    vec3 upper = lower + 1.0;
    if (refineDiffuse) {
        vec3 closest = max(max(lower, -upper), vec3(0.0));
        if (!(dot(closest, closest) > nearReach * nearReach)) return false;
    }
    vec3 facingCorner = mix(lower, upper, greaterThanEqual(normal, vec3(0.0)));
    return !evaluateGloss || dot(normal, facingCorner) < -margin;
}

#ifdef WL_PLANAR_VISIBILITY
// Cull a whole plane only if every possible centre misses both responses.
// Each set bit then uses the same distance, area and BRDF as a scalar source.
void wlShadePlane(uvec2 node, uint index, ivec3 relativeBase, vec3 surfaceOffset,
                  vec3 fromCentre, float weight, bool refineDiffuse, bool evaluateGloss,
                  SurfaceMaterial material, MaterialSpecularBasis basis, vec3 normal, vec3 view,
                  inout vec3 gloss, inout vec3 correction) {
    const vec3 centre = vec3(0.5, 1.0, 0.5);
    vec3 lower = vec3(relativeBase) + centre - surfaceOffset;
    vec3 upper = lower + vec3(7.0, 0.0, 7.0);
    vec3 closest = max(max(lower, -upper), vec3(0.0));
    bool nearPlane = refineDiffuse && dot(closest, closest) <= 5.001 * 5.001;
    vec3 facing = mix(lower, upper, greaterThanEqual(normal, vec3(0.0)));
    bool glossyPlane = evaluateGloss && dot(facing, normal) >= -0.001;
    if (!nearPlane && !glossyPlane) return;

    vec3 rgb = unpackUnorm4x8(node.y).rgb;
    WlSurfaceEmitter lamp = WlSurfaceEmitter(vec3(0.0), vec3(1.0, 0.0, 1.0), rgb * rgb, 15.0);
    uvec2 mask = wlVisibilityNodes[index + 1u];
    while (any(notEqual(mask, uvec2(0u)))) {
        ivec3 offset = wlTakePlanarOffset(mask);
        lamp.relative = vec3(relativeBase + offset) + centre - surfaceOffset;
        float distance = length(lamp.relative);
        if (glossyPlane)
            gloss += weight * wlPointGloss(lamp, material, basis, normal, view, distance);
        if (nearPlane && distance < 5.0) {
            float fade = 1.0 - smoothstep(2.0, 5.0, distance);
            vec3 onGrid = lamp.relative + fromCentre;
            vec3 gridDiffuse = wlPointDiffuse(lamp, onGrid, normal, length(onGrid), 0.0);
            vec3 localDiffuse = wlPointDiffuse(lamp, lamp.relative, normal, distance, length(lamp.extent) * 0.45);
            correction += weight * fade * (localDiffuse - gridDiffuse);
        }
    }
}
#endif

// Diffuse and glossy terms use the same per-source RGB visibility. Retain the
// broad cached field and replace each near lamp's interpolated distance term
// by its surface value. A smooth 2–5 block blend avoids a sampling boundary.
vec3 wlGlossFromSamples(SurfaceMaterial material, vec3 normal, vec3 tangent, vec3 view, vec3 world,
                       float anisotropy, uvec4 receivers, vec4 weights, bool refineDiffuse,
                       bool evaluateGloss, out vec3 diffuseCorrection) {
    uint bank = (uint(frameCounter) & 1u) * wlReceiverCount;
    uint lastKey = 0u;
    bool lastRejected = false;
    WlSurfaceEmitter lastLamp;
    vec3 lastGloss = vec3(0.0);
    vec3 lastDiffuse = vec3(0.0);
    float nearWeight = 0.0;
    vec3 sum = vec3(0.0);
    diffuseCorrection = vec3(0.0);
    evaluateGloss = evaluateGloss && dot(normal, view) > 0.0;
    if (!refineDiffuse && !evaluateGloss) return sum;
    MaterialSpecularBasis basis;
    if (evaluateGloss) basis = materialSpecularBasis(normal, tangent, view, anisotropy);
    ivec3 origin = ivec3(floor(world));
    vec3 cellOffset = world - vec3(origin);
    for (int i = 0; i < 4; ++i) {
        uint receiver = receivers[i];
        if (receiver >= wlReceiverCount || weights[i] == 0.0) continue;
        ivec3 cell = wlPosition(wlReadReceiverKeys(receiver), origin);
        vec3 fromCentre = cellOffset - (vec3(cell - origin) + 0.5);
        for (uint head = wlReadFirstContribution(bank + receiver); head != 0u;) {
            uint index;
            uvec2 item = wlLoadVisibilityNode(head, index);
            head = wlVisibilityNext(item);
#ifdef WL_PLANAR_VISIBILITY
            if ((item.x & wlPlanarFlag) != 0u) {
                ivec3 relativeBase = wlPlanarOrigin(item, cell) - origin;
                wlShadePlane(item, index, relativeBase, cellOffset, fromCentre, weights[i],
                    refineDiffuse, evaluateGloss, material, basis, normal, view, sum, diffuseCorrection);
                continue;
            }
#endif
            ivec3 emitterCell = wlVisibilityCell(item, cell);
            uint emitter = wlKey(emitterCell);
            if (emitter != lastKey) {
                lastKey = emitter;
                lastRejected = wlSurfaceEmitterOutsideResponse(emitterCell, origin, cellOffset,
                    normal, refineDiffuse, evaluateGloss);
                if (lastRejected) continue;
                lastLamp = wlReadSurfaceEmitter(emitter, wlVisibilitySlot(item), origin, cellOffset);
                float distance = length(lastLamp.relative);
                if (evaluateGloss)
                    lastGloss = wlPointGloss(lastLamp, material, basis, normal, view, distance);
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
            // A repeated key can also be rejected at the next receiver tap.
            if (lastRejected) continue;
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
