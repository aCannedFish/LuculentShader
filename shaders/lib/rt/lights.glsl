#ifndef LUCULENT_RT_LIGHTS
#define LUCULENT_RT_LIGHTS
// The first two vectors enclose the actual shadow-draw player mesh. The
// remaining storage retains the old alignment of the shared voxel volume.
const ivec3 rtTileCount = ivec3(16, 8, 16);
layout(std430, binding = 2) buffer RtLights {
    ivec4 rtPlayerLow;
    ivec4 rtPlayerHigh;
    // Two 20-cube hand visibility fields reuse the old candidate arena.
    uvec2 rtHandPaths[8000];
    uvec4 rtHeldOrigins[2];
    uint rtPlayerTextureCount;
    uint rtHandPadding[367];
    uint rtNativeCells[131072];
    uint rtNativePeak;
    uint rtMaterialPeak;
    uint rtLitVertices;
    uint rtActiveTileCount;
    uint rtEmissionTints[131072];
    uint rtSceneHash[2048];
    uint rtProbeSignatures[2048];
    uint rtActiveTiles[2048];
    // Quantized bounds relative to a world probe, plus its sampling weight.
    ivec4 rtActorLow[2048];
    ivec4 rtActorHigh[2048];
    // An 8x8 UV-aligned texture footprint per local player triangle.
    // One-based slots allow armour overflow to keep the regular actor path.
    uint rtPlayerTexel[32768];
};

int rtTileIndex(ivec3 tile) {
    return tile.x + rtTileCount.x * (tile.y + rtTileCount.y * tile.z);
}

void rtRank(int source, float energy, inout ivec4 indices, inout vec4 scores) {
    if (energy <= 0.0) return;
    for (int i = 0; i < 4; ++i) {
        if (energy < scores[i] || (energy == scores[i] && source >= indices[i])) continue;
        for (int j = 3; j > i; --j) {
            indices[j] = indices[j - 1];
            scores[j] = scores[j - 1];
        }
        indices[i] = source;
        scores[i] = energy;
        return;
    }
}
#endif
