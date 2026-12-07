// Require a completed current probe prepass and the standard camera projection.
#include "/settings.glsl"
#include "/lib/uniforms.glsl"
#include "/lib/rt/scene.glsl"
#include "/lib/rt/world_lights.glsl"
#include "/lib/rt/dense_demand_storage.glsl"
layout(local_size_x = 128) in;
// Iris reads the dispatch dimensions as a source directive.
const ivec3 workGroups = ivec3(1, 1, 1);
shared uint missing;

void main() {
    uint lane = gl_LocalInvocationIndex;
    uint frame = uint(frameCounter) + 1u;
    if (lane == 0u) {
        missing = 0u;
        wlDenseOptics = uvec2(0u);
    }
    bool eligible = false;
#if GI_QUALITY > 0 && ENABLE_COLOURED_LIGHTING == 1 && DEBUG_VIEW == 0 && RT_VIEW == 0
    bool perspective = all(lessThan(abs(vec3(gbufferProjection[0].w, gbufferProjection[1].w,
        gbufferProjection[3].w)), vec3(0.00001))) && gbufferProjection[2].w < -0.999;
    eligible = perspective && rtFrame == frame && rtOverflow == 0u
        && wlCounts[7] == 0u && wlCounts[0] >= wlDenseMinimumSources && isEyeInWater == 0;
#endif
    if (!eligible) {
        if (lane == 0u) wlDenseState = uvec4(frame, 0u, 0u, 0u);
        return;
    }
    barrier();
    for (uint i = lane; i < 2048u; i += 128u) {
        if (wlDenseProbeFrame[i] != frame) atomicOr(missing, 1u);
    }
    barrier();
    if (lane == 0u) wlDenseState = uvec4(frame, uint(missing == 0u), 0u, 0u);
}
