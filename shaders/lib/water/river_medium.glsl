#ifndef LUCULENT_RIVER_MEDIUM
#define LUCULENT_RIVER_MEDIUM

// RGB attenuation per block. The absorption spectrum and the suspended
// particles have separate controls. A zero-length interval is transparent.
float riverScatteringCoefficient() {
    return (0.006 + WATER_TURBIDITY + 0.22 * WATER_SURFACE_OPACITY) * UNDERWATER_DENSITY;
}

vec3 riverExtinction() {
    vec3 absorption = mix(vec3(0.215, 0.076, 0.036), vec3(0.140, 0.046, 0.021),
                          WATER_COLOR_LIGHTNESS);
    return absorption * WATER_ABSORPTION * UNDERWATER_DENSITY + riverScatteringCoefficient();
}

// Integrate a homogeneous segment. The source is locally illuminated water;
// the same coefficients apply on either side of the camera's waterline.
vec3 riverVolume(vec3 incoming, vec3 scatter, float path) {
    vec3 extinction = riverExtinction();
    vec3 transmission = exp(-extinction * clamp(path, 0.0, 512.0));
    vec3 albedo = riverScatteringCoefficient() / max(extinction, vec3(0.00001));
    return incoming * transmission + scatter * albedo * (1.0 - transmission);
}
// A falling sheet has air behind its native fluid cell. Bound its optical
// thickness by the first cell exit rather than fogging an entire valley.
float riverSheetDistance(vec3 position, vec3 ray) {
    vec3 start = fract(position + ray * 0.001);
    vec3 remaining = mix(start, 1.0 - start, step(vec3(0.0), ray));
    vec3 travel = remaining / max(abs(ray), vec3(0.000001));
    return min(min(travel.x, travel.y), travel.z) + 0.001;
}

#endif
