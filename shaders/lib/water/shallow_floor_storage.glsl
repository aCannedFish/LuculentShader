#ifndef LUCULENT_SHALLOW_FLOOR_STORAGE
#define LUCULENT_SHALLOW_FLOOR_STORAGE

#if SIMPLE_DIMENSION == 0 && ENABLE_TAA == 1 && DEBUG_VIEW == 0
#ifdef RT_SHALLOW_FLOOR_WRITE
layout(rgba16f) uniform writeonly image2D rtShallowBed;
#else
layout(rgba16f) uniform readonly image2D rtShallowBed;
#endif

// The corner is already outside the horizontal filter footprint. Store the
// current frame as two exact half-float integers without clearing the image.
vec2 riverFloorEpoch() {
    uint frame = uint(frameCounter) + 1u;
    return vec2(frame & 1023u, frame >> 10u);
}
#endif
#endif
