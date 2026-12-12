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
    // The dense list is consumed separately by wlReadField. All individual
    // records here still describe the native block's original bounds.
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
// Consume only matching world-space planes. Different receiver heights or
// tile offsets can encode the very same emitter with different headers.
void wlShadePlane(inout uvec4 heads, uvec4 cellKeys, vec4 weights, ivec3 origin,
                  vec3 surfaceOffset, bool refineDiffuse, bool evaluateGloss,
                  SurfaceMaterial material, MaterialSpecularBasis basis, vec3 normal, vec3 view,
                  inout vec3 gloss, inout vec3 correction) {
    ivec3 relativeBase = ivec3(0);
    uint colour = 0u;
    uvec4 low = uvec4(0u);
    uvec4 high = uvec4(0u);
    mat4x3 fromCentre = mat4x3(0.0);
    bool first = true;
    for (int i = 0; i < 4; ++i) {
        if ((heads[i] & wlPlaneLink) == 0u) continue;
        uint index = (heads[i] & 0xffffffu) - 1u;
        uvec2 node = wlVisibilityNodes[index];
        ivec3 cell = wlPosition(cellKeys[i], origin);
        ivec3 base = wlPlanarOrigin(node, cell) - origin;
        uint rgb = node.y & 0xffffffu;
        if (first) {
            relativeBase = base;
            colour = rgb;
            first = false;
        } else if (any(notEqual(base, relativeBase)) || rgb != colour) {
            continue;
        }
        uvec2 mask = wlVisibilityNodes[index + 1u];
        low[i] = mask.x;
        high[i] = mask.y;
        heads[i] = wlVisibilityNext(node);
        fromCentre[i] = surfaceOffset - (vec3(cell - origin) + 0.5);
    }

    // Cull the entire tile only if no possible centre can contribute.
    const vec3 centre = vec3(0.5, 1.0, 0.5);
    vec3 lower = vec3(relativeBase) + centre - surfaceOffset;
    vec3 upper = lower + vec3(7.0, 0.0, 7.0);
    vec3 closest = max(max(lower, -upper), vec3(0.0));
    bool nearPlane = refineDiffuse && dot(closest, closest) <= 5.001 * 5.001;
    vec3 facing = mix(lower, upper, greaterThanEqual(normal, vec3(0.0)));
    bool glossyPlane = evaluateGloss && dot(facing, normal) >= -0.001;
    if (!nearPlane && !glossyPlane) return;

    vec3 rgb = unpackUnorm4x8(colour).rgb;
    WlSurfaceEmitter lamp = WlSurfaceEmitter(vec3(0.0), vec3(1.0, 0.0, 1.0), rgb * rgb, 15.0);
    // Distance, area and BRDF are properties of the same surface and lamp.
    // Only the interpolation weight and the cached grid response vary by tap.
    for (int halfIndex = 0; halfIndex < 2; ++halfIndex) {
        uvec4 masks = halfIndex == 0 ? low : high;
        uint bits = masks.x | masks.y | masks.z | masks.w;
        while (bits != 0u) {
            int position = findLSB(bits) + 32 * halfIndex;
            uint bit = bits & (0u - bits);
            bits &= bits - 1u;
            vec4 visible = mix(vec4(0.0), weights, notEqual(masks & bit, uvec4(0u)));
            float weight = dot(visible, vec4(1.0));
            ivec3 offset = ivec3(position & 7, 0, position >> 3);
            lamp.relative = vec3(relativeBase + offset) + centre - surfaceOffset;
            float distance = length(lamp.relative);
            if (glossyPlane)
                gloss += weight * wlPointGloss(lamp, material, basis, normal, view, distance);
            if (nearPlane && distance < 5.0) {
                float fade = 1.0 - smoothstep(2.0, 5.0, distance);
                vec3 localDiffuse = wlPointDiffuse(lamp, lamp.relative, normal, distance, length(lamp.extent) * 0.45);
                for (int j = 0; j < 4; ++j) {
                    if (visible[j] == 0.0) continue;
                    vec3 onGrid = lamp.relative + fromCentre[j];
                    vec3 gridDiffuse = wlPointDiffuse(lamp, onGrid, normal, length(onGrid), 0.0);
                    correction += visible[j] * fade * (localDiffuse - gridDiffuse);
                }
            }
        }
    }
}
#endif

