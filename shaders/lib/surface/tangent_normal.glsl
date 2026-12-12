// LabPBR uses two unsigned channels and reconstructs positive Z. Both
// nearest 8-bit encodings of zero must give a flat normal under UV rotation.
// Fade only between these encodings and the first authored non-flat pair.
vec3 labPbrTangentNormal(vec2 channels) {
    vec2 xy = channels * 2.0 - 1.0;
    float magnitude = max(abs(xy.x), abs(xy.y));
    xy *= smoothstep(1.001 / 255.0, 2.999 / 255.0, magnitude);
    return normalize(vec3(xy, sqrt(max(1.0 - dot(xy, xy), 0.0))));
}
