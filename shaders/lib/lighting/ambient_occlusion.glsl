// Deterministic screen-space ambient obscurance, evaluated before transparency.
// Opaque depth excludes the first-person layer and does not include water yet.
#ifndef LIB_AMBIENT_OCCLUSION_GLSL
#define LIB_AMBIENT_OCCLUSION_GLSL
#if SSAO_QUALITY > 0
uniform sampler2D colortex4;

// Attenuate the captured indirect term without changing direct light or emission.
vec3 applyAmbientOcclusion(vec3 color, vec3 indirect, float visibility) {
    return max(color - indirect * (1.0 - visibility), vec3(0.0));
}

// Reconstruct from the actual pixel centre, including at viewport boundaries.
vec3 aoViewPosition(ivec2 pixel) {
    ivec2 size = textureSize(depthtex2, 0);
    pixel = clamp(pixel, ivec2(0), size - 1);
    float depth = texelFetch(depthtex2, pixel, 0).r;
    return screenToView((vec2(pixel) + 0.5) / vec2(size), min(depth, 0.999999));
}

// Ignore zero differences introduced by the viewport clamp.
vec3 aoNearestDifference(vec3 first, vec3 second) {
    if (dot(first, first) < 1e-20) {
        return second;
    }
    if (dot(second, second) < 1e-20) {
        return first;
    }
    return abs(first.z) < abs(second.z) ? first : second;
}

// The nearer difference avoids fitting a false plane across a silhouette.
// This uses pre-hand geometry even when the normal buffer contains the hand.
vec3 aoGeometricNormal(ivec2 pixel, vec3 position) {
    vec3 left = position - aoViewPosition(pixel + ivec2(-1, 0));
    vec3 right = aoViewPosition(pixel + ivec2(1, 0)) - position;
    vec3 down = position - aoViewPosition(pixel + ivec2(0, -1));
    vec3 up = aoViewPosition(pixel + ivec2(0, 1)) - position;
    ivec2 last = textureSize(depthtex2, 0) - 1;
    vec3 dx = pixel.x == 0 ? right : pixel.x == last.x ? left : aoNearestDifference(left, right);
    vec3 dy = pixel.y == 0 ? up : pixel.y == last.y ? down : aoNearestDifference(down, up);
    vec3 normal = cross(dx, dy);
    // Pixel-scale triangle areas can be tiny close to the camera. A general
    // vector epsilon would replace valid planes with the camera direction.
    float area = dot(normal, normal);
    normal = area > 1e-25 ? normal * inversesqrt(area)
        : safeNormalize(-position, vec3(0.0, 0.0, 1.0));
    return dot(normal, -position) < 0.0 ? -normal : normal;
}

