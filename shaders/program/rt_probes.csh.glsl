#include "/settings.glsl"
#include "/lib/uniforms.glsl"
#include "/lib/core/space_shadow.glsl"
#include "/lib/rt/radiance.glsl"
#include "/lib/rt/probes.glsl"
#include "/lib/rt/dirty.glsl"
layout(local_size_x = 32) in;
const ivec3 workGroups = ivec3(64, 1, 1);

// A stratified sphere rotates between updates. Directional first and second
// moments are stored alongside six irradiance lobes for visibility filtering.
uniform int rtProbeRays;
void main() {
#if GI_QUALITY > 0
    int id = int(gl_GlobalInvocationID.x);
    ivec3 offset = ivec3(id & 15, (id >> 4) & 7, id >> 7);
    ivec3 key = ivec3(floor(cameraPosition * 0.25)) + offset - rtProbeCount / 2;
    int index = rtProbeIndex(key);
    ivec4 old = rtProbes[index].key;
    bool valid = all(equal(key, old.xyz)) && old.w > 0 && old.w <= frameCounter
        && frameCounter - old.w <= 32;
    uint signature = rtSceneHash[index];
    for (int face = 0; face < 6; ++face) {
        ivec3 d = ivec3(0);
        d[face / 2] = (face & 1) == 0 ? 1 : -1;
        signature ^= rtMixBits(rtSceneHash[rtRingTile(key + d)] + uint(face));
    }
    ivec3 tileCell = key * 4 + 2 - ivec3(floor(cameraPosition)) + rtExtent / 2;
    if (lpvInside(tileCell)) {
        ivec4 ids = rtTileCandidates[rtTileIndex(tileCell / 4)];
        for (int i = 0; i < 3 && ids[i] >= 0; ++i) {
            ivec3 source = lpvCell(ids[i]);
            ivec3 absolute = source + lpvOrigin(cameraPosition);
            signature ^= rtMixBits(rtPositionHash(absolute) ^ lpvVoxel(source));
        }
    }
    bool dirty = !valid || signature != rtProbeSignatures[index];
    if (!dirty && ((index ^ frameCounter) & 15) != 0) return;
    // Prioritise local changes while moving the volume. Newly exposed far
    // probes fill over four frames, leaving their previous world keys invalid.
    vec3 relativeProbe = vec3(key * 4) + 2.5 - cameraPosition;
    bool moving = length(cameraPosition - previousCameraPosition) > 0.025;
    if (dirty && moving && dot(relativeProbe, relativeProbe) > 100.0
        && ((index ^ frameCounter) & 3) != 0) return;
    rtProbeSignatures[index] = signature;
    vec3 origin = vec3(key * 4) + 2.5 - floor(cameraPosition);
    vec3 relocation = vec3(0.0);
    ivec3 home = ivec3(floor(origin)) + rtExtent / 2;
    if (!lpvInside(home)) return;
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
            return;
        }
    }
    origin += relocation;
    vec4 sums[6];
    vec2 distances[6];
    for (int i = 0; i < 6; ++i) {
        sums[i] = vec4(0.0);
        distances[i] = vec2(0.0);
    }
    float rotation = fract(float(index) * 0.618034 + float(frameCounter / 8) * 0.381966);
    for (int i = 0; i < rtProbeRays; ++i) {
        float y = (float(i) + 0.5) * (2.0 / float(rtProbeRays)) - 1.0;
        float phi = 6.2831853 * fract(float(i) * 0.618034 + rotation);
        float radius = sqrt(1.0 - y * y);
        vec3 ray = vec3(radius * cos(phi), y, radius * sin(phi));
        RtHit hit;
        int state = rtFirstHit(origin, ray, 20.0, hit);
        float distance = state == RT_HIT ? hit.distance : 20.0;
        vec3 sampleLight = vec3(0.0);
        if (state == RT_HIT) {
            vec3 pos = origin + ray * distance;
            // Directly visible emissive power is handled by the local light estimator.
            hit.light.z = 0.0;
            sampleLight = rtOutgoing(hit, pos, rtSunlight(hit, pos, shadowtex0)) * GI_REFLECTANCE;
        }
        for (int axis = 0; axis < 3; ++axis) {
            int face = axis * 2 + int(ray[axis] < 0.0);
            float weight = abs(ray[axis]);
            sums[face] += vec4(sampleLight, 1.0) * weight;
            distances[face] += vec2(distance, distance * distance) * weight;
        }
    }
    for (int face = 0; face < 6; ++face) {
        vec3 energy = sums[face].rgb / max(sums[face].a, 0.001);
        vec2 moments = distances[face] / max(sums[face].a, 0.001);
        float history = valid && !dirty ? 0.4 : 0.0;
        rtProbes[index].energy[face] = vec4(mix(energy, valid ? rtProbes[index].energy[face].rgb : energy, history), 1.0);
        int axis = face / 2;
        if ((face & 1) == 0) rtProbes[index].moments[axis].xy = moments;
        else rtProbes[index].moments[axis].zw = moments;
    }
    rtProbes[index].energy[0].w = relocation.x;
    rtProbes[index].energy[1].w = relocation.y;
    rtProbes[index].energy[2].w = relocation.z;
    rtProbes[index].key = ivec4(key, frameCounter);
#endif
}
