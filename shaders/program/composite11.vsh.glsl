// Estimate local underwater in-scattering once for the optical passes.
#include "/lib/uniforms.glsl"
#include "/lib/water/river_medium.glsl"
#if defined(IS_IRIS) && defined(LUCULENT_GLASS_COMPOSITE) && DEBUG_VIEW == 0
#include "/lib/rt/probes.glsl"
flat out int vSnowLayerPresent;
#endif

in vec3 vaPosition;
out vec3 vRiverScatter;
uniform sampler2D colortex4;

void main() {
    gl_Position = vec4(vaPosition.xy * 2.0 - 1.0, 0.0, 1.0);
    vRiverScatter = vec3(0.0);
#if defined(IS_IRIS) && defined(LUCULENT_GLASS_COMPOSITE) && DEBUG_VIEW == 0
    // Iris issues a storage barrier after the existing composite2 compute
    // dispatch. All earlier weather draws are visible to this fullscreen draw.
    vSnowLayerPresent = int(rtTransportFrame[0].y == uint(frameCounter) + 1u);
#endif
    if (isEyeInWater == 1) {
        vec4 medium = texelFetch(colortex4, ivec2(0), 0);
        float sky = clamp(medium.r, 0.0, 1.0);
        float daylight = smoothstep(-0.10, 0.15, dot(normalize(sunPosition), normalize(upPosition)));
        float block = clamp(float(eyeBrightnessSmooth.x) / 240.0, 0.0, 1.0);
        vec3 ambient = vec3(0.032, 0.17, 0.22) * sky * sky * mix(0.055, 1.0, daylight);
        vec3 local = vec3(0.13, 0.078, 0.038) * block * block * block * BLOCK_LIGHT_STRENGTH;
        vRiverScatter = ambient * exp(-0.04 * max(medium.a, 0.0) * UNDERWATER_DEPTH_DIMMING)
                      + local + vec3(0.005, 0.017, 0.022) * UNDERWATER_MIN_VISIBILITY;
    }
}
