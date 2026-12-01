#ifndef LUCULENT_RT_WATER_SAMPLING
#define LUCULENT_RT_WATER_SAMPLING
// Nearby samples can share a ray only on the same rasterized water interface.
// Keep full-rate samples on silhouettes and discontinuous wave normals.
bool rtSameWater(vec4 a, vec4 b) {
    return a.a > 0.5 && b.a > 0.5 && abs(a.b - b.b) < max(0.025, a.b * 0.012)
        && dot(a.rg - b.rg, a.rg - b.rg) < 0.0004;
}

ivec2 rtWaterAnchor(sampler2D geometry, ivec2 pixel) {
#if RT_OPTICS_STRIDE > 1
    ivec2 anchor = pixel / RT_OPTICS_STRIDE * RT_OPTICS_STRIDE;
    if (all(equal(anchor, pixel))) return pixel;
    if (rtSameWater(texelFetch(geometry, pixel, 0), texelFetch(geometry, anchor, 0))) return anchor;
#endif
    return pixel;
}

// Interpolate only traced neighbours on a matching surface. The representative
// that permitted skipping the ray always has positive reconstruction weight.
vec3 rtReadOptics(sampler2D mirror, sampler2D geometry, ivec2 pixel, bool transmission) {
    vec4 centre = texelFetch(mirror, pixel, 0);
#if RT_OPTICS_STRIDE > 1
    if (transmission ? centre.a < 0.0 : centre.a <= 0.0) {
        ivec2 lower = pixel / RT_OPTICS_STRIDE * RT_OPTICS_STRIDE;
        vec2 fraction = vec2(pixel - lower) / float(RT_OPTICS_STRIDE);
        ivec2 last = textureSize(geometry, 0) - 1;
        vec4 surface = texelFetch(geometry, pixel, 0);
        vec3 sum = vec3(0.0);
        float total = 0.0;
        for (int i = 0; i < 4; ++i) {
            ivec2 corner = ivec2(i & 1, i >> 1);
            ivec2 samplePixel = min(lower + corner * RT_OPTICS_STRIDE, last);
            vec2 w = mix(1.0 - fraction, fraction, vec2(corner));
            float weight = w.x * w.y;
            if (weight <= 0.0 || !rtSameWater(surface, texelFetch(geometry, samplePixel, 0))) continue;
            vec4 sampleValue = texelFetch(mirror, samplePixel, 0);
            bool valid = transmission ? sampleValue.a >= 0.0 : sampleValue.a > 0.0;
            if (valid) {
                sum += sampleValue.rgb * weight;
                total += weight;
            }
        }
        if (total > 0.0) return sum / total;
    }
#endif
    return centre.rgb;
}

vec3 rtReadMirror(sampler2D mirror, sampler2D geometry, ivec2 pixel) {
    return rtReadOptics(mirror, geometry, pixel, false);
}
#endif
