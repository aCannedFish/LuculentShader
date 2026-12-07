#ifndef LUCULENT_RIVER_CAUSTIC
#define LUCULENT_RIVER_CAUSTIC
#include "/lib/water_plant_surface.glsl"

// The long axis of a bed pixel grows at grazing angles. An isotropic filter
// with that width suppresses wave frequencies the raster cannot resolve.
float riverBedFootprint(vec3 position) {
    vec3 ray = normalize(mat3(gbufferModelViewInverse) * position);
    float angularPixel = 2.0 * abs(gbufferProjectionInverse[1][1]) / max(viewHeight, 1.0);
    return max(0.001, length(position) * angularPixel / max(abs(ray.y), 0.12));
}

// Only a native water surface at the predicted entry height can admit the
// beam. Interpolate coverage near the shore without borrowing a different
// water level from a neighbouring column.
float riverEntryCoverage(vec2 point, float height) {
    if (isEyeInWater == 1) return 1.0;
    int row = imageSize(colorimg5).y - 1;
    if (imageLoad(colorimg5, ivec2(25, row)).r != uint(frameCounter) + 1u) return 0.0;
    vec2 first = floor(point - 0.5);
    vec2 part = fract(point - 0.5);
    float coverage = 0.0;
    for (int i = 0; i < 4; ++i) {
        vec2 corner = vec2(i & 1, i >> 1);
        int id = waterPlantColumn(first + corner + 0.5);
        if (id < 0) continue;
        uint depth = imageLoad(colorimg5, waterPlantAddress(id)).r;
        if (depth == 0u) continue;
        float level = uintBitsToFloat(depth) - 4096.0;
        vec2 w = mix(1.0 - part, part, corner);
        coverage += w.x * w.y * (1.0 - smoothstep(0.04, 0.25, abs(level - height)));
    }
    return coverage;
}

// Test the actual sun-facing entry and an interior point. The second shadow
// lookup keeps extended walls from painting caustics into the sheltered bed.
float riverCausticShadow(vec3 relative) {
#if ENABLE_SHADOWS == 0
    return 1.0;
#else
    vec4 clip = shadowProjection * shadowModelView * vec4(relative, 1.0);
    vec3 coord = distortShadow(clip.xyz / max(clip.w, EPSILON)) * 0.5 + 0.5;
    if (any(lessThan(coord, vec3(0.0))) || any(greaterThan(coord, vec3(1.0)))) return 0.0;
    return filteredShadowVisibility(shadowtex1, coord.xy, coord.z - 0.00017);
#endif
}

// Invert the near-flat sunlight mapping once from its planar solution.
// The analytic derivative accounts for oblique compression along the sun's
// azimuth. The determinant gives the density of energy reaching the bed.
float riverCaustic(vec3 receiver, float depth, float footprint) {
#if SIMPLE_DIMENSION == 0 && ENABLE_WATER_WAVES == 1
    if (WATER_CAUSTICS_STRENGTH <= 0.0 || depth <= 0.025 || footprint >= 1.0) return 1.0;
    vec3 sun = normalize(mat3(gbufferModelViewInverse) * sunPosition);
    float sunlight = smoothstep(0.10, 0.30, sun.y) * (1.0 - weatherRainAmount());
    if (sunlight <= 0.001) return 1.0;
    float eta = 1.0 / 1.333;
    vec3 down = refract(-sun, vec3(0.0, 1.0, 0.0), eta);
    float vertical = -down.y;
    float path = depth / vertical;
    float strength = sunlight * exp(-0.14 * path) * (1.0 - smoothstep(0.45, 1.0, footprint));
    if (strength < 0.001) return 1.0;

    vec2 entry = receiver.xz - down.xz * path;
    vec2 waveOrigin = mod(cameraPosition.xz, 1024.0);
    float width = max(footprint, 0.025 * path);
    vec2 slope;
    vec3 curvature;
    float focus = path * (vertical - eta * sun.y);
    vec2 azimuth = eta * sun.xz / vertical;
    mat2 stretch = mat2(1.0) + outerProduct(azimuth, azimuth);
    riverWaveField(waveOrigin + entry, frameTimeCounter, width, slope, curvature);
    mat2 hessian = mat2(curvature.x, curvature.y, curvature.y, curvature.z);
    mat2 gradient = mat2(1.0) + focus * stretch * hessian;
    float scale = determinant(gradient);
    // Close to a fold no single inverse branch is reliable. Back off toward
    // the planar entry and retain the existing bounded caustic contrast.
    vec2 displacement = focus * (stretch * slope);
    vec2 correction = scale > 0.5 ? inverse(gradient) * displacement : displacement;
    correction *= min(1.0, 0.28 / max(length(correction), 0.001));
    entry -= correction;
    riverWaveField(waveOrigin + entry, frameTimeCounter, width, slope, curvature);
    hessian = mat2(curvature.x, curvature.y, curvature.y, curvature.z);
    float density = determinant(mat2(1.0) + focus * stretch * hessian);
    float gain = clamp(1.0 / max(abs(density), 0.45), 0.65, 1.65);

    vec3 inlet = vec3(entry.x, receiver.y + depth, entry.y);
    float support = riverEntryCoverage(cameraPosition.xz + entry, cameraPosition.y + inlet.y);
    if (support <= 0.001) return 1.0;
    float visibility = riverCausticShadow(inlet + vec3(0.0, 0.015, 0.0));
    visibility *= riverCausticShadow(mix(receiver, inlet, 0.25));
    return 1.0 + (gain - 1.0) * strength * support * visibility * WATER_CAUSTICS_STRENGTH;
#else
    return 1.0;
#endif
}
#endif
