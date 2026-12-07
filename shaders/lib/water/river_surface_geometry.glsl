#ifndef LUCULENT_RIVER_SURFACE_GEOMETRY
#define LUCULENT_RIVER_SURFACE_GEOMETRY

vec3 riverNormal(vec2 packedNormal) {
    vec2 p = packedNormal * 2.0 - 1.0;
    vec3 n = vec3(p, 1.0 - abs(p.x) - abs(p.y));
    n.xy += vec2(p.x < 0.0 ? 1.0 : -1.0, p.y < 0.0 ? 1.0 : -1.0) * max(-n.z, 0.0);
    return normalize(n);
}

// The reference's water mirror uses a 1% normal-incidence Fresnel floor.
float bslSurfaceFresnel(float cosine) {
    float grazing = 1.0 - clamp(cosine, 0.0, 1.0);
    return 0.01 + 0.99 * grazing * grazing * grazing * grazing * grazing;
}

// The long axis of a bed pixel grows at grazing angles.
float riverBedFootprint(vec3 position) {
    vec3 ray = normalize(mat3(gbufferModelViewInverse) * position);
    float angularPixel = 2.0 * abs(gbufferProjectionInverse[1][1]) / max(viewHeight, 1.0);
    return max(0.001, length(position) * angularPixel / max(abs(ray.y), 0.12));
}
#endif
