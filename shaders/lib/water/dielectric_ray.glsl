#ifndef LUCULENT_WATER_DIELECTRIC_RAY
#define LUCULENT_WATER_DIELECTRIC_RAY

// The normal points into the incident medium. Keep the physical critical angle
// and Fresnel independent of the artist's control over the distortion distance.
struct WaterDielectricRay {
    vec3 direction;
    float discriminant;
    float reflectance;
};

WaterDielectricRay waterDielectricRay(vec3 incident, vec3 normal, float eta) {
    float alignment = dot(normal, incident);
    vec3 facing = normal - max(alignment, 0.0) * incident;
    normal = dot(facing, facing) > 1e-8 ? normalize(facing) : -incident;
    float cosine = clamp(-dot(normal, incident), 0.0, 1.0);
    float discriminant = 1.0 - eta * eta * (1.0 - cosine * cosine);
    if (discriminant <= 0.0) {
        return WaterDielectricRay(vec3(0.0), discriminant, 1.0);
    }
    float transmittedCosine = sqrt(discriminant);
    vec3 transmitted = incident * eta + normal * (eta * cosine - transmittedCosine);
    vec3 direction = normalize(mix(incident, transmitted, WATER_REFRACTION_STRENGTH));
    float s = (eta * cosine - transmittedCosine) / (eta * cosine + transmittedCosine);
    float p = (cosine - eta * transmittedCosine) / (cosine + eta * transmittedCosine);
    return WaterDielectricRay(direction, discriminant, 0.5 * (s * s + p * p));
}
#endif
