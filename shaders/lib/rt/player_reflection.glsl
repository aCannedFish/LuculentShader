#ifndef LUCULENT_PLAYER_REFLECTION
#define LUCULENT_PLAYER_REFLECTION
#include "/lib/rt/lights.glsl"
#include "/lib/rt/trace.glsl"

// Bound the fallback by the player mesh and any earlier screen hit.
// Only the actual first alpha-tested intersection can replace a reflection.
bool rtPlayerSegment(vec3 origin, vec3 ray, float limit, out float end) {
    end = 0.0;
    if (rtFrame != uint(frameCounter) + 1u || rtPlayerLow.w == 0) return false;
    vec3 lower = vec3(rtPlayerLow.xyz) / 256.0 - 0.005 - origin;
    vec3 upper = vec3(rtPlayerHigh.xyz) / 256.0 + 0.005 - origin;
    vec3 inverse = mix(vec3(-1.0), vec3(1.0), greaterThanEqual(ray, vec3(0.0)))
                 / max(abs(ray), vec3(1e-8));
    vec3 a = min(lower * inverse, upper * inverse);
    vec3 b = max(lower * inverse, upper * inverse);
    float start = max(0.001, max(a.x, max(a.y, a.z)));
    end = min(limit, min(b.x, min(b.y, b.z)));
    return end > start;
}

bool rtReflectedPlayer(RtHit hit) {
    return (rtTriangles[hit.triangle].flags & rtPlayerBit) != 0u;
}
#endif
