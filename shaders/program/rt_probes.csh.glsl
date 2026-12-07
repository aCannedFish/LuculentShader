#include "/settings.glsl"
#include "/lib/uniforms.glsl"
#include "/lib/core/space_shadow.glsl"
#include "/lib/rt/radiance.glsl"
#include "/lib/rt/probes.glsl"
#include "/lib/rt/dirty.glsl"
#if defined(WL_PREDICT_PROBE_DEMAND) && GI_QUALITY > 0
#include "/lib/rt/probe_receiver_demand.glsl"
#endif
layout(local_size_x = 32) in;
const ivec3 workGroups = ivec3(2048, 1, 1);
uniform int rtProbeRays;
shared uint activeProbe;
shared float history;
shared float angularDetail;
shared vec3 coneAxis;
shared vec3 coneEast;
shared vec3 coneNorth;
shared float coneWidth;
shared float sampleWeights[32];
shared vec3 rayOrigin;
shared vec3 relocation;
shared vec3 directions[32];
shared vec4 observations[32];

// One workgroup owns a probe. Its first lane checks the world key, changed
// geometry and local lights before any lane traces a native ray.
bool beginProbe(ivec3 key, int index) {
#if GI_QUALITY > 0
    ivec4 old = rtProbes[index].key;
    bool valid = all(equal(key, old.xyz)) && old.w > 0 && old.w <= frameCounter
        && frameCounter - old.w <= 32;
    uint signature = rtSceneHash[index];
    for (int face = 0; face < 6; ++face) {
        ivec3 d = ivec3(0);
        d[face / 2] = (face & 1) == 0 ? 1 : -1;
        signature ^= rtMixBits(rtSceneHash[rtRingTile(key + d)] + uint(face));
    }
    uint lightTile = wlFindLit((key * 4 + 2) >> 3, uint(frameCounter) & 1u);
    if (lightTile < wlTileCount) {
        uvec3 lighting = wlTileSignature[lightTile].xyz;
        signature ^= rtMixBits(lighting.z + 0x85ebca6bu);
        signature ^= wlHash(lighting.x) ^ wlHash(lighting.y + 1u);
    }
    // Extra integration follows nearby geometry, not the screen or frame phase.
    uint actorWeight = uint(rtActorHigh[index].w);
    angularDetail = float(actorWeight) / 255.0;
    if (actorWeight != 0u)
        signature ^= rtMixBits(actorWeight + uint(rtActorLow[index].w) + 0x9e3779b9u);
    bool dirty = !valid || signature != rtProbeSignatures[index];
    if (!dirty && ((index ^ frameCounter) & 15) != 0) return false;
    // Prioritise local changes while moving the volume. Newly exposed far
    // probes fill over four frames, leaving their previous world keys invalid.
    rayOrigin = vec3(key * 4 - ivec3(floor(cameraPosition))) + 2.5;
    vec3 relativeProbe = rayOrigin - fract(cameraPosition);
    bool moving = length(cameraPosition - previousCameraPosition) > 0.025;
    if (dirty && moving && dot(relativeProbe, relativeProbe) > 100.0
        && ((index ^ frameCounter) & 3) != 0) return false;
#ifndef WL_PREDICT_PROBE_DEMAND
    rtProbeSignatures[index] = signature;
#endif
    relocation = vec3(0.0);
    ivec3 home = ivec3(floor(rayOrigin)) + rtExtent / 2;
    if (!lpvInside(home)) {
#ifndef WL_PREDICT_PROBE_DEMAND
        rtProbes[index].key.w = 0;
#endif
        return false;
    }
    if (lpvOpaque(lpvVoxel(home))) {
        bool moved = false;
        for (int i = 0; i < 6; ++i) {
            ivec3 d = ivec3(0);
            d[i / 2] = (i & 1) == 0 ? 1 : -1;
            if (!lpvInside(home + d) || lpvOpaque(lpvVoxel(home + d))) continue;
            relocation = vec3(d);
            moved = true;
            break;
        }
        if (!moved) {
#ifndef WL_PREDICT_PROBE_DEMAND
            rtProbes[index].key.w = 0;
#endif
            return false;
        }
    }
    rayOrigin += relocation;
    if (actorWeight != 0u) {
        // Bounds select directions only. Every sample still intersects real
        // opaque, cutout, actor and dielectric geometry through the same native triangle grid.
        vec3 low = vec3(rtActorLow[index].xyz) / 64.0 - relocation;
        vec3 high = vec3(rtActorHigh[index].xyz) / 64.0 - relocation;
        vec3 centre = 0.5 * (low + high);
        coneAxis = dot(centre, centre) > 1e-8 ? normalize(centre) : vec3(0.0, 1.0, 0.0);
        vec3 east = cross(vec3(0,1,0), coneAxis);
        coneEast = dot(east,east) > 1e-8 ? normalize(east) : vec3(1,0,0);
        coneNorth = cross(coneAxis, coneEast);
        float lowest = 1.0;
        for (int corner = 0; corner < 8; ++corner) {
            vec3 delta = mix(low, high, vec3(rtProbeCorner(corner)));
            lowest = min(lowest, dot(delta, coneAxis) * inversesqrt(max(dot(delta,delta),1e-8)));
        }
        bool inside = all(lessThanEqual(low, vec3(0.0))) && all(greaterThanEqual(high, vec3(0.0)));
        coneWidth = inside ? 2.0 : clamp(1.5 * (1.0 - lowest), 0.012, 2.0);
    }
    history = valid && !dirty ? 0.4 : 0.0;
    return true;
#else
    return false;
#endif
}

