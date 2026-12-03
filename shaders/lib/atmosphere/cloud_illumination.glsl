#ifndef LUCULENT_CLOUD_ILLUMINATION
#define LUCULENT_CLOUD_ILLUMINATION

// Solar extinction colours the beam before it enters the cloud. The layer
// can still see the solar disc just below the observer's geometric horizon.
void cloudIncidentLight(vec3 ray, out vec3 direction, out vec3 direct,
                        out vec3 ambient, out vec3 horizonLight, out float solarLimb) {
    vec3 sun = skySunDirection();
    float height = sun.y;
    float dip = sqrt(2.0 * max(CLOUD_HEIGHT, 0.0) * 0.001 / SKY_PLANET_RADIUS);
    solarLimb = smoothstep(-dip - 0.0047, -dip + 0.0047, height);
    float rain = weatherRainAmount();
    bool sunAboveLayer = height > -dip - 0.0047;
    direction = sunAboveLayer ? sun : skyMoonDirection();
    vec3 solarSpectrum = vec3(0.0);
    if (sunAboveLayer) {
        solarSpectrum = atmosphereDirectTransmittance(height);
        direct = solarSpectrum * solarLimb
               * SUNLIGHT_STRENGTH * mix(1.0, 0.20, rain);
    } else {
        // The outgoing and incoming directional terms meet at zero, keeping
        // the switch of the self-shadow ray continuous at dawn and dusk.
        direct = getMoonLightColor() * (1.0 - smoothstep(-0.09, -dip - 0.0047, height));
    }

    float day = skyDaylight();
    ambient = mix(vec3(0.003, 0.0038, 0.005), vec3(0.22, 0.27, 0.33), day);
    ambient *= mix(CLOUD_NIGHT_BRIGHTNESS * (0.2 + 0.8 * lunarIlluminatedFraction()), 1.0, day);
    ambient = mix(ambient, vec3(luma(ambient)) * vec3(0.90, 0.95, 1.0) * 0.70, rain);

    float twilight = smoothstep(-0.16, -0.045, height) * (1.0 - smoothstep(0.07, 0.26, height));
    twilight *= TWILIGHT_STRENGTH * (1.0 - 0.90 * rain);
    horizonLight = vec3(0.0);
    if (twilight > 0.0) {
        // Low-angle sky illumination remains after the direct disc sets.
        // Keep its spectrum separate from the cooler overhead sky fill.
        vec3 grazing = height >= 0.018 ? solarSpectrum : atmosphereDirectTransmittance(0.018);
        vec3 spectrum = grazing / max(luma(grazing), 0.001);
        float towardSun = 0.5 + 0.5 * dot(ray, sun);
        horizonLight = spectrum * (0.18 * SUNLIGHT_STRENGTH * twilight)
                     * (0.40 + 0.60 * towardSun * towardSun);
        ambient *= 1.0 - 0.55 * clamp(twilight, 0.0, 1.0);
    }
}
#endif
