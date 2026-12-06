#include "/settings.glsl"
#include "/lib/uniforms.glsl"
#include "/lib/core/space_shadow.glsl"
#include "/lib/rt/radiance.glsl"
#include "/lib/rt/probes.glsl"
#include "/lib/rt/dirty.glsl"
layout(local_size_x = 32) in;
const ivec3 workGroups = ivec3(2048, 1, 1);
uniform int rtProbeRays;
shared uint activeProbe;
shared float history;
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
    bool dirty = !valid || signature != rtProbeSignatures[index];
    if (!dirty && ((index ^ frameCounter) & 15) != 0) return false;
    // Prioritise local changes while moving the volume. Newly exposed far
    // probes fill over four frames, leaving their previous world keys invalid.
    rayOrigin = vec3(key * 4 - ivec3(floor(cameraPosition))) + 2.5;
    vec3 relativeProbe = rayOrigin - fract(cameraPosition);
    bool moving = length(cameraPosition - previousCameraPosition) > 0.025;
    if (dirty && moving && dot(relativeProbe, relativeProbe) > 100.0
        && ((index ^ frameCounter) & 3) != 0) return false;
    rtProbeSignatures[index] = signature;
    relocation = vec3(0.0);
    ivec3 home = ivec3(floor(rayOrigin)) + rtExtent / 2;
    if (!lpvInside(home)) {
        rtProbes[index].key.w = 0;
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
            rtProbes[index].key.w = 0;
            return false;
        }
    }
    rayOrigin += relocation;
    history = valid && !dirty ? 0.4 : 0.0;
    return true;
#else
    return false;
#endif
}

// Each lane traces one fixed world direction. The direction and incident
// radiance are shared by the three independent axis reductions below.
void traceProbeDirection(ivec3 key, int lane) {
#if GI_QUALITY > 0
    float rotation = float(rtPositionHash(key) & 65535u) / 65536.0;
    float y = (float(lane) + 0.5) * (2.0 / float(rtProbeRays)) - 1.0;
    float phi = 6.2831853 * fract(float(lane) * 0.618034 + rotation);
    float radius = sqrt(1.0 - y * y);
    vec3 ray = vec3(radius * cos(phi), y, radius * sin(phi));
    RtHit hit;
    vec3 transfer;
    int state = rtProbeTransportHit(rayOrigin, ray, 20.0, hit, transfer);
    vec4 sampleValue = vec4(0.0, 0.0, 0.0, 20.0);
    if (state == RT_HIT) {
        vec3 position = rayOrigin + ray * hit.distance;
        hit.light.z = 0.0;
        sampleValue.rgb = transfer * rtOutgoing(hit, position, rtSunlight(hit, position, shadowtex0)) * GI_REFLECTANCE;
        sampleValue.a = hit.distance;
    }
    directions[lane] = ray;
    observations[lane] = sampleValue;
#endif
}

// Each axis owns its two signed lobes and one moment pair. Accumulation keeps
// the former serial ray order and has no cross-lane floating-point atomics.
void storeProbeAxis(int index, int axis) {
    vec4 positive = vec4(0.0);
    vec4 negative = vec4(0.0);
    vec4 moments = vec4(0.0);
    for (int i = 0; i < rtProbeRays; ++i) {
        float cosine = directions[i][axis];
        vec4 sampleValue = observations[i];
        float weight = abs(cosine);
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
    int id = int(gl_WorkGroupID.x);
    ivec3 offset = ivec3(id & 15, (id >> 4) & 7, id >> 7);
    ivec3 key = ivec3(floor(cameraPosition * 0.25)) + offset - rtProbeCount / 2;
    int index = rtProbeIndex(key);
    int lane = int(gl_LocalInvocationID.x);
    if (lane == 0) activeProbe = beginProbe(key, index) ? 1u : 0u;
    barrier();
    if (activeProbe == 0u) return;
    if (lane < rtProbeRays) traceProbeDirection(key, lane);
    barrier();
    if (lane < 3) storeProbeAxis(index, lane);
    if (lane == 0) rtProbes[index].key = ivec4(key, frameCounter);
#endif
}