// Each lane traces one fixed world direction. The direction and incident
// radiance are shared by the three independent axis reductions below.
void traceProbeDirection(ivec3 key, int lane, int band) {
#if GI_QUALITY > 0
    float rotation = float(rtPositionHash(key) & 65535u) / 65536.0;
    float u = (float(lane) + 0.5) / float(rtProbeRays);
    float y = u * 2.0 - 1.0;
    float phi = 6.2831853 * fract(float(lane) * 0.618034 + rotation);
    float radius = sqrt(1.0 - y * y);
    vec3 ray = vec3(radius * cos(phi), y, radius * sin(phi));
    float weight = 1.0;
    if (angularDetail > 0.0) {
        // Balance a uniform sphere with a distribution concentrated on the
        // actor. Its density vanishes continuously at the edge of the cone.
        float density;
        float share = 1.0;
        if (band > 0) {
            // Each subset spans the cone. As support fades, the last subset
            // retires continuously and zero-weight rays need no scene query.
            int stratum = 4 * lane + (band - 1);
            float ring = (float(stratum) + 0.5) / (4.0 * float(rtProbeRays));
            float root = sqrt(ring);
            float c = 1.0 - coneWidth * (1.0 - root);
            float angle = 6.2831853 * fract(float(stratum) * 0.618034 + rotation);
            ray = coneAxis * c + (coneEast * cos(angle) + coneNorth * sin(angle)) * sqrt(max(1.0-c*c,0.0));
            density = root / coneWidth;
            share = clamp(4.0 * angularDetail - float(band - 1), 0.0, 1.0);
        } else {
            density = max(0.0, dot(ray,coneAxis) - (1.0-coneWidth)) / (coneWidth*coneWidth);
        }
        weight = share / (1.0 + 16.0 * angularDetail * density);
    }
    sampleWeights[lane] = weight;
    RtHit hit;
    vec3 transfer;
    int state = rtProbeTransportHit(rayOrigin, ray, 20.0, hit, transfer);
    vec4 sampleValue = vec4(0.0, 0.0, 0.0, 20.0);
    if (state == RT_HIT) {
        // Native lava still blocks this ray and contributes its real distance
        // to the visibility moments. Its direct glow belongs to the lava field.
        if ((rtTriangles[hit.triangle].flags & rtTriangleLavaBit) == 0u) {
            vec3 position = rayOrigin + ray * hit.distance;
#ifdef WL_PREDICT_PROBE_DEMAND
            wlMarkProbeReceivers(position + floor(cameraPosition), hit.normal);
#else
            hit.light.z = 0.0;
            sampleValue.rgb = transfer * rtOutgoing(hit, position, rtSunlight(hit, position, shadowtex0)) * GI_REFLECTANCE;
#endif
        }
        sampleValue.a = hit.distance;
    }
    directions[lane] = ray;
    observations[lane] = sampleValue;
#endif
}

