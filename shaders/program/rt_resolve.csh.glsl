#include "/settings.glsl"
#include "/lib/uniforms.glsl"
#include "/lib/rt/trace.glsl"
#include "/lib/rt/lights.glsl"
#include "/lib/rt/probes.glsl"
#include "/lib/rt/dirty.glsl"
layout(local_size_x = 4, local_size_y = 4, local_size_z = 4) in;
const ivec3 workGroups = ivec3(16, 8, 16);
shared uint groupSignature;
shared uint validCorners;
shared vec3 endpoints[8];

// Reuse links only while the same enclosing geometry and probe positions are
// present. Ignore irradiance changes: they cannot alter path visibility.
void main() {
#if GI_QUALITY > 0
    ivec3 cameraCell = ivec3(floor(cameraPosition));
    ivec3 base = rtProbeBase(cameraCell) - rtProbeCount / 2 + ivec3(gl_WorkGroupID);
    ivec3 cell = base * 4 + 2 + ivec3(gl_LocalInvocationID);
    uint index = gl_LocalInvocationIndex;
    if (index == 0u) {
        uint signature = rtPositionHash(base);
        uint valid = 0u;
        for (int i = 0; i < 8; ++i) {
            ivec3 key = base + rtProbeCorner(i);
            int slot = rtProbeIndex(key);
            if (rtProbeValid(key, slot)) {
                valid |= 1u << uint(i);
                endpoints[i] = rtProbeRelative(key, slot, cameraCell);
                ivec3 relocated = ivec3(floor(endpoints[i])) + cameraCell;
                signature = rtMixBits(signature ^ rtPositionHash(relocated));
            }
            signature = rtMixBits(signature ^ rtSceneHash[rtRingTile(key)]);
        }
        // At the scrolling capture boundary a formerly missing ray may become observable.
        ivec3 edge = abs(base * 4 + 4 - cameraCell);
        if (any(greaterThanEqual(edge, rtExtent / 2 - 5))) {
            signature ^= rtPositionHash(cameraCell);
        }
        groupSignature = signature ^ valid ^ rtMixBits(rtOverflow);
        validCorners = valid;
    }
    barrier();
    int slot = rtProbeLinkIndex(cell);
    uint key = rtPositionHash(cell);
    uvec4 previous = rtProbeLinks[slot];
    uint stamp = uint(frameCounter) + 1u;
    if (previous.x == key && previous.y == groupSignature && previous.w > 0u
        && previous.w < stamp && stamp - previous.w <= 32u) {
        rtProbeLinks[slot].w = stamp;
        return;
    }
    vec3 origin = vec3(cell - cameraCell) + 0.5;
    uint links = 0u;
    for (int i = 0; i < rtInterpolationCorners; ++i) {
        if ((validCorners & (1u << uint(i))) == 0u) continue;
        vec3 delta = endpoints[i] - origin;
        float distance = length(delta);
        vec3 transfer = distance <= 0.002 ? vec3(1.0)
            : rtVisibility(origin, delta / distance, distance - 0.001);
        float transmission = dot(transfer, vec3(0.2126, 0.7152, 0.0722));
        links |= uint(round(clamp(transmission, 0.0, 1.0) * 15.0)) << uint(4 * i);
    }
    rtProbeLinks[slot] = uvec4(key, groupSignature, links, stamp);
#endif
}
