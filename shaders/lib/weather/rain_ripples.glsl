// Rain ripples.
#ifndef LIB_RAIN_RIPPLES_GLSL
#define LIB_RAIN_RIPPLES_GLSL

vec3 rainImpactHash(vec2 cell) {
    vec3 value = fract(vec3(cell.xyx) * vec3(0.1031, 0.1030, 0.0973));
    value += dot(value, value.yxz + 33.33);
    return fract((value.xxy + value.yzz) * value.zyx);
}

// Filter a circular wave over the sample footprint. As the crest widens,
// reduce its height to preserve its integrated displacement.
float rainRingSlope(float distance, float radius, float inverseWidth) {
    float phase = (distance - radius) * inverseWidth;
    return -phase * exp(-0.5 * phase * phase) * (0.004 * 0.018 * inverseWidth * inverseWidth);
}

vec2 rainRippleSlope(vec2 world, float time, float footprint) {
    float rain = weatherRainAmount() * clamp(rainBiome, 0.0, 1.0);
    float resolved = 1.0 - smoothstep(0.035, 0.22, footprint);
    if (RAIN_RIPPLE_STRENGTH <= 0.0 || rain * resolved <= 0.001) {
        return vec2(0.0);
    }
    const float cellSize = 1.6;
    vec2 coordinate = world / cellSize;
    vec2 base = floor(coordinate - 0.5);
    vec2 slope = vec2(0.0);
    float inverseWidth = inversesqrt(0.018 * 0.018 + footprint * footprint * 0.7);
    for (int x = 0; x < 2; x++) {
        for (int y = 0; y < 2; y++) {
            vec2 cell = base + vec2(float(x), float(y));
            vec3 seed = rainImpactHash(cell);
            float clock = time * mix(0.9, 1.4, seed.z) + seed.x * 7.0;
            float age = fract(clock);
            vec3 impact = rainImpactHash(cell + floor(clock) * vec2(13.7, 29.3));
            vec2 centre = (cell + 0.3 + impact.xy * 0.4) * cellSize;
            vec2 delta = world - centre;
            float distance = length(delta);
            float radius = 0.035 + age * 0.40;
            float envelope = smoothstep(0.0, 0.08, age) * (1.0 - age) * (1.0 - age);
            float derivative = rainRingSlope(distance, radius, inverseWidth);
            // The weaker trailing crest forms after the drop strikes. Both
            // waves retire continuously before the next drop enters this cell.
            float wake = smoothstep(0.18, 0.32, age);
            derivative += 0.38 * wake * rainRingSlope(distance, radius - 0.08, inverseWidth);
            slope += delta / max(distance, 0.001) * derivative * envelope;
        }
    }
    return slope * rain * resolved * RAIN_RIPPLE_STRENGTH;
}
#endif
