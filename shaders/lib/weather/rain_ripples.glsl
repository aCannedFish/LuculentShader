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

// The displaced sheet rises and falls under gravity. Its rim briefly breaks
// into four or five lobes; subpixel lobes converge to an ordinary round rim.
vec2 rainCrownGradient(vec2 radial, float distance, float radius, float seconds,
                       float phase, float gaussian, float inverseWidth, float footprint, float seed) {
    float launchSpeed = mix(0.48, 0.66, seed);
    float lifetime = 2.0 * launchSpeed / 9.81;
    if (seconds >= lifetime || abs(phase) >= 5.0 || distance <= 0.001) return vec2(0.0);
    float age = seconds / lifetime;
    float height = seconds * (launchSpeed - 4.905 * seconds)
                 * smoothstep(0.0, 0.18, age) * (1.0 - smoothstep(0.80, 1.0, age));
    vec2 twice = vec2(radial.x * radial.x - radial.y * radial.y, 2.0 * radial.x * radial.y);
    vec2 angle = vec2(twice.x * twice.x - twice.y * twice.y, 2.0 * twice.x * twice.y);
    float lobes = 4.0;
    if (seed > 0.5) {
        angle = vec2(dot(angle, vec2(radial.x, -radial.y)), dot(angle, radial.yx));
        lobes = 5.0;
    }
    vec2 rotation = vec2(cos(seed * 6.2831853), sin(seed * 6.2831853));
    float angularWidth = lobes * footprint / radius;
    float variation = 0.32 / (1.0 + angularWidth * angularWidth);
    float angularShape = dot(rotation, angle);
    float innerWidth = 0.60 * radius;
    float inner = clamp(distance / innerWidth, 0.0, 1.0);
    float rim = inner * inner * (3.0 - 2.0 * inner);
    float rimDerivative = 6.0 * inner * (1.0 - inner) / innerWidth;
    float radialSlope = (rimDerivative - rim * phase * inverseWidth) * (1.0 + variation * angularShape);
    float tangentSlope = rim * lobes * variation * dot(rotation, vec2(-angle.y, angle.x)) / distance;
    return height * (0.018 * inverseWidth) * gaussian
         * (radial * radialSlope + vec2(-radial.y, radial.x) * tangentSlope);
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
            float rate = mix(0.9, 1.4, seed.z);
            float clock = time * rate + seed.x * 7.0;
            float age = fract(clock);
            vec3 impact = rainImpactHash(cell + floor(clock) * vec2(13.7, 29.3));
            vec2 centre = (cell + 0.3 + impact.xy * 0.4) * cellSize;
            vec2 delta = world - centre;
            float distance = length(delta);
            float radius = 0.035 + age * 0.40;
            float phase = (distance - radius) * inverseWidth;
            // Outside six widths both the impact and its inner wake have
            // negligible slopes. Most neighbouring cells take this path.
            if (phase > 6.0) continue;
            float gaussian = exp(-0.5 * phase * phase);
            vec2 radial = delta / max(distance, 0.001);
            float envelope = smoothstep(0.0, 0.08, age) * (1.0 - age) * (1.0 - age);
            float derivative = -phase * gaussian * (0.004 * 0.018 * inverseWidth * inverseWidth);
            // The weaker trailing crest forms after the drop strikes. Both
            // waves retire continuously before the next drop enters this cell.
            float wake = smoothstep(0.18, 0.32, age);
            derivative += 0.38 * wake * rainRingSlope(distance, radius - 0.08, inverseWidth);
            slope += radial * derivative * envelope;
            slope += rainCrownGradient(radial, distance, radius, age / rate, phase,
                                       gaussian, inverseWidth, footprint, impact.z);
        }
    }
    return slope * rain * resolved * RAIN_RIPPLE_STRENGTH;
}
#endif
