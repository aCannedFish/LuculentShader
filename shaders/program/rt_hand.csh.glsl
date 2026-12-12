// Each cell casts at most two short native shadow rays. Missing and
// incomplete geometry is treated as blocked. An empty hand does no work.
#define RT_HAND_VISIBILITY
#include "/lib/uniforms.glsl"
#include "/lib/core/common.glsl"
#include "/lib/lighting/local_volume.glsl"
#include "/lib/rt/trace.glsl"
layout(local_size_x = 4, local_size_y = 4, local_size_z = 4) in;
const ivec3 workGroups = ivec3(5, 5, 5);
#if ENABLE_COLOURED_LIGHTING == 1
shared vec3 sourcePosition[2];

// The nominal grip can cross a wall as the player brushes against it.
// Constrain the emitter to the visible segment from the eye to the grip.
vec3 rtVisibleGrip(int hand, vec3 eye) {
    vec3 grip = rtHandOrigin(hand);
    vec3 segment = grip - eye;
    float distance = length(segment);
    vec3 direction = segment / max(distance, 0.001);
    RtHit hit;
    int state = rtFirstHit(eye, direction, distance, hit);
    if (state == RT_CLEAR) return grip;
    if (state != RT_HIT) return eye;
    return eye + direction * max(hit.distance - 0.025, 0.0);
}
#endif

void main() {
#if ENABLE_COLOURED_LIGHTING == 1
    if (rtHandLevel(0) + rtHandLevel(1) == 0) return;
    ivec3 cell = ivec3(gl_GlobalInvocationID.xyz);
    vec3 eye = fract(cameraPosition) - relativeEyePosition;
    if (gl_LocalInvocationIndex < 2u) {
        int hand = int(gl_LocalInvocationIndex);
        vec3 source = rtHandLevel(hand) > 0 ? rtVisibleGrip(hand, eye) : eye;
        sourcePosition[hand] = source;
        if (all(equal(gl_WorkGroupID, uvec3(0)))) {
            rtHeldOrigins[hand] = floatBitsToUint(vec4(source, 1.0));
        }
    }
    barrier();
    vec3 point = floor(eye) + vec3(cell) - 9.5;
    uvec2 visible = uvec2(0u);
    for (int hand = 0; hand < 2; ++hand) {
        int level = rtHandLevel(hand);
        if (level == 0) continue;
        vec3 source = sourcePosition[hand];
        vec3 ray = source - point;
        float d = length(ray);
        if (d >= min(float(level),8.0) + 1.6) continue;
        vec3 transmission = rtVisibility(point, ray / max(d, 0.001), d - 0.002);
        visible[hand] = packUnorm4x8(vec4(transmission,1.0));
    }
    rtHandPaths[rtHandCell(cell)] = visible;
    if (all(equal(cell, ivec3(0)))) rtPlayerHigh.w = frameCounter + 1;
#endif
}
