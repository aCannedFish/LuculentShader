#ifndef LUCULENT_RIVER_IMAGE_FILTER
#define LUCULENT_RIVER_IMAGE_FILTER

// A reflected sky or shoreline spans many microfacets. Keep resolved broad
// slopes in the mirror direction, and transfer their unresolved variance to
// the highlight. Taper distant displacement as in Kappa and retain the
// separate grazing limit that keeps open-water reflections above the surface.
float riverImageSlopeScale(float distanceToEye, float cosine) {
    float grazing = smoothstep(0.0, 0.50, cosine);
    float distantWaves = mix(0.10, 1.0, exp(-distanceToEye / 32.0));
    return mix(0.32, 0.84, grazing) * distantWaves;
}

// The footprint is in blocks on the native water plane. A finite near-field
// width filters capillary crests for the mirror; nearby rain impacts retain
// a separate local footprint on the same world coordinates.
float riverImageFootprint(float pixelWidth, float distanceToEye) {
    return max(pixelWidth * float(RT_OPTICS_STRIDE), 0.28 + 0.52 * smoothstep(4.0, 50.0, distanceToEye));
}

float riverImageVariance(float distanceToEye, float cosine) {
#if ENABLE_WATER_WAVES == 1
    float scale = riverImageSlopeScale(distanceToEye, cosine);
    // Sum of the three independent band's squared RMS slopes in river_waves.
    float variance = (0.017 * 0.017 + 0.011 * 0.011 + 0.0045 * 0.0045)
        * WATER_WAVE_STRENGTH * WATER_WAVE_STRENGTH;
    return variance * (1.0 - scale * scale);
#else
    return 0.0;
#endif
}
#endif
