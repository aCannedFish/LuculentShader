// Periodic optical slopes and their matching curvature for refracted sunlight.
#ifndef LUCULENT_RIVER_WAVES
#define LUCULENT_RIVER_WAVES
uniform sampler2D rtRiverSpectrum;

// Each half of the atlas has a one-texel periodic border. The gradient and
// Hessian come from the same Fourier coefficients; neither lookup moves a vertex.
vec3 riverDerivative(vec2 phase, float halfIndex) {
    vec2 uv = (vec2(1.0 + 130.0 * halfIndex, 1.0) + fract(phase) * 128.0) / vec2(260.0, 130.0);
    return (textureLod(rtRiverSpectrum, uv, 0.0).rgb * 255.0 - 127.0) * (4.5 / 127.0);
}

// Advect one narrow band at its own gravity-wave speed. Rotate derivatives
// back to world space and integrate short waves over the projected footprint.
void riverWaveBand(vec2 p, float clock, float footprint, vec2 axis, float period,
                   vec2 cycles, vec2 offset, float rms, inout vec2 slope, inout vec3 curvature) {
    vec2 side = vec2(-axis.y, axis.x);
    vec2 phase = vec2(dot(axis, p), dot(side, p)) / period + offset - clock * cycles;
    float k = 62.831853 / period;
    float width = 1.7 * k * footprint;
    float weight = rms * WATER_WAVE_STRENGTH * exp(-0.32 * width * width);
    vec2 grad = riverDerivative(phase, 0.0).xy;
    slope += weight * (grad.x * axis + grad.y * side);
    vec3 h = riverDerivative(phase, 1.0);
    float aa = axis.x * axis.x;
    float bb = axis.y * axis.y;
    float ab = axis.x * axis.y;
    curvature += k * weight * vec3(aa*h.x - 2.0*ab*h.y + bb*h.z,
                                   ab*(h.x-h.z) + (aa-bb)*h.y,
                                   bb*h.x + 2.0*ab*h.y + aa*h.z);
}

void riverWaveField(vec2 surfaceXZ, float time, float footprint,
                    out vec2 slope, out vec3 curvature) {
    slope = vec2(0.0);
    curvature = vec3(0.0);
#if ENABLE_WATER_WAVES == 1
    vec2 p = mod(surfaceXZ, 1024.0);
    float clock = time / 3600.0;
    riverWaveBand(p, clock, footprint, vec2(1.0, 0.0), 64.0,
                  vec2(166.0, 60.0), vec2(0.0), 0.017, slope, curvature);
    riverWaveBand(p, clock, footprint, vec2(2.0, 3.0) / sqrt(13.0), 128.0 / sqrt(13.0),
                  vec2(220.0, 85.0), vec2(0.43, 0.19), 0.011, slope, curvature);
    riverWaveBand(p, clock, footprint, vec2(1.0, -2.0) / sqrt(5.0), 16.0 / sqrt(5.0),
                  vec2(503.0, 183.0), vec2(0.21, 0.73), 0.0045, slope, curvature);
#endif
}

// Gravity advects the waterfall pattern down its native face. World sampling
// keeps the small disturbances continuous across neighbouring blocks.
vec3 riverCurrentGradient(vec3 position, float time, float footprint) {
    vec2 phase = vec2(position.x + position.z, position.y) / 16.0;
    phase.y += time * (711.0 / 3600.0);
    vec2 gradient = riverDerivative(phase, 0.0).xy;
    float width = 6.7 * footprint;
    return vec3(gradient.x, gradient.y, gradient.x)
         * (0.013 * WATER_WAVE_STRENGTH * exp(-0.32 * width * width));
}
#endif
