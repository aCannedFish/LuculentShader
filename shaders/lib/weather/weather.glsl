// Weather.
#ifndef LIB_WEATHER_GLSL
#define LIB_WEATHER_GLSL

uniform float rainBiome;

float weatherRainAmount() {
#if SIMPLE_DIMENSION != 0
    return 0.0;
#else
    return smoothstep(0.0, 1.0, rainStrength);
#endif
}

vec3 weatherSkyRadiance(vec3 clearSky) {
    float rain = weatherRainAmount();
    float brightness = luma(clearSky);
    vec3 overcast = vec3(0.92, 0.96, 1.0) * brightness * 0.62;
    return mix(clearSky, overcast, rain * 0.96);
}

float weatherGroundWetness() {
#if SIMPLE_DIMENSION != 0
    return 0.0;
#else
    return clamp(wetness, 0.0, 1.0) * clamp(rainBiome, 0.0, 1.0);
#endif
}

// Rain streaks and impact particles share one display-space blue-grey palette.
vec3 rainDropAlbedo() {
#if ENABLE_REALISTIC_RAIN == 1
    return vec3(0.48, 0.56, 0.65);
#else
    return vec3(0.09, 0.13, 0.19);
#endif
}

// Two spare water-parameter channels accumulate rain optical depth and its
// intensity moment. Constant-colour layers compose exactly; SIMPLE_VARYING light uses
// an optical-depth-weighted mean without requiring a ninth macOS attachment.
vec4 rainOverlayMoments(float intensity, float alpha) {
    float opticalDepth = -log(max(1.0 - clamp(alpha, 0.0, 0.999), 0.001));
    return vec4(0.0, 0.0, opticalDepth * intensity, opticalDepth);
}

vec3 applyRainOverlay(vec3 background, vec4 parameters, bool waterPresent) {
    float opticalDepth = max(parameters.a - (waterPresent ? 1.0 : 0.0), 0.0);
    if (opticalDepth <= 0.00001) {
        return background;
    }
    float transmission = exp(-opticalDepth);
    vec3 tint = toLinearSpace(rainDropAlbedo());
    float intensity = parameters.b / opticalDepth;
    return background * transmission + tint * intensity * (1.0 - transmission);
}

// 原版水花的蓝色贴图及其低红色青色变体共用雨丝配色。
#endif