// The cached inverse distance shifts the mean incoming direction from the
// cell centre onto this fragment. For a coplanar light sheet the normal
// component cancels, including when several different distances contribute.
WlSurfaceEmitter wlReadField(uint head, vec3 fromCentre, vec3 normal) {
    uint first = wlFieldIndex(head);
    uvec2 energy = wlVisibilityNodes[first + 1u];
    uvec2 moment = wlVisibilityNodes[first + 2u];
    vec2 spread = unpackHalf2x16(energy.y);
    vec2 depth = unpackHalf2x16(moment.y);
    vec3 flux = vec3(unpackHalf2x16(energy.x), spread.x);
    vec3 direction = vec3(unpackHalf2x16(moment.x), depth.x) - fromCentre * depth.y;
    if (dot(normal, direction) <= 0.0005 || dot(direction, direction) <= 1e-6) flux = vec3(0.0);
    // The field has integrated falloff already. Pass its angular variance
    // in the unused extent channel, without another emitter lookup.
    return WlSurfaceEmitter(direction, vec3(spread.y, 0.0, 0.0), flux, 0.0);
}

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
    if ((!refineDiffuse && !evaluateGloss) || all(greaterThanEqual(receivers, uvec4(wlReceiverCount))))
        return sum;
    MaterialSpecularBasis basis;
    if (evaluateGloss) basis = materialSpecularBasis(normal, tangent, view, anisotropy);
    ivec3 origin = ivec3(floor(world));
    vec3 cellOffset = world - vec3(origin);
#ifdef WL_PLANAR_VISIBILITY
    // Plane links form a prefix. Once consumed, every head is either empty
    // or points at the original per-lamp path for tinted and partial coverage.
    uvec4 heads = uvec4(0u);
    uvec4 cellKeys = uvec4(0u);
    uvec4 fields = uvec4(0u);
    for (int i = 0; i < 4; ++i) {
        if (receivers[i] >= wlReceiverCount || weights[i] == 0.0) continue;
        heads[i] = wlReadFirstContribution(bank + receivers[i]);
        cellKeys[i] = wlReadReceiverKeys(receivers[i]);
        if ((heads[i] & wlFieldRoot) != 0u) {
            if (evaluateGloss) fields[i] = heads[i];
            heads[i] = wlVisibilityNodes[wlFieldIndex(heads[i])].x;
        }
    }
    while (any(notEqual(heads & wlPlaneLink, uvec4(0u)))) {
        wlShadePlane(heads, cellKeys, weights, origin, cellOffset, refineDiffuse, evaluateGloss,
                     material, basis, normal, view, sum, diffuseCorrection);
    }
#endif
    for (int i = 0; i < 4; ++i) {
#ifdef WL_PLANAR_VISIBILITY
        uint head = heads[i];
        uint field = fields[i];
        if ((head | field) == 0u) continue;
        ivec3 cell = wlPosition(cellKeys[i], origin);
#else
        uint receiver = receivers[i];
        if (receiver >= wlReceiverCount || weights[i] == 0.0) continue;
        uint head = wlReadFirstContribution(bank + receiver);
        if (head == 0u) continue;
        ivec3 cell = wlPosition(wlReadReceiverKeys(receiver), origin);
        uint field = 0u;
        if ((head & wlFieldRoot) != 0u) {
            if (evaluateGloss) field = head;
            head = wlVisibilityNodes[wlFieldIndex(head)].x;
        }
#endif
        vec3 fromCentre = cellOffset - (vec3(cell - origin) + 0.5);
        // A single GGX evaluation site serves both types. Keep it inside
        // the nonempty-list loop so ordinary pixels pay no field setup.
        while ((head | field) != 0u) {
            bool aggregated = field != 0u;
            vec3 visibility = vec3(weights[i]);
            uvec2 item = uvec2(0u);
            if (!aggregated) {
                uint index;
                item = wlLoadVisibilityNode(head, index);
                head = wlVisibilityNext(item);
                visibility *= wlUnpack(wlVisibilityValue(index, item.y));
            }
            ivec3 emitterCell = wlVisibilityCell(item, cell);
            uint emitter = aggregated ? 0u : wlKey(emitterCell);
            if (aggregated || emitter != lastKey) {
                lastKey = emitter;
                lastRejected = !aggregated && wlSurfaceEmitterOutsideResponse(emitterCell, origin, cellOffset,
                    normal, refineDiffuse, evaluateGloss);
                if (lastRejected) continue;
                if (aggregated) {
                    lastLamp = wlReadField(field, fromCentre, normal);
                    field = 0u;
                } else {
                    lastLamp = wlReadSurfaceEmitter(emitter, wlVisibilitySlot(item), origin, cellOffset);
                }
                float distance = length(lastLamp.relative);
                if (evaluateGloss) {
                    vec3 power = lastLamp.colour;
                    float variance = lastLamp.extent.x;
                    if (!aggregated) {
                        power *= lpvSourceEnergy(distance, lastLamp.level);
                        float angle = min(0.5, length(lastLamp.extent) * 0.25 / max(distance, 0.5));
                        variance = angle * angle;
                    }
                    SurfaceMaterial lit = material;
                    lit.roughness = sqrt(min(1.0, material.roughness * material.roughness + variance));
                    lastGloss = materialAnisotropicSpecularWithBasis(lit, basis, normal, view,
                        lastLamp.relative / max(distance, 0.001), power);
                }
                if (refineDiffuse) {
                    nearWeight = aggregated ? 0.0 : 1.0 - smoothstep(2.0, 5.0, distance);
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
