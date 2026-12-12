#define SIMPLE_VARYING in
/* RENDERTARGETS: 15 */
layout(location=0) out vec4 fullOut0;
#include "/lib/uniforms.glsl"
#include "/lib/core/common.glsl"
#include "/lib/core/space_forward.glsl"
#include "/lib/water/surface_access.glsl"
#include "/lib/water/river_medium.glsl"
#define WL_RAW_RASTER_READ
#include "/lib/rt/player_reflection.glsl"
#include "/lib/rt/radiance.glsl"
uniform sampler2D colortex6;
uniform sampler2D colortex9;
uniform sampler2D depthtex2;
in vec3 vRiverScatter;

// March the BSL water ray through the paired opaque depth and HDR buffers.
// A clear depth or a hit behind the starting surface cannot add a reflection.
vec4 bslWaterScreenRay(vec3 origin, vec3 direction, out float path) {
    float stepLength = 1.2;
    float travelled = stepLength;
    int refinements = 0;
    path = 0.0;
    // Keep the reference budget on normal viewports and bound the work on
    // tiny render targets. The runtime bound also leaves the march as a loop.
    int visitLimit = min(textureSize(depthtex2, 0).x, 40);
    for (int visit = 0; visit < visitLimit; ++visit) {
        vec3 point = origin + direction * travelled;
        vec4 clip = gbufferProjection * vec4(point, 1.0);
        if (abs(clip.w) < 1e-7) break;
        vec3 projected = clip.xyz / clip.w * 0.5 + 0.5;
        if (any(lessThan(projected, vec3(0.0))) || any(greaterThan(projected, vec3(1.0)))) break;
        float depth = textureLod(depthtex2, projected.xy, 0.0).r;
        if (depth < 0.999999) {
            vec3 receiver = screenToView(projected.xy, depth);
            float threshold = 1.1 * pow(stepLength * pow(travelled, 0.11), 1.1);
            if (dot(receiver - origin, direction) > 0.0 && distance(point, receiver) < threshold) {
                ++refinements;
                if (refinements == 4) {
                    vec4 colour = textureLod(colortex6, projected.xy, 0.0);
                    vec2 edge = 2.0 * abs(projected.xy - 0.5);
                    path = distance(origin, receiver);
                    float coverage = clamp(1.0 - pow(max(edge.x, edge.y), 120.0), 0.0, 1.0);
                    return vec4(colour.rgb, colour.a > 0.5 ? coverage : 0.0);
                }
                travelled -= stepLength;
                stepLength *= 0.1;
            }
        }
        stepLength *= 1.8;
        travelled += stepLength;
    }
    return vec4(0.0);
}

// The reference reflection marches the screen and fades to the environment
// at its edges. Underwater reflection retains the incident water's absorption.
void main() {
    fullOut0 = vec4(0.0);
    bool submerged = isEyeInWater == 1;
    if (isEyeInWater > 1 || (!submerged && WATER_REFLECTION_STRENGTH <= 0.0)) return;
    ivec2 pixel = ivec2(gl_FragCoord.xy);
    vec4 surface = waterSurfaceAtPixel(colortex9, pixel);
    if (surface.a <= 0.0 || any(notEqual(rtWaterAnchor(colortex9, pixel), pixel))) return;
    vec2 uv = gl_FragCoord.xy / vec2(viewWidth, viewHeight);
    vec3 origin = waterSurfacePosition(uv, surface.a);
    vec3 normal = decodeNormal(surface.xy);
    vec3 reflected = normalize(reflect(normalize(origin), normal));
    float path;
    vec4 hit = bslWaterScreenRay(origin, reflected, path);
    // The first-person depth layer omits the body. Check only rays that
    // intersect the current model bounds before the BSL receiver. Each side
    // of the waterline uses its own reflected hemisphere and medium.
    vec3 ray = normalize(mat3(gbufferModelViewInverse) * reflected);
    vec3 start = viewToWorld(origin) + fract(cameraPosition) + ray * 0.006;
    float end;
    if (rtPlayerSegment(start, ray, hit.a > 0.0 ? path : 32.0, end)) {
        RtHit player;
        if (rtFirstHit(start, ray, end, player) == RT_HIT && rtReflectedPlayer(player)) {
            vec3 point = start + ray * player.distance;
            path = player.distance + 0.006;
            vec3 light = rtOutgoing(player, point, rtSunlight(player, point, shadowtex0));
            hit = vec4(light, 1.0);
        }
    }
    if (submerged) {
        vec3 medium = riverVolume(vec3(0.0), vRiverScatter, 512.0);
        if (hit.a > 0.0) hit.rgb = riverVolume(hit.rgb, vRiverScatter, path);
        fullOut0 = vec4(mix(medium, hit.rgb, hit.a), 1.0);
        return;
    }
    // Zero alpha marks untraced pixels; one plus coverage is an air ray.
    fullOut0 = vec4(hit.rgb * hit.a, 1.0 + hit.a);
}