// A world-space radius with a bounded screen footprint keeps nearby contacts
// detailed. Distant, subpixel and out-of-view samples fade without clamped taps.
float screenAmbientVisibility(vec2 uv, float depth) {
#if SSAO_QUALITY == 1
    const int samples = 8;
    const float maximumDistance = 48.0;
#else
    const int samples = 12;
    const float maximumDistance = 80.0;
#endif
    vec2 size = vec2(textureSize(depthtex2, 0));
    ivec2 center = ivec2(uv * size);
    vec2 centerUv = (vec2(center) + 0.5) / size;
    vec3 position = screenToView(centerUv, depth);
    float distance = -position.z;
    if (distance >= maximumDistance || distance <= 0.0 || SSAO_STRENGTH <= 0.0) {
        return 1.0;
    }
    vec2 projectedRadius = abs(vec2(gbufferProjection[0][0], gbufferProjection[1][1]))
        * (0.5 * 1.25 / max(distance, 0.05));
    float pixels = max(projectedRadius.x * size.x, projectedRadius.y * size.y);
    float footprint = min(1.0, 48.0 / max(pixels, 0.001));
    float radius = 1.25 * footprint;
    projectedRadius *= footprint;
    float fade = smoothstep(1.0, 2.0, pixels)
        * (1.0 - smoothstep(maximumDistance * 0.75, maximumDistance, distance));
    if (fade <= 0.0) {
        return 1.0;
    }
    vec3 normal = aoGeometricNormal(center, position);
    // A 4x4 tile stratifies 16 rotations and radial phases. The dense resolve
    // covers one full tile at every receiver, cancelling the sampling lattice.
    const int phases[16] = int[16](0, 8, 2, 10, 12, 4, 14, 6, 3, 11, 1, 9, 15, 7, 13, 5);
    float phase = (float(phases[(center.x & 3) + 4 * (center.y & 3)]) + 0.5) / 16.0;
    float rotation = 6.283185307 * phase;
    float sum = 0.0;
    for (int i = 0; i < samples; ++i) {
        float u = (float(i) + 0.12 + 0.76 * fract(phase * 5.0)) / float(samples);
        float angle = float(i) * 2.39996323 + rotation;
        vec2 sampleUv = centerUv + vec2(cos(angle), sin(angle)) * sqrt(u) * projectedRadius;
        if (any(lessThan(sampleUv, vec2(0.0))) || any(greaterThanEqual(sampleUv, vec2(1.0)))) continue;
        ivec2 pixel = ivec2(sampleUv * size);
        float sampleDepth = texelFetch(depthtex2, pixel, 0).r;
        if (sampleDepth >= 0.999999) continue;
        vec3 point = screenToView((vec2(pixel) + 0.5) / size, sampleDepth);
        vec3 delta = point - position;
        float separation = length(delta);
        float proximity = 1.0 - smoothstep(radius * 0.08, radius, separation);
        float thickness = 1.0 - smoothstep(radius * 0.27, radius * 0.85, abs(delta.z));
        float cosine = dot(normal, delta) / max(separation, 0.0001);
        sum += smoothstep(0.03, 0.92, cosine) * proximity * thickness;
    }
    float visibility = exp2(-2.9 * SSAO_STRENGTH * sum / float(samples));
    return mix(1.0, visibility, fade);
}

// The prepass stores 1 + visibility in C4 alpha. Zero denotes missing geometry.
// A plane-distance filter smooths the finite sampling pattern without darkening
// sky, hands, distant receivers or the opposite side of a depth discontinuity.
float resolveAmbientVisibility(ivec2 centre, float depth, vec3 normal, float centreValue) {
    ivec2 size = textureSize(depthtex2, 0);
    vec3 position = screenToView((vec2(centre) + 0.5) / vec2(size), depth);
    float scale = max(0.012, -position.z * 3.0 * abs(gbufferProjectionInverse[1][1]) / float(size.y));
    if (centreValue >= 0.99998) {
        bool needsFilter = false;
        for (int j = 0; j < 4; ++j) {
            ivec2 group = centre - 1 + 2 * ivec2(j & 1, j >> 1);
            vec4 values = textureGather(colortex4, vec2(group) / vec2(size), 3);
            needsFilter = needsFilter || any(lessThan(abs(values - 1.5), vec4(0.49997)));
        }
        if (!needsFilter) return 1.0;
    }
    float sum = 0.0;
    float weights = 0.0;
    for (int y = -2; y < 2; ++y) {
        for (int x = -2; x < 2; ++x) {
            ivec2 tap = clamp(centre + ivec2(x, y), ivec2(0), size - 1);
            float encoded = texelFetch(colortex4, tap, 0).a;
            if (encoded < 1.0) continue;
            vec3 delta = aoViewPosition(tap) - position;
            float weight = 1.0 - smoothstep(scale, scale * 3.0, abs(dot(normal, delta)));
            weight *= 1.0 - smoothstep(0.12 + scale * 3.0, 0.5 + scale * 8.0, abs(delta.z));
            sum += (encoded - 1.0) * weight;
            weights += weight;
        }
    }
    return weights > 0.0 ? sum / weights : centreValue;
}
#endif
#endif
