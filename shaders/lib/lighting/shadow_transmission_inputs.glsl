#ifndef LUCULENT_SHADOW_TRANSMISSION_INPUTS
#define LUCULENT_SHADOW_TRANSMISSION_INPUTS
// The nearest caster stores its optical transfer; opaque depth behind it
// prevents a stained pane from admitting light through a second solid.
uniform sampler2D shadowtex1;
uniform sampler2D shadowcolor0;

// A lit sample needs only the first depth. A translucent caster supplies its
// RGB transfer when no solid surface on the same light ray blocks the receiver.
vec3 shadowSampleTransfer(vec2 sampleUv, float receiver, float depth) {
    if (receiver <= depth) {
        return vec3(1.0);
    }
    vec4 caster = texture(shadowcolor0, sampleUv);
    if (abs(caster.a - 0.5) < 0.125 && receiver <= texture(shadowtex1, sampleUv).r) {
#if ENABLE_COLOURED_LIGHTING == 0
        return vec3(luma(caster.rgb));
#else
        return caster.rgb;
#endif
    }
    return vec3(0.0);
}
#endif
