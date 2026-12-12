#ifndef LUCULENT_RT_SCENE
#define LUCULENT_RT_SCENE
// All positions are relative to floor(cameraPosition). Each bin spans two blocks.
// Indices start at one so zeroed heads always represent empty bins.
const ivec3 rtExtent = ivec3(64, 32, 64);
const ivec3 rtGrid = rtExtent / 2;
const int rtBinCount = 16384;
const uint rtTriangleLimit = 98304u;
const uint rtLinkLimit = 393216u;
const uint rtBinOverflowBit = 1u;
const uint rtBinLinkShift = 9u;
const uint rtTriangleLavaBit = 1u << 5u;
const uint rtPlayerBit = 1u << 6u;
const uint rtHeldItemBit = 1u << 7u;
const float rtCellInteriorMargin = 0.006;

#include "/lib/material/glass.glsl"

// Bits 8..15 retain the native glass family and dye. The upper 16 bits
// index the local skin cache. Actor and fluid classes use the low byte.
int rtGlassMaterial(uint flags) {
    return int((flags >> 8u) & 255u);
}
bool rtClearLightGlass(int id) {
    return id == 110 || id == 112;
}
vec3 rtGlassTransfer(int id, float cosine) {
    return pow(glassTransmittance(id), vec3(glassPathFactor(cosine)));
}

struct RtTriangle {
    vec3 a;
    uint uvA;
    vec3 ab;
    uint uvB;
    vec3 ac;
    uint uvC;
    uint tint;
    uint lighting;
    uint flags;
    uint actorAlpha;
};

layout(std430, binding = 0) buffer RtScene {
    uint rtTriangleCount;
    uint rtLinkCount;
    uint rtFrame;
    uint rtOverflow;
    uint rtMacro[256];
    uint rtHeads[rtBinCount];
    // Bit zero records index overflow. Bits one through eight record the
    // inset block interiors. The remaining bits count the registered links.
    uint rtBinState[rtBinCount];
    uvec2 rtLinks[393216];
    // Runtime-sized records keep driver reflection independent of triangle capacity.
    RtTriangle rtTriangles[];
};

int rtBinIndex(ivec3 bin) {
    return bin.x + rtGrid.x * (bin.y + rtGrid.y * bin.z);
}

ivec3 rtBin(vec3 position) {
    return ivec3(floor((position + vec3(rtExtent) * 0.5) * 0.5));
}

bool rtInGrid(ivec3 cell) {
    return all(greaterThanEqual(cell, ivec3(0))) && all(lessThan(cell, rtGrid));
}
#endif
