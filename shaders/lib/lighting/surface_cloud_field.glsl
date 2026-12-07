#ifndef LUCULENT_SURFACE_CLOUD_FIELD
#define LUCULENT_SURFACE_CLOUD_FIELD

// Prepare publishes integrated sunlight before terrain and water are drawn. A frame stamp distinguishes a valid clear ray from an unfilled texel.
float cloudFieldStamp() {
    // The short nonzero tag remains exactly representable during filtering. The field
    // is cleared each frame, so unfilled texels contribute zero validity.
    return float(1u + (uint(frameCounter) & 1023u));
}

#ifdef LUCULENT_WRITE_SURFACE_CLOUD_FIELD
layout(rg32f) uniform writeonly image2D rtSurfaceCloudField;

void storeSurfaceCloudField(ivec2 cell, float shadow) {
    if (any(greaterThanEqual(cell, imageSize(rtSurfaceCloudField)))) return;
    imageStore(rtSurfaceCloudField, cell, vec4(shadow, cloudFieldStamp(), 0.0, 0.0));
}
#else
#include "/lib/lighting/cloud_shadow_grid.glsl"
uniform sampler2D rtCloudTransmittance;

float surfaceCloudFieldTexel(ivec2 cell) {
    if (any(greaterThanEqual(cell, textureSize(rtCloudTransmittance, 0)))) return -1.0;
    vec2 record = texelFetch(rtCloudTransmittance, cell, 0).rg;
    return record.g == cloudFieldStamp() ? record.r : -1.0;
}

float surfaceCloudFieldSample(vec2 coordinate) {
    ivec2 allocated = textureSize(rtCloudTransmittance, 0);
    ivec2 size = max(ivec2(floor(vec2(viewWidth, viewHeight) * 0.125)), ivec2(1));
    if (any(lessThan(allocated, size))) return -1.0;
    vec2 pixel = clamp(coordinate * vec2(size), vec2(0.5), vec2(size) - 0.5);
    // Filtering transmittance and validity together is a single hardware lookup.
    vec2 record = textureLod(rtCloudTransmittance, pixel / vec2(allocated), 0.0).rg;
    return abs(record.g - cloudFieldStamp()) < 0.001 ? record.r : -1.0;
}

// The receiver's sunward ray meets the cache's horizontal reference plane.
// Correct its short missing (or extra) segment using local cloud extinction.
vec2 surfaceCloudEstimate(vec3 world, vec3 lightDirection) {
    vec3 sun = safeNormalize(mat3(gbufferModelViewInverse) * sunPosition, vec3(0.0, 1.0, 0.0));
    if (isEyeInWater != 0 || sun.y <= CLOUD_SHADOW_FULL_Y || dot(lightDirection, sun) < 0.9999)
        return vec2(1.0, 0.0);
    float along = (cameraPosition.y - world.y) / sun.y;
    vec3 plane = world + along * sun;
    vec2 coordinate = (plane.xz - airShadowOrigin()) / (2.0 * AIR_SHADOW_EXTENT) + 0.5;
    float edge = min(min(coordinate.x, coordinate.y), min(1.0 - coordinate.x, 1.0 - coordinate.y));
    float support = smoothstep(0.01, 0.08, edge) * smoothstep(CLOUD_SHADOW_FULL_Y, 0.15, sun.y);
    bool crossesLayer = max(cloudRadialAltitude(world), cloudRadialAltitude(plane)) >= cloudAltitudeBounds().x;
    if (crossesLayer) support *= 1.0 - smoothstep(4.0, 12.0, abs(along));
    if (support <= 0.0) return vec2(1.0, 0.0);
    float shadow = surfaceCloudFieldSample(coordinate);
    if (shadow < 0.0) return vec2(1.0, 0.0);
    if (crossesLayer) {
        float extinction = cloudDensity(world + 0.5 * along * sun, false) * 0.04 * CLOUD_OPACITY;
        float transmission = clamp((shadow - (1.0 - CLOUD_SHADOW_STRENGTH)) / CLOUD_SHADOW_STRENGTH, 0.0, 1.0);
        transmission = min(1.0, transmission * exp(clamp(-along * extinction, -8.0, 8.0)));
        shadow = mix(1.0, transmission, CLOUD_SHADOW_STRENGTH);
    }
    return vec2(shadow, support);
}

// Keep a single call to the full cloud march so large optical programs do not
// inline it separately for night, missing cells, the volume boundary and edges.
float cloudProjectedShadow(vec3 world, vec3 lightDirection) {
    if (CLOUD_SHADOW_STRENGTH <= 0.0 || CLOUD_OPACITY <= 0.0 || lightDirection.y <= CLOUD_SHADOW_START_Y) return 1.0;
    vec2 estimate = surfaceCloudEstimate(world, lightDirection);
    float cached = mix(1.0, estimate.x, cloudShadowElevationWeight(lightDirection.y));
    if (estimate.y >= 1.0) return cached;
    float direct = cloudProjectedShadowDirect(world, lightDirection);
    return mix(direct, cached, estimate.y);
}
#endif
#endif
