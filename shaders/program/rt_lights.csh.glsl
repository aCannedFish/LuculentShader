#include "/lib/lighting/local_volume.glsl"
#include "/lib/rt/lights.glsl"
layout(local_size_x = 4, local_size_y = 2, local_size_z = 4) in;
const ivec3 workGroups = ivec3(4, 4, 4);

// First dispatch deduplicates emitters using the current shadow voxel store.
// The second dispatch builds a bounded candidate set shared by nearby receivers.
void main() {
    ivec3 tile = ivec3(gl_GlobalInvocationID);
    ivec4 selected = ivec4(-1);
    vec4 scores = vec4(0.0);
#if ENABLE_COLOURED_LIGHTING == 1 || GI_QUALITY > 0
#ifdef RT_FIND_NEIGHBOURS
    vec3 centre = vec3(tile * 4) + 2.0;
    // Mostly dark worlds only visit actual light tiles. In a dense luminous
    // region the fixed nine-tile cube bounds work independently of world size.
    int activeCount = int(rtActiveTileCount);
    bool sparse = activeCount <= 64;
    int count = sparse ? activeCount : 729;
    for (int j = 0; j < count; ++j) {
        int bin;
        if (sparse) {
            bin = int(rtActiveTiles[j]);
        } else {
            ivec3 neighbour = tile - 4 + ivec3(j % 9, (j / 9) % 9, j / 81);
            if (any(lessThan(neighbour, ivec3(0))) || any(greaterThanEqual(neighbour, rtTileCount))) continue;
            bin = rtTileIndex(neighbour);
        }
        ivec4 sources = rtTileEmitters[bin];
        for (int i = 0; i < 4 && sources[i] >= 0; ++i) {
            ivec3 cell = lpvCell(sources[i]);
            float level = lpvEmission(lpvVoxel(cell));
            float distance = max(length(vec3(cell) + 0.5 - centre) - 2.6, 0.0);
            rtRank(sources[i], lpvSourceEnergy(distance, level), selected, scores);
        }
    }
#else
    for (int i = 0; i < 64; ++i) {
        ivec3 cell = tile * 4 + ivec3(i & 3, (i >> 2) & 3, i >> 4);
        uint voxel = lpvVoxel(cell);
        if (lpvKind(voxel) == LPV_EMITTER)
            rtRank(lpvIndex(cell), lpvEmission(voxel), selected, scores);
    }
#endif
#endif
#ifdef RT_FIND_NEIGHBOURS
    rtTileCandidates[rtTileIndex(tile)] = selected;
#else
    int bin = rtTileIndex(tile);
    rtTileEmitters[bin] = selected;
    if (selected.x >= 0) {
        uint offset = atomicAdd(rtActiveTileCount, 1u);
        rtActiveTiles[offset] = uint(bin);
    }
#endif
}
