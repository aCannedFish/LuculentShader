#ifndef LUCULENT_LAVA_LIGHT_STORAGE
#define LUCULENT_LAVA_LIGHT_STORAGE

#if SIMPLE_DIMENSION != 1 && ENABLE_COLOURED_LIGHTING == 1
// The native block grid is 64 × 32 × 64. Fixed-point levels allow a smooth
// transition at the capture boundary without changing interior falloff.
const uint rtLavaLevelScale = 16u;
const uint rtLavaOpaque = 256u;
const int rtLavaCellCount = 131072;
const int rtLavaFinalBank = 0;
layout(std430, binding = 10) buffer LavaLightStorage {
    uint rtLavaFieldStamp;
    uint rtLavaLevels[2 * rtLavaCellCount];
};

// Both newly entering and leaving cells lie in the zero-weight edge band
// when the grid origin steps across an integer camera coordinate.
float rtLavaBoundaryWeight(vec3 cameraRelative) {
    vec3 distanceToEdge = vec3(32.0, 16.0, 32.0) - abs(cameraRelative);
    float nearestEdge = min(distanceToEdge.x, min(distanceToEdge.y, distanceToEdge.z));
    return smoothstep(1.0, 3.0, nearestEdge);
}
#endif

#endif
