// Final filtering runs in display space and precedes output dithering.
#define SIMPLE_VARYING in
layout(location=0) out vec4 fullOut0;
#include "/settings.glsl"
#include "/lib/uniforms.glsl"
#include "/lib/core/common.glsl"
#include "/lib/core/space_forward.glsl"
#include "/lib/core/noise.glsl"
#include "/lib/post/bloom.glsl"
uniform sampler2D colortex0;
uniform sampler2D colortex3;
uniform sampler2D depthtex0;
#include "/lib/water_screen_images.glsl"
#include "/lib/core/debug.glsl"
#include "/lib/core/fxaa.glsl"
SIMPLE_VARYING vec2 vScreenUv;

#if RT_VIEW == 1
#include "/lib/rt/trace.glsl"
#endif
void main() {
    vec3 color = filterDisplayEdges(colortex0, vScreenUv);
    color = applyDither(color, vScreenUv);
    color = applyDebugView(color, vScreenUv);
#if RT_VIEW == 1
    vec3 ray = normalize(mat3(gbufferModelViewInverse) * screenToView(vScreenUv, 0.5));
    RtHit hit;
    vec3 eye = fract(cameraPosition) + gbufferModelViewInverse[3].xyz;
    int state = rtFirstHit(eye, ray, 72.0, hit);
    color = state == RT_HIT ? pow(hit.albedo, vec3(1.0 / 2.2)) : state == RT_INCOMPLETE ? vec3(1.0, 0.0, 0.2) : vec3(0.38, 0.02, 0.42);
#endif
    fullOut0 = vec4(color, 1.0);
}
