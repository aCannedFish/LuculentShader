#ifndef LIB_RAIN_RIPPLES_GLSL
#define LIB_RAIN_RIPPLES_GLSL
uniform sampler3D rtSurfaceRain;

// The animation stores XZ slopes of overlapping impacts at two bandwidths.
// Rotating its world coordinates and shifting the phase across space keep
// adjacent tiles from playing the same wave at the same instant.
vec2 rainRippleSlope(vec2 world, float time, float footprint) {
    float rain = weatherRainAmount() * clamp(rainBiome, 0.0, 1.0);
    if (RAIN_RIPPLE_STRENGTH <= 0.0 || rain <= 0.001 || footprint >= 0.22) return vec2(0.0);
    const mat2 rotation = mat2(0.8, 0.6, -0.6, 0.8);
    vec2 plane = rotation * world / 2.8;
    // The Iris timer wraps after an hour: 0.75 cycles/s finishes on a loop boundary.
    float phase = fract(time * 0.75 + dot(plane, vec2(0.217, 0.361)));
    vec3 coordinate = vec3((fract(plane) * 128.0 + 1.0) / 130.0,
                           (phase * 48.0 + 1.5) / 50.0);
    // The wrapped border also interpolates through the last frame and texel.
    vec4 field = textureLod(rtSurfaceRain, coordinate, 0.0);
    vec4 encoded = (field * 255.0 - 128.0) / 127.0;
    vec4 gradient = encoded * abs(encoded) * 0.35;
    vec2 slope = mix(gradient.rg, gradient.ba, smoothstep(0.018, 0.11, footprint));
    float resolved = 1.0 - smoothstep(0.075, 0.22, footprint);
    return transpose(rotation) * slope * (rain * resolved * RAIN_RIPPLE_STRENGTH);
}
#endif
