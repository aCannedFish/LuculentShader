#ifndef LUCULENT_NATIVE_REFLECTION_COVERAGE
#define LUCULENT_NATIVE_REFLECTION_COVERAGE

#if SIMPLE_DIMENSION == 0 && DEBUG_VIEW == 0 && (ENABLE_COLOURED_LIGHTING == 1 || GI_QUALITY > 0)
#define RT_NATIVE_WATER_COVERAGE 1
#ifdef RT_NATIVE_WATER_COVERAGE_WRITE
layout(rgba16f) uniform writeonly image2D rtShallowBed;
#else
layout(rgba16f) uniform readonly image2D rtShallowBed;
#endif

// C10 temporarily owns this image. Its negative marker cannot be interpreted
// as a valid shallow-bed epoch, which C10_b publishes after sky composition.
vec4 nativeWaterCoverageEpoch() {
    uint frame = uint(frameCounter) + 1u;
    return vec4(float(frame & 1023u), float(frame >> 10u), 0.0, -2.0);
}

bool nativeWaterCoverageExtent(ivec2 size) {
    return all(equal(size, imageSize(rtShallowBed)))
        && all(equal(size, textureSize(colortex9, 0)))
        && all(equal(size, imageSize(colorimg1)))
        && all(equal(size, ivec2(round(vec2(viewWidth, viewHeight)))))
        && all(greaterThanEqual(gl_NumWorkGroups.xy * 8u, uvec2(size)));
}

#ifndef RT_NATIVE_WATER_COVERAGE_WRITE
// Read only the frozen native payload, never another invocation's live SSR.
// All current water samples were explicitly cleared or written by C10.
float nativeWaterNeighbourSupport(ivec2 pixel, ivec2 size, vec4 centre) {
    const ivec2 offsets[4] = ivec2[4](ivec2(-1, 0), ivec2(1, 0), ivec2(0, -1), ivec2(0, 1));
    float brightest = 0.0;
    for (int i = 0; i < 4; ++i) {
        ivec2 tap = pixel + offsets[i] * RT_OPTICS_STRIDE;
        if (any(lessThan(tap, ivec2(0))) || any(greaterThanEqual(tap, size)) || all(equal(tap, ivec2(0)))) continue;
        vec4 surface = texelFetch(colortex9, tap, 0);
        if (surface.b <= 0.0 || !rtSameWater(centre, surface)) continue;
        vec4 sampleValue = imageLoad(rtShallowBed, tap);
        if (abs(sampleValue.a) < 0.015) continue;
        brightest = max(brightest, luma(sampleValue.rgb) / abs(sampleValue.a));
    }
    return brightest;
}
#endif
#endif
#endif