// Each axis owns its two signed lobes and one moment pair. Accumulation keeps
// the former serial ray order and has no cross-lane floating-point atomics.
void accumulateProbeAxis(int axis, inout vec4 positive, inout vec4 negative, inout vec4 moments) {
    for (int i = 0; i < rtProbeRays; ++i) {
        float cosine = directions[i][axis];
        vec4 sampleValue = observations[i];
        float weight = abs(cosine) * sampleWeights[i];
        vec4 energy = vec4(sampleValue.rgb, 1.0) * weight;
        vec2 distance = vec2(sampleValue.a, sampleValue.a * sampleValue.a) * weight;
        if (cosine >= 0.0) {
            positive += energy;
            moments.xy += distance;
        } else {
            negative += energy;
            moments.zw += distance;
        }
    }
}

void storeProbeAxis(int index, int axis, vec4 positive, vec4 negative, vec4 moments) {
    int face = 2 * axis;
    float positiveWeight = max(positive.a, 0.001);
    float negativeWeight = max(negative.a, 0.001);
    positive.rgb /= positiveWeight;
    negative.rgb /= negativeWeight;
    moments.xy /= positiveWeight;
    moments.zw /= negativeWeight;
    if (history > 0.0) {
        positive.rgb = mix(positive.rgb, rtProbes[index].energy[face].rgb, history);
        negative.rgb = mix(negative.rgb, rtProbes[index].energy[face+1].rgb, history);
    }
    // The first three alpha channels encode the x, y and z relocation.
    positive.a = axis == 0 ? relocation.x : (axis == 1 ? relocation.z : 1.0);
    negative.a = axis == 0 ? relocation.y : 1.0;
    rtProbes[index].energy[face] = positive;
    rtProbes[index].energy[face+1] = negative;
    rtProbes[index].moments[axis] = moments;
}

void main() {
#if GI_QUALITY > 0
#ifdef WL_PREDICT_PROBE_DEMAND
    if (wlCounts[0] < wlDenseMinimumSources || wlCounts[7] != 0u || isEyeInWater != 0
        || ENABLE_COLOURED_LIGHTING == 0 || DEBUG_VIEW != 0 || RT_VIEW != 0) return;
#endif
    int id = int(gl_WorkGroupID.x);
    ivec3 offset = ivec3(id & 15, (id >> 4) & 7, id >> 7);
    ivec3 key = ivec3(floor(cameraPosition * 0.25)) + offset - rtProbeCount / 2;
    int index = rtProbeIndex(key);
    int lane = int(gl_LocalInvocationID.x);
    if (lane == 0) {
        activeProbe = beginProbe(key, index) ? 1u : 0u;
#ifdef WL_PREDICT_PROBE_DEMAND
        if (activeProbe == 0u) wlDenseProbeFrame[index] = uint(frameCounter) + 1u;
#endif
    }
    barrier();
    if (activeProbe == 0u) return;
    vec4 positive = vec4(0.0), negative = vec4(0.0), moments = vec4(0.0);
    int bands = 1 + int(ceil(4.0 * angularDetail));
    for (int band = 0; band < bands; ++band) {
        if (lane < rtProbeRays) traceProbeDirection(key, lane, band);
#ifndef WL_PREDICT_PROBE_DEMAND
        barrier();
        if (lane < 3) accumulateProbeAxis(lane, positive, negative, moments);
        barrier();
#endif
    }
#ifdef WL_PREDICT_PROBE_DEMAND
    barrier();
    if (lane == 0) wlDenseProbeFrame[index] = uint(frameCounter) + 1u;
#else
    if (lane < 3) storeProbeAxis(index, lane, positive, negative, moments);
    if (lane == 0) rtProbes[index].key = ivec4(key, frameCounter);
#endif
#endif
}
