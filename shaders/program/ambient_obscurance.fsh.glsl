// Use the native opaque depth from before the hand draw. Preserve the indirect
// radiance for deferred composition, replacing only the coverage channel.
/* RENDERTARGETS: 4 */
#include "/settings.glsl"
#include "/lib/uniforms.glsl"
#include "/lib/core/common.glsl"
#include "/lib/core/space_forward.glsl"
uniform sampler2D depthtex2;
#include "/lib/lighting/ambient_occlusion.glsl"
layout(location=0) out vec4 aoOut;
void main() {
#if SSAO_QUALITY > 0
    ivec2 pixel = ivec2(gl_FragCoord.xy);
    vec4 indirect = texelFetch(colortex4, pixel, 0);
    float depth = texelFetch(depthtex2, pixel, 0).r;
    float mask = 0.0;
    if (depth < 0.999999 && indirect.a > 0.5) {
        mask = 1.0 + screenAmbientVisibility(gl_FragCoord.xy / vec2(textureSize(depthtex2, 0)), depth);
    }
    aoOut = vec4(indirect.rgb, mask);
#else
    aoOut = vec4(0.0);
#endif
}
